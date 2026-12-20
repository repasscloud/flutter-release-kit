import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import '../secrets.dart';
import '../shell.dart';
import '../store.dart';
import 'api_client.dart';
import 'jwt.dart';

/// The App Store Connect API. `FRK_ASC_API_URL` replaces it in tests; only
/// `https:` or a loopback `http:` address is accepted.
Uri ascApiBase() {
  final override = Platform.environment['FRK_ASC_API_URL'];
  final url = Uri.parse(override == null || override.isEmpty ? 'https://api.appstoreconnect.apple.com/' : override);
  final loopback = url.host == 'localhost' || url.host == '127.0.0.1' || url.host == '::1';
  if (url.scheme != 'https' && !(url.scheme == 'http' && loopback)) {
    throw FrkException('FRK_ASC_API_URL must be an https: address (got ${url.scheme}://${url.host}).');
  }
  return url.path.endsWith('/') ? url : url.replace(path: '${url.path}/');
}

/// Where Apple's tools (altool, Transporter) look for API keys.
String ascKeyDir() => p.join(homeDir(), '.appstoreconnect', 'private_keys');

/// An App Store Connect API key: IDs (not secret) and the private key, kept in
/// memory and never printed.
class AscKey {
  AscKey._(this.keyId, this.issuerId, this.path, this.source, this._key);

  final String keyId;
  final String issuerId;
  final String path;

  /// How the IDs were found: `APP_STORE_CONNECT_*` or `frk store`.
  final String source;
  final SigningKey _key;

  String? _cached;
  DateTime? _cachedExpiry;

