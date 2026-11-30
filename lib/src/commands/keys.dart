import 'dart:io';

import 'package:path/path.dart' as p;

import '../android_tools.dart';
import '../config.dart';
import '../secrets.dart';
import '../shell.dart';

/// Creates a new Android upload key for this app and its signing settings file.
Future<void> keysInitAndroid(AppConfig cfg, {String? dname}) async {
  final a = cfg.android ?? (throw FrkException('android is not a target in release.yaml.'));
  final settings = AndroidSigning.pathFor(a.secrets);
  if (File(settings).existsSync()) {
    throw FrkException('$settings already exists; this app already has a key. '
        'frk never overwrites keys. Check it with: frk doctor');
  }
  final keyDir = p.join(homeDir(), '.android-keys', cfg.app);
  final keystore = p.join(keyDir, 'upload.p12');
  final pem = p.join(keyDir, 'upload-certificate.pem');
  if (File(keystore).existsSync()) {
    throw FrkException('$keystore already exists. frk never overwrites keys.');
  }
  if (which('keytool') == null) throw FrkException('keytool is not on PATH (install a JDK 17+).');

  info('This creates the Android UPLOAD key for ${cfg.app}:');
  info('  key:      $keystore');
  info('  settings: $settings');
  info('Google Play keeps the real app signing key; this key only proves uploads come from you.\n');

  final name = dname ?? _askDname();
  final password = readSecret('New key password (12+ characters): ');
  if (password.length < 12) throw FrkException('use at least 12 characters.');
  if (readSecret('Type it again: ') != password) throw FrkException('the passwords did not match.');

  ensurePrivateDir(p.join(homeDir(), '.android-keys'));
  ensurePrivateDir(keyDir);
  final env = childEnvironment(extra: {'FRK_KEYTOOL_PASS': password});
  captureOrThrow(
    'keytool',
    [
      '-genkeypair',
      '-keystore',
      keystore,
      '-storetype',
      'PKCS12',
      '-keyalg',
      'RSA',
      '-keysize',
      '4096',
      '-validity',
      '10000',
      '-alias',
      'upload',
      '-dname',
      name,
      '-storepass:env',
      'FRK_KEYTOOL_PASS',
      '-keypass:env',
      'FRK_KEYTOOL_PASS'
    ],
    what: 'keytool could not create the key',
    environment: env,
  );
  makePrivate(keystore);
  captureOrThrow(
    'keytool',
    ['-export', '-rfc', '-keystore', keystore, '-alias', 'upload', '-file', pem, '-storepass:env', 'FRK_KEYTOOL_PASS'],
    what: 'keytool could not export the certificate',
    environment: env,
  );
  makePrivate(pem);

  ensurePrivateDir(secretsRoot());
  ensurePrivateDir(p.dirname(settings));
  // Create the file private from the start, then write it.
  File(settings).createSync();
  makePrivate(settings);
  // PKCS12 keystores use one password for the store and the key.
  File(settings).writeAsStringSync([
    '# Android signing for ${cfg.app}. Read by frk; never commit or share this file.',
    'ANDROID_KEYSTORE=$keystore',
    'ANDROID_STORE_PASSWORD=$password',
    'ANDROID_KEY_ALIAS=upload',
    'ANDROID_KEY_PASSWORD=$password',
    '',
  ].join('\n'));

  final cert = readSigningKey(AndroidSigning.load(a.secrets, repoRoot: cfg.root));
  info('''

Created. Certificate: ${cert.owner}
SHA-256: ${cert.prettySha256}

Do these now:
  1. Save the password in your password manager, and attach $keystore
     (and $pem) to the same entry. Without them you can't upload updates
     until Google resets the upload key, which takes days.
  2. Pin the fingerprint in release.yaml:
       android:
         upload_cert_sha256: ${cert.prettySha256}
  3. Run: frk doctor''');
}

String _askDname() {
  info('Certificate details (shown to nobody but Google; use your business details):');
  final cn = prompt('  Name (CN), e.g. company or your name');
  final o = prompt('  Organisation (O)', defaultValue: cn);
  final l = prompt('  City (L)');
  final st = prompt('  State or region (ST)');
  final c = prompt('  Two-letter country code (C), e.g. US, GB, AU').toUpperCase();
  if (cn.isEmpty) throw FrkException('a name is required.');
  if (!RegExp(r'^[A-Z]{2}$').hasMatch(c)) throw FrkException('the country code must be two letters.');
  String esc(String v) => v.replaceAll(',', r'\,');
  return [
    'CN=${esc(cn)}',
    if (o.isNotEmpty) 'O=${esc(o)}',
    if (l.isNotEmpty) 'L=${esc(l)}',
    if (st.isNotEmpty) 'ST=${esc(st)}',
    'C=$c',
  ].join(', ');
}
