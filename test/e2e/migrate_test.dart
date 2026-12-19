// `frk migrate`: frk 0.2 settings into the frk store (needs a JDK).
@TestOn('mac-os || linux')
library;

import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../support/harness.dart';

const _androidYaml = 'app: demo\ntargets: [android]\nandroid:\n  application_id: com.example.demo\n';

void _chmod(String mode, String path) => Process.runSync('chmod', [mode, path]);
int _mode(String path) => File(path).statSync().mode & 0x1FF;

void main() {
  final hasKeytool = Process.runSync('which', ['keytool']).exitCode == 0;
  group('frk migrate', skip: hasKeytool ? null : 'keytool not installed', () => _tests());
}

void _tests() {
  late Sandbox s;
  final password = 'throwaway-${Random.secure().nextInt(1 << 32).toRadixString(36)}';

  String legacyDir(String app) => p.join(s.configHome, app);
  String storeDir(String app) => p.join(s.frkHome, 'apps', app, 'android');

  /// A keystore at [path] and frk 0.2 settings for [app] pointing at it.
  void legacyApp(String app, String path, {String? storePassword, bool pem = false, String extra = ''}) {
    Directory(p.dirname(path)).createSync(recursive: true);
    _chmod('700', p.dirname(path));
    final r = Process.runSync('keytool', [
      '-genkeypair', '-keystore', path, '-storetype', 'PKCS12', '-keyalg', 'RSA', '-keysize', '2048', //
      '-validity', '400', '-alias', 'upload', '-dname', 'CN=$app, C=AU',
      '-storepass:env', 'FRK_TEST_KEYTOOL_PASS', '-keypass:env', 'FRK_TEST_KEYTOOL_PASS',
    ], environment: {
      'FRK_TEST_KEYTOOL_PASS': password
    });
    expect(r.exitCode, 0, reason: '${r.stderr}');
    _chmod('600', path);
    if (pem) File(p.join(p.dirname(path), 'upload-certificate.pem')).writeAsStringSync('-----BEGIN CERTIFICATE-----\n');
    final settings = File(p.join(legacyDir(app), 'android-signing.env'))..parent.createSync(recursive: true);
    settings.writeAsStringSync('# my old settings\nANDROID_KEYSTORE=$path\n'
        'ANDROID_STORE_PASSWORD=${storePassword ?? password}\nANDROID_KEY_ALIAS=upload\n'
        'ANDROID_KEY_PASSWORD=$password\n$extra');
    _chmod('700', s.configHome);
    _chmod('700', settings.parent.path);
    _chmod('600', settings.path);
  }

  setUp(() {
    s = Sandbox()..webApp(releaseYaml: _androidYaml);
    s.write('android/app/build.gradle', '// FRK_RELEASE_SIGNING snippet installed\n');
  });

  test('--dry-run lists the plan and copies nothing', () {
    legacyApp('demo', p.join(s.root, 'android-keys', 'demo', 'upload.p12'));
    final r = s.frk(['migrate', '--dry-run']);
    expect(r.exitCode, 0, reason: output(r));
    expect('${r.stdout}', contains('demo: copy ${p.join(s.root, 'android-keys', 'demo', 'upload.p12')}'));
    expect('${r.stdout}', contains('Dry run'));
    expect(Directory(s.frkHome).existsSync(), isFalse);
  });

  test('copies a flat keystore and a folder keystore, keeps every other line, and leaves the originals', () {
    final flat = p.join(s.root, 'android-keys', 'mylittlecrm-release.jks');
    final folder = p.join(s.root, 'android-keys', 'demo', 'upload.p12');
    legacyApp('crm', flat);
    legacyApp('demo', folder, pem: true);

    final r = s.frk(['migrate', '--yes']);
    expect(r.exitCode, 0, reason: output(r));
    expect('${r.stdout}', contains('key opens, certificate matches'));
    expect('${r.stdout}${r.stderr}', isNot(contains(password)));

    for (final (app, keystore) in [('crm', flat), ('demo', folder)]) {
      final copy = p.join(storeDir(app), p.basename(keystore));
      expect(File(copy).readAsBytesSync(), File(keystore).readAsBytesSync());
      expect(_mode(copy), 0x180);
      final settings = File(p.join(storeDir(app), 'signing.env'));
      expect(settings.readAsStringSync(),
          startsWith('# my old settings\nANDROID_KEYSTORE=$copy\nANDROID_STORE_PASSWORD='));
      expect(_mode(settings.path), 0x180);
      expect(File(keystore).existsSync(), isTrue, reason: 'the original stays');
      expect(File(p.join(legacyDir(app), 'android-signing.env')).existsSync(), isTrue);
      expect(File(p.join(legacyDir(app), 'MIGRATED.txt')).readAsStringSync(), contains(settings.path));
    }
    expect(File(p.join(storeDir('demo'), 'upload-certificate.pem')).existsSync(), isTrue);
    for (final dir in [s.frkHome, p.join(s.frkHome, 'apps'), p.join(s.frkHome, 'apps', 'demo'), storeDir('demo')]) {
      expect(FileStat.statSync(dir).mode & 0x1FF, 0x1C0, reason: dir);
    }
    expect(File(p.join(s.frkHome, 'store.yaml')).readAsStringSync(), contains('schema_version: 1'));

    final doctor = s.frk(['doctor']);
    expect('${doctor.stdout}', contains('signing settings: ${p.join(storeDir('demo'), 'signing.env')}'),
        reason: output(doctor));
    expect('${doctor.stdout}', isNot(contains('frk 0.2 location')));

    final again = s.frk(['migrate', '--yes']);
    expect(again.exitCode, 0);
    expect('${again.stdout}', contains('demo: already in the store'));
  });

  test('a rerun after an interrupted copy finishes the job', () {
    final keystore = p.join(s.root, 'android-keys', 'demo', 'upload.p12');
    legacyApp('demo', keystore);
    Directory(storeDir('demo')).createSync(recursive: true);
    final staged = p.join(storeDir('demo'), 'upload.p12');
    File(keystore).copySync(staged);
    _chmod('644', staged);
    final r = s.frk(['migrate', '--yes']);
    expect(r.exitCode, 0, reason: output(r));
    expect(File(p.join(storeDir('demo'), 'signing.env')).existsSync(), isTrue);
    expect(_mode(staged), 0x180, reason: 'a reused copy is made private');
  });

  test('a different file already in the store is not overwritten', () {
    legacyApp('demo', p.join(s.root, 'android-keys', 'demo', 'upload.p12'));
    Directory(storeDir('demo')).createSync(recursive: true);
    File(p.join(storeDir('demo'), 'upload.p12')).writeAsStringSync('something else');
    final r = s.frk(['migrate', '--yes']);
    expect(r.exitCode, 1, reason: output(r));
    expect('${r.stdout}', contains('already exists and is a different file'));
    expect(File(p.join(storeDir('demo'), 'upload.p12')).readAsStringSync(), 'something else');
  });

  test('settings whose key does not open are left in use, and the store gets no settings file', () {
    legacyApp('demo', p.join(s.root, 'android-keys', 'demo', 'upload.p12'), storePassword: 'wrong-password');
    final r = s.frk(['migrate', '--yes']);
    expect(r.exitCode, 1, reason: output(r));
    expect(File(p.join(storeDir('demo'), 'signing.env')).existsSync(), isFalse);
    expect(File(p.join(legacyDir('demo'), 'MIGRATED.txt')).existsSync(), isFalse);
  });

  test('without a terminal it needs --yes', () {
    legacyApp('demo', p.join(s.root, 'android-keys', 'demo', 'upload.p12'));
    final r = s.frk(['migrate']);
    expect(r.exitCode, 1);
    expect('${r.stderr}', contains('frk migrate --yes'));
  });

  test('--cleanup removes migrated settings folders only, and never a keystore', () {
    final keystore = p.join(s.root, 'android-keys', 'demo', 'upload.p12');
    legacyApp('demo', keystore);
    legacyApp('other', p.join(s.root, 'android-keys', 'other', 'upload.p12'));
    expect('${s.frk(['migrate', '--cleanup', '--yes']).stdout}', contains('Nothing to clean up'));

    Directory(p.join(legacyDir('other'))).deleteSync(recursive: true);
    expect(s.frk(['migrate', '--yes']).exitCode, 0);
    final r = s.frk(['migrate', '--cleanup', '--yes']);
    expect(r.exitCode, 0, reason: output(r));
    expect(Directory(legacyDir('demo')).existsSync(), isFalse);
    expect(Directory(s.configHome).existsSync(), isFalse);
    expect(File(keystore).existsSync(), isTrue);
    expect('${r.stdout}', contains('original keystores were left in place'));
  });

  test('--cleanup keeps a folder that holds the keystore or a file: password still in use', () {
    // Keystore inside the old settings folder.
    legacyApp('inside', p.join(s.configHome, 'inside', 'upload.p12'));
    // A password file inside the old folder, referenced by the settings.
    legacyApp('withref', p.join(s.root, 'android-keys', 'withref', 'upload.p12'));
    final pw = p.join(legacyDir('withref'), 'pw.txt');
    File(pw).writeAsStringSync('$password\n');
    _chmod('600', pw);
    final env = File(p.join(legacyDir('withref'), 'android-signing.env'));
    env.writeAsStringSync(env
        .readAsStringSync()
        .replaceFirst(RegExp(r'ANDROID_STORE_PASSWORD=.*'), 'ANDROID_STORE_PASSWORD_REF=file:$pw'));

    expect(s.frk(['migrate', '--yes']).exitCode, 0);
    final r = s.frk(['migrate', '--cleanup', '--yes']);
    expect(r.exitCode, 1, reason: output(r));
    expect('${r.stderr}', contains('kept ${legacyDir('inside')}'));
    expect('${r.stderr}', contains('kept ${legacyDir('withref')}'));
    expect(File(p.join(legacyDir('inside'), 'upload.p12')).existsSync(), isTrue);
    expect(File(pw).existsSync(), isTrue);
    // The migrated settings still open the key.
    s.write('release.yaml', '$_androidYaml  secrets: withref\n');
    final doctor = s.frk(['doctor']);
    expect('${doctor.stdout}', contains("key 'upload' opens"), reason: output(doctor));
  });

  test("--cleanup keeps one app's folder while another app's settings use a file inside it", () {
    legacyApp('a', p.join(s.root, 'android-keys', 'a', 'upload.p12'));
    legacyApp('b', p.join(s.root, 'android-keys', 'b', 'upload.p12'));
    // b's password lives in a's old folder.
    final pw = p.join(legacyDir('a'), 'b-password.txt');
    File(pw).writeAsStringSync('$password\n');
    _chmod('600', pw);
    final env = File(p.join(legacyDir('b'), 'android-signing.env'));
    env.writeAsStringSync(env
        .readAsStringSync()
        .replaceFirst(RegExp(r'ANDROID_STORE_PASSWORD=.*'), 'ANDROID_STORE_PASSWORD_REF=file:$pw'));
    // c is not migrated (its keystore is gone) but also uses a file in a's folder.
    legacyApp('c', p.join(s.root, 'android-keys', 'c', 'upload.p12'));
    File(p.join(s.root, 'android-keys', 'c', 'upload.p12')).deleteSync();
    File(p.join(legacyDir('c'), 'android-signing.env'))
        .writeAsStringSync('ANDROID_KEYSTORE=${p.join(legacyDir('a'), 'c.p12')}\n');

    s.frk(['migrate', '--yes']);
    final r = s.frk(['migrate', '--cleanup', '--yes']);
    expect(r.exitCode, 1, reason: output(r));
    expect('${r.stderr}', contains('kept ${legacyDir('a')}'));
    expect(File(pw).existsSync(), isTrue);
    expect(Directory(legacyDir('b')).existsSync(), isFalse, reason: 'b has nothing in use in its own folder');
  });

  test('--cleanup follows symlinks: a file: password linked from outside into the old folder keeps it', () {
    legacyApp('demo', p.join(s.root, 'android-keys', 'demo', 'upload.p12'));
    final target = p.join(legacyDir('demo'), 'password.txt');
    File(target).writeAsStringSync('$password\n');
    _chmod('600', target);
    final link = p.join(s.root, 'secrets', 'password.txt');
    Directory(p.dirname(link)).createSync();
    Link(link).createSync(target);
    final env = File(p.join(legacyDir('demo'), 'android-signing.env'));
    env.writeAsStringSync(env
        .readAsStringSync()
        .replaceFirst(RegExp(r'ANDROID_STORE_PASSWORD=.*'), 'ANDROID_STORE_PASSWORD_REF=file:$link'));

    expect(s.frk(['migrate', '--yes']).exitCode, 0);
    final r = s.frk(['migrate', '--cleanup', '--yes']);
    expect(r.exitCode, 1, reason: output(r));
    expect('${r.stderr}', contains('kept ${legacyDir('demo')}'));
    expect(File(target).existsSync(), isTrue);
  });

  test('copies and the settings file are written atomically: no temporary file is left, and stray ones block nothing',
      () {
    legacyApp('demo', p.join(s.root, 'android-keys', 'demo', 'upload.p12'));
    // What an interrupted write would leave behind.
    Directory(storeDir('demo')).createSync(recursive: true);
    File(p.join(storeDir('demo'), '.signing.env.tmp-99999')).writeAsStringSync('ANDROID_KEYSTORE=');
    File(p.join(storeDir('demo'), '.upload.p12.tmp-99999')).writeAsStringSync('partial');
    expect('${s.frk(['migrate', '--dry-run']).stdout}', contains('demo: copy'));
    expect(s.frk(['migrate', '--yes']).exitCode, 0);
    final leftovers = Directory(storeDir('demo'))
        .listSync()
        .map((e) => p.basename(e.path))
        .where((n) => n.contains('.tmp-') && !n.endsWith('.tmp-99999'));
    expect(leftovers, isEmpty);
    expect(File(p.join(storeDir('demo'), 'signing.env')).readAsStringSync(), contains('ANDROID_KEY_ALIAS=upload'));
  });

  test('doctor points to frk migrate while the old location is used', () {
    legacyApp('demo', p.join(s.root, 'android-keys', 'demo', 'upload.p12'));
    final r = s.frk(['doctor']);
    expect('${r.stdout}', contains('run `frk migrate`'), reason: output(r));
  });
}