  static AscKey load({required String keyId, required String issuerId, String? keyPath, required String source}) {
    if (!RegExp(r'^[A-Z0-9]{8,12}$').hasMatch(keyId)) {
      throw FrkException('$keyId is not an App Store Connect key ID (10 letters and digits, from Users and Access → '
          'Integrations) ($source).');
    }
    if (!RegExp(r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$').hasMatch(issuerId)) {
      throw FrkException('the issuer ID is not a UUID; copy it from the top of Users and Access → Integrations → '
          'App Store Connect API ($source). It is not the Apple Developer Team ID.');
    }
    final path = keyPath == null ? p.join(ascKeyDir(), 'AuthKey_$keyId.p8') : expandHome(keyPath);
    if (!File(path).existsSync()) {
      throw FrkException('the private key $path does not exist. Apple lets you download it once: move it there from '
          'Downloads, or create a new key.');
    }
    if (!isPrivate(path)) {
      throw FrkException(
          '$path can be read by other users (mode ${octal(permissionBits(path)!)}). Run: chmod 600 $path');
    }
    final key = SigningKey.fromPem(File(path).readAsStringSync(), name: path);
    if (key.algorithm != 'ES256') {
      throw FrkException('$path is not an App Store Connect key: those are P-256 EC keys (AuthKey_<id>.p8).');
    }
    return AscKey._(keyId, issuerId, path, source, key);
  }

  /// How long before a token's expiry [bearer] signs a new one, so a request
  /// never leaves with a token that expires on the way.
  static const refreshMargin = Duration(minutes: 1);

  /// A token for the next request: the one signed earlier while it has more
  /// than [refreshMargin] left, otherwise a new one. Kept in memory only.
  String bearer(DateTime now) {
    final expiry = _cachedExpiry;
    if (_cached != null && expiry != null && now.toUtc().isBefore(expiry.subtract(refreshMargin))) return _cached!;
    final token = this.token(now);
    final iat = now.toUtc().millisecondsSinceEpoch ~/ 1000;
    _cached = token;
    _cachedExpiry = DateTime.fromMillisecondsSinceEpoch((iat + tokenLifetime.inSeconds) * 1000, isUtc: true);
    return token;
  }

  /// Apple's maximum token lifetime.
  static const tokenLifetime = Duration(minutes: 20);

  /// A new token for the API: ES256, valid for [tokenLifetime].
  String token(DateTime now) {
    final iat = now.toUtc().millisecondsSinceEpoch ~/ 1000;
    return _key.jwt({
      'kid': keyId,
      'typ': 'JWT'
    }, {
      'iss': issuerId,
      'iat': iat,
      'exp': iat + tokenLifetime.inSeconds,
      'aud': 'appstoreconnect-v1',
    });
  }
}

/// Finds the key: `APP_STORE_CONNECT_KEY_ID` and `APP_STORE_CONNECT_ISSUER_ID`
/// (with optional `APP_STORE_CONNECT_KEY_PATH`), else the frk store's
/// `teams/<team>/apple/asc.yaml` for [team].
AscKey resolveAscKey({String? team}) {
  final env = Platform.environment;
  final keyId = env['APP_STORE_CONNECT_KEY_ID'];
  final issuer = env['APP_STORE_CONNECT_ISSUER_ID'];
  if ((keyId ?? '').isNotEmpty || (issuer ?? '').isNotEmpty) {
    if ((keyId ?? '').isEmpty || (issuer ?? '').isEmpty) {
      throw FrkException('set both APP_STORE_CONNECT_KEY_ID and APP_STORE_CONNECT_ISSUER_ID.');
    }
    final path = env['APP_STORE_CONNECT_KEY_PATH'];
    return AscKey.load(
        keyId: keyId!, issuerId: issuer!, keyPath: (path ?? '').isEmpty ? null : path, source: 'APP_STORE_CONNECT_*');
  }
  if (team == null) {
    throw FrkException('no App Store Connect key. Either set APP_STORE_CONNECT_KEY_ID and '
        'APP_STORE_CONNECT_ISSUER_ID, or add to release.yaml:\n'
        '  ios:\n    app_store:\n      team: <name>       # ~/.config/frk/teams/<name>/apple/asc.yaml\n'
        '      bundle_id: com.example.app');
  }
  final file = File(p.join(FrkStore.teamAppleDir(team), 'asc.yaml'));
  if (!file.existsSync()) {
    throw FrkException('${file.path} does not exist. Create it with:\n'
        '  key_id: ABC123DEFG\n  issuer_id: 00000000-0000-0000-0000-000000000000\n'
        'The private key stays in ${ascKeyDir()}/AuthKey_<key_id>.p8.');
  }
  final Object? doc;
  try {
    doc = loadYaml(file.readAsStringSync());
  } on YamlException catch (e) {
    throw FrkException('${file.path}: ${e.message}');
  }
  if (doc is! YamlMap) throw FrkException('${file.path} must be a mapping (key: value lines).');
  for (final k in doc.keys) {
    if (!{'key_id', 'issuer_id', 'key_path'}.contains('$k')) {
      throw FrkException("${file.path}: unknown setting '$k'. Allowed: key_id, issuer_id, key_path.");
    }
  }
  final id = doc['key_id'];
  final iss = doc['issuer_id'];
  if (id == null || iss == null) throw FrkException('${file.path} needs key_id and issuer_id.');
  final path = doc['key_path'];
  return AscKey.load(keyId: '$id', issuerId: '$iss', keyPath: path == null ? null : '$path', source: 'frk store');
}

/// What to do about a failed App Store Connect call.
String ascHint(ApiException e) => switch (e.statusCode) {
      null => "frk couldn't reach App Store Connect: check the network connection, a proxy or VPN, and that "
          'api.appstoreconnect.apple.com is not blocked.',
      401 => 'Apple refused the token: the key may be revoked, the issuer ID may be wrong (it is not the Team ID), '
          "or this computer's clock may be off.",
      403 => "The key's role does not allow this. Submitting for review needs App Manager or Admin.",
      429 => 'App Store Connect is rate-limiting requests (frk already waited and retried); try again in an hour. '
          'The limit is per key, so another tool using the same key counts too.',
      _ => 'Try again later; if it keeps failing, check https://developer.apple.com/system-status/.',
    };

/// One check made by [validateAscAccess].
class AscCheck {
  AscCheck(this.name, this.ok, this.message);
  final String name;
  final bool ok;
  final String message;
  Map<String, Object?> toJson() => {'check': name, 'ok': ok, 'message': message};
}

/// The most pages of apps [validateAscAccess] reads (200 apps each).
const ascMaxPages = 25;

/// Signs a token and reads the app (or any app) with it. Read-only.
///
/// With [bundleId], it follows `links.next` until it finds that exact bundle
/// ID, for at most [ascMaxPages] pages, and only to the API's own host: the
/// token is never sent anywhere else.
Future<List<AscCheck>> validateAscAccess(AscKey key, String? bundleId, ApiClient client,
    {Uri? base, DateTime Function()? clock}) async {
  final checks = [AscCheck('credentials', true, 'key ${key.keyId} (${key.source}: ${key.path})')];
  final now = clock ?? DateTime.now;
  final api = base ?? ascApiBase();
  Uri? url = api.resolve('v1/apps').replace(queryParameters: {
    if (bundleId != null) 'filter[bundleId]': bundleId,
    'fields[apps]': 'bundleId,name',
    'limit': bundleId == null ? '1' : '200',
  });
  try {
    final apps = <Map>[];
    String? stopped;
    for (var page = 1; url != null; page++) {
      final r = await client.send('GET', url,
          what: 'reading apps from App Store Connect', headers: {'Authorization': 'Bearer ${key.bearer(now())}'});
      if (page == 1) checks.add(AscCheck('sign-in', true, 'App Store Connect accepted key ${key.keyId}'));
      apps.addAll([for (final a in (r.json['data'] as List?) ?? const []) a as Map]);
      if (bundleId == null || apps.any((a) => (a['attributes'] as Map?)?['bundleId'] == bundleId)) break;
      final next = (r.json['links'] as Map?)?['next'];
      if (next is! String || next.isEmpty) break;
      final nextUrl = Uri.tryParse(next);
      if (nextUrl == null || nextUrl.scheme != api.scheme || nextUrl.host != api.host || nextUrl.port != api.port) {
        stopped = 'App Store Connect sent a next-page link to another address, which frk did not follow';
        break;
      }
      if (page == ascMaxPages) {
        stopped = 'frk stopped after $ascMaxPages pages of apps';
        break;
      }
      url = nextUrl;
    }
    if (bundleId == null) {
      checks.add(AscCheck(
          'app access',
          true,
          apps.isEmpty
              ? 'the key works, but sees no apps'
              : 'the key can read apps (set app_store.bundle_id to check one)'));
    } else {
      final match = apps.where((a) => (a['attributes'] as Map?)?['bundleId'] == bundleId).firstOrNull;
      checks.add(match == null
          ? AscCheck(
              'app access',
              false,
              stopped != null
                  ? '$stopped before finding bundle ID $bundleId.'
                  : 'App Store Connect has no app with bundle ID $bundleId that this key can see. Create the app '
                      'record in App Store Connect (My Apps → +) first.')
          : AscCheck('app access', true,
              'can read ${(match['attributes'] as Map)['name']} ($bundleId, Apple ID ${match['id']})'));
    }
  } on ApiException catch (e) {
    checks.add(AscCheck('sign-in', false, '${e.message}\n${ascHint(e)}'));
  }
  return checks;
}
