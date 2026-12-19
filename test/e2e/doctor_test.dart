// `frk doctor` with a real keytool-made upload key (skipped without a JDK).
@TestOn('mac-os || linux')
library;

import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../support/harness.dart';

void main() {
  final hasKeytool = Process.runSync('which', ['keytool']).exitCode == 0;
  group('doctor with a real key', skip: hasKeytool ? null : 'keytool not installed', () => _tests());
}

void _tests() {
  late Sandbox s;
  late String keystore;
  // A throwaway value made per run.
  final password = 'throwaway-${Random.secure().nextInt(1 << 32).toRadixString(36)}';

  setUp(() {
    s = Sandbox()..webApp(releaseYaml: 'app: demo\ntargets: [android]\nandroid:\n  application_id: com.example.demo\n');
    s.write('android/app/build.gradle', '// Groovy build file\n// FRK_RELEASE_SIGNING snippet installed\n');
    s.git(['add', '.']);
    s.git(['commit', '-qm', 'android']);
    final keyDir = Directory(p.join(s.root, 'keys'))..createSync();
    Process.runSync('chmod', ['700', keyDir.path]);
    keystore = p.join(keyDir.path, 'upload.p12');
    final r = Process.runSync('keytool', [
      '-genkeypair', '-keystore', keystore, '-storetype', 'PKCS12', '-keyalg', 'RSA', '-keysize', '2048', //
      '-validity', '30', '-alias', 'upload', '-dname', 'CN=Frk Test, C=AU',
      '-storepass:env', 'FRK_TEST_KEYTOOL_PASS', '-keypass:env', 'FRK_TEST_KEYTOOL_PASS',
    ], environment: {
      'FRK_TEST_KEYTOOL_PASS': password
    });
    expect(r.exitCode, 0, reason: '${r.stderr}');
    Process.runSync('chmod', ['600', keystore]);
    final settings = File(p.join(s.configHome, 'demo', 'android-signing.env'))..parent.createSync(recursive: true);
    settings.writeAsStringSync('ANDROID_KEYSTORE=$keystore\nANDROID_STORE_PASSWORD=$password\n'
        'ANDROID_KEY_ALIAS=upload\nANDROID_KEY_PASSWORD=$password\n');
    for (final path in [s.configHome, settings.parent.path]) {
      Process.runSync('chmod', ['700', path]);
    }
    Process.runSync('chmod', ['600', settings.path]);
  });

  test('opens the key, finds the Groovy snippet and warns that the certificate expires soon', () {
    final r = s.frk(['doctor']);
    final out = '${r.stdout}';
    expect(out, contains("key 'upload' opens: CN=Frk Test, C=AU"), reason: output(r));
    expect(out, contains('android/app/build.gradle has the frk signing snippet'));
    expect(out, matches(RegExp(r'! the upload certificate expires on \d{4}-\d\d-\d\d \(in (29|30) days\)')));
    expect(out, contains('pin it in release.yaml'));
    expect(out, isNot(contains(password)));
  });

  test('a wrong pinned fingerprint is a problem', () {
    s.write('release.yaml',
        'app: demo\ntargets: [android]\nandroid:\n  application_id: com.example.demo\n  upload_cert_sha256: "${'AB' * 32}"\n');
    final r = s.frk(['doctor']);
    expect(r.exitCode, 1);
    expect('${r.stdout}', contains('does NOT match upload_cert_sha256'));
  });

  test('--fix makes readable secrets private', () {
    final settings = p.join(s.configHome, 'demo', 'android-signing.env');
    Process.runSync('chmod', ['644', settings]);
    var r = s.frk(['doctor']);
    expect('${r.stdout}', contains('can be read by other users'));
    r = s.frk(['doctor', '--fix']);
    expect('${r.stdout}', contains('fixed: 644 -> 600'));
    expect(File(settings).statSync().mode & 0x1FF, 0x180);
  });
}
