import 'dart:convert';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

import '../shell.dart';

/// Base64url without padding, as JWTs use.
String base64UrlNoPad(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

/// A private key for signing JWTs: RSA (RS256, Google service accounts) or
/// P-256 EC (ES256, App Store Connect). Read from a PKCS#8 PEM
/// (`-----BEGIN PRIVATE KEY-----`). The key stays in memory only.
sealed class SigningKey {
  SigningKey._();

  /// Parses a PKCS#8 PEM private key. Errors never include the key.
  factory SigningKey.fromPem(String pem, {required String name}) {
    final m = RegExp(r'-----BEGIN PRIVATE KEY-----([\s\S]*?)-----END PRIVATE KEY-----').firstMatch(pem);
    if (m == null) {
      if (pem.contains('BEGIN RSA PRIVATE KEY') || pem.contains('BEGIN EC PRIVATE KEY')) {
        throw FrkException('$name is not in PKCS#8 form. Convert it with: '
            'openssl pkcs8 -topk8 -nocrypt -in <old> -out <new>');
      }
      throw FrkException('$name does not contain a PKCS#8 private key (-----BEGIN PRIVATE KEY-----).');
    }
    final Uint8List der;
    try {
      der = base64.decode(m[1]!.replaceAll(RegExp(r'\s'), ''));
    } on FormatException {
      throw FrkException('$name: the private key is not valid base64.');
    }
    try {
      return _parsePkcs8(der, name);
    } on FrkException {
      rethrow;
    } catch (_) {
      throw FrkException('$name: the private key could not be read.');
    }
  }

  /// `RS256` or `ES256`.
  String get algorithm;

  /// The JWS signature over [input].
  Uint8List sign(List<int> input);

  /// A signed compact JWT.
  String jwt(Map<String, Object?> header, Map<String, Object?> claims) {
    final signingInput = '${base64UrlNoPad(utf8.encode(jsonEncode({
          ...header,
          'alg': algorithm
        })))}.${base64UrlNoPad(utf8.encode(jsonEncode(claims)))}';
    return '$signingInput.${base64UrlNoPad(sign(ascii.encode(signingInput)))}';
  }
}

final class RsaSigningKey extends SigningKey {
  RsaSigningKey._(this._key) : super._();
  final RSAPrivateKey _key;

  @override
  String get algorithm => 'RS256';

  @override
  Uint8List sign(List<int> input) {
    final signer = RSASigner(SHA256Digest(), '0609608648016503040201')
      ..init(true, PrivateKeyParameter<RSAPrivateKey>(_key));
    return signer.generateSignature(Uint8List.fromList(input)).bytes;
  }
}

final class EcSigningKey extends SigningKey {
  EcSigningKey._(this._key) : super._();
  final ECPrivateKey _key;

  @override
  String get algorithm => 'ES256';

  /// Deterministic ECDSA (RFC 6979) over SHA-256; the JWS form is r‖s, 32
  /// bytes each.
  @override
  Uint8List sign(List<int> input) {
    final signer = ECDSASigner(SHA256Digest(), HMac(SHA256Digest(), 64))
      ..init(true, PrivateKeyParameter<ECPrivateKey>(_key));
    final sig = signer.generateSignature(Uint8List.fromList(input)) as ECSignature;
    return Uint8List.fromList([..._fixed(sig.r, 32), ..._fixed(sig.s, 32)]);
  }
}

const _rsaOid = '1.2.840.113549.1.1.1';
const _ecOid = '1.2.840.10045.2.1';
const _p256Oid = '1.2.840.10045.3.1.7';

SigningKey _parsePkcs8(Uint8List der, String name) {
  final info = _Der(der).readSequence();
  info.readInteger(); // version
  final algorithm = info.readSequence();
  final oid = algorithm.readOid();
  final privateKey = info.readOctetString();
  switch (oid) {
    case _rsaOid:
      final rsa = _Der(privateKey).readSequence();
      rsa.readInteger(); // version
      final n = rsa.readInteger();
      rsa.readInteger(); // e
      final d = rsa.readInteger();
      final p = rsa.readInteger();
      final q = rsa.readInteger();
      return RsaSigningKey._(RSAPrivateKey(n, d, p, q));
    case _ecOid:
      final curve = algorithm.readOid();
      if (curve != _p256Oid) throw FrkException('$name: only P-256 EC keys are supported.');
      final ec = _Der(privateKey).readSequence();
      ec.readInteger(); // version
      final d = _unsigned(ec.readOctetString());
      return EcSigningKey._(ECPrivateKey(d, ECDomainParameters('secp256r1')));
    default:
      throw FrkException('$name: unsupported key type ($oid).');
  }
}

BigInt _unsigned(List<int> bytes) => bytes.fold(BigInt.zero, (v, b) => (v << 8) | BigInt.from(b));

List<int> _fixed(BigInt value, int length) {
  final out = List<int>.filled(length, 0);
  var v = value;
  for (var i = length - 1; i >= 0; i--) {
    out[i] = (v & BigInt.from(0xff)).toInt();
    v >>= 8;
  }
  return out;
}

/// The few DER reads PKCS#8 needs.
class _Der {
  _Der(this._bytes);
  final List<int> _bytes;
  int _pos = 0;

  ({int tag, List<int> value}) _read() {
    if (_pos + 2 > _bytes.length) throw const FormatException('truncated DER');
    final tag = _bytes[_pos++];
    var length = _bytes[_pos++];
    if (length & 0x80 != 0) {
      final count = length & 0x7f;
      if (count == 0 || count > 4) throw const FormatException('bad DER length');
      length = 0;
      for (var i = 0; i < count; i++) {
        length = (length << 8) | _bytes[_pos++];
      }
    }
    if (_pos + length > _bytes.length) throw const FormatException('truncated DER');
    final value = _bytes.sublist(_pos, _pos + length);
    _pos += length;
    return (tag: tag, value: value);
  }

  List<int> _expect(int tag) {
    final t = _read();
    if (t.tag != tag) throw FormatException('expected DER tag $tag, got ${t.tag}');
    return t.value;
  }

  _Der readSequence() => _Der(_expect(0x30));
  BigInt readInteger() => _unsigned(_expect(0x02));
  List<int> readOctetString() => _expect(0x04);

  String readOid() {
    final v = _expect(0x06);
    final parts = <int>[v.first ~/ 40, v.first % 40];
    var acc = 0;
    for (final b in v.skip(1)) {
      acc = (acc << 7) | (b & 0x7f);
      if (b & 0x80 == 0) {
        parts.add(acc);
        acc = 0;
      }
    }
    return parts.join('.');
  }
}
