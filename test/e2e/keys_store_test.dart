// `frk keys status`, `frk keys import` and the doctor's frk store section.
@TestOn('mac-os || linux')
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_release_kit/src/commands/keys_store.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../support/harness.dart';

const _androidYaml = 'app: demo\ntargets: [android]\nandroid:\n  application_id: com.example.demo\n';

void main() {
  test('reads the name, team and expiry from a decoded provisioning profile', () {
    final profile = parseProfilePlist('''
<plist version="1.0"><dict>
  <key>ExpirationDate</key>
  <date>2027-12-17T03:04:05Z</date>
  <key>Name</key>
  <string>My Little CRM Mac App Store</string>
  <key>TeamIdentifier</key>
  <array>
    <string>ABCDE12345</string>
  </array>
</dict></plist>''');
    expect(profile.name, 'My Little CRM Mac App Store');
    expect(profile.team, 'ABCDE12345');
    expect(profile.expires, DateTime.utc(2027, 12, 17, 3, 4, 5));
  });

  group('frk keys import', () {
    late Sandbox s;
    setUp(() => s = Sandbox()..webApp(releaseYaml: _androidYaml));

    String serviceAccount(String name, {String type = 'service_account'}) {
      final f = File(p.join(s.root, 'downloads', name))..parent.createSync(recursive: true);
      f.writeAsStringSync(jsonEncode({
        'type': type,
        'client_email': 'frk@example.iam.gserviceaccount.com',
        'private_key': '-----BEGIN PRIVATE KEY-----\nnot-a-real-key\n-----END PRIVATE KEY-----\n',
      }));
      return f.path;
    }

    test('copies a service-account key privately, keeps the original, and status never shows the private key', () {
      final source = serviceAccount('play.json');
      var r = s.frk(['keys', 'import', 'google', '--team', 'repasscloud', source, '--dry-run']);
      expect(r.exitCode, 0, reason: output(r));
      expect(Directory(s.frkHome).existsSync(), isFalse);

      r = s.frk(['keys', 'import', 'google', '--team', 'repasscloud', source, '--yes']);
      expect(r.exitCode, 0, reason: output(r));
      final dest = p.join(s.frkHome, 'teams', 'repasscloud', 'google', 'play.json');
      expect(File(dest).readAsStringSync(), File(source).readAsStringSync());
      expect(File(dest).statSync().mode & 0x1FF, 0x180);
      expect(File(source).existsSync(), isTrue);

      r = s.frk(['keys', 'status', '--json']);
      expect('${r.stdout}', isNot(contains('PRIVATE KEY')));
      final item = ((jsonDecode('${r.stdout}') as Map)['items'] as List).single as Map;
      expect(item['kind'], 'service-account');
      expect(item['owner'], 'frk@example.iam.gserviceaccount.com');
      expect(item['used_by'], 'repasscloud');

      // A second import of the same file is a no-op, but leaves the copy private.
      Process.runSync('chmod', ['644', dest]);
      expect(s.frk(['keys', 'import', 'google', '--team', 'repasscloud', source, '--yes']).exitCode, 0);
      expect(File(dest).statSync().mode & 0x1FF, 0x180);
    });

    test('a malformed service-account key is refused on import and reported, not crashed on, by status and doctor', () {
      final bad = File(p.join(s.root, 'downloads', 'bad.json'))..parent.createSync(recursive: true);
      bad.writeAsStringSync(jsonEncode({'type': 'service_account', 'client_email': 42, 'private_key': 'k'}));
      var r = s.frk(['keys', 'import', 'google', '--team', 't', bad.path, '--yes']);
      expect(r.exitCode, 1, reason: output(r));
      expect('${r.stderr}', contains('malformed client_email'));

      // Already in the store (put there by hand): reported alongside the good key.
      final dir = p.join(s.frkHome, 'teams', 't', 'google');
      Directory(dir).createSync(recursive: true);
      File(p.join(dir, 'bad.json')).writeAsStringSync(bad.readAsStringSync());
      File(p.join(dir, 'good.json')).writeAsStringSync(File(serviceAccount('good.json')).readAsStringSync());
      for (final f in Directory(s.frkHome).listSync(recursive: true)) {
        Process.runSync('chmod', [f is Directory ? '700' : '600', f.path]);
      }
      Process.runSync('chmod', ['700', s.frkHome]);
      r = s.frk(['keys', 'status']);
      expect(r.exitCode, 1, reason: output(r));
      expect('${r.stdout}', contains('frk@example.iam.gserviceaccount.com'));
      expect('${r.stdout}', contains('malformed client_email'));
      expect('${r.stderr}', isNot(contains('TypeError')));
      r = s.frk(['doctor']);
      expect('${r.stderr}${r.stdout}', isNot(contains('TypeError')));
    });

    test('refuses wrong files, a .p8, bad team names and overwriting a different file', () {
      final notSa = serviceAccount('other.json', type: 'authorized_user');
      expect('${s.frk(['keys', 'import', 'google', '--team', 't', notSa, '--yes']).stderr}',
          contains('not a Google service-account key'));
      final p8 = File(p.join(s.root, 'AuthKey_X.p8'))..writeAsStringSync('k');
      expect('${s.frk(['keys', 'import', 'apple', '--team', 't', p8.path, '--yes']).stderr}',
          contains('~/.appstoreconnect/private_keys/'));
      expect('${s.frk(['keys', 'import', 'google', '--team', '../x', notSa]).stderr}', contains('--team'));
      expect(s.frk(['keys', 'import', 'google', notSa]).exitCode, 2);

      // Two different files with the same name in one call.
      final twin = File(p.join(s.root, 'elsewhere', 'other.json'))..parent.createSync();
      twin.writeAsStringSync(jsonEncode({'type': 'service_account', 'client_email': 'b@x', 'private_key': 'k'}));
      final first = serviceAccount('other.json');
      expect('${s.frk(['keys', 'import', 'google', '--team', 'u', first, twin.path, '--yes']).stderr}',
          contains('same name but different contents'));
      expect(Directory(p.join(s.frkHome, 'teams', 'u')).existsSync(), isFalse);

      final good = serviceAccount('play.json');
      final dest = File(p.join(s.frkHome, 'teams', 't', 'google', 'play.json'))..parent.createSync(recursive: true);
      dest.writeAsStringSync('{}');
      final r = s.frk(['keys', 'import', 'google', '--team', 't', good, '--yes']);
      expect(r.exitCode, 1);
      expect('${r.stderr}', contains('never overwrites'));
      expect(dest.readAsStringSync(), '{}');
    });
  });

  final hasKeytool = Process.runSync('which', ['keytool']).exitCode == 0;
  group('certificates in the store', skip: hasKeytool ? null : 'keytool not installed', () {
    late Sandbox s;
    setUp(() => s = Sandbox()..webApp(releaseYaml: _androidYaml));

    /// A DER certificate valid from [startDays] ago for [days] days.
    String certificate(String name, {required int days, int startDays = 0}) {
      final dir = Directory(p.join(s.root, 'certs'))..createSync(recursive: true);
      final ks = p.join(dir.path, '$name.p12');
      final env = {'FRK_TEST_KEYTOOL_PASS': 'throwaway-password'};
      var r = Process.runSync(
          'keytool',
          [
            '-genkeypair', '-keystore', ks, '-storetype', 'PKCS12', '-keyalg', 'RSA', '-keysize', '2048', //
            '-validity', '$days', if (startDays > 0) ...['-startdate', '-${startDays}d'],
            '-alias', 'k', '-dname', 'CN=$name, C=AU',
            '-storepass:env', 'FRK_TEST_KEYTOOL_PASS', '-keypass:env', 'FRK_TEST_KEYTOOL_PASS',
          ],
          environment: env);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      final cer = p.join(dir.path, '$name.cer');
      r = Process.runSync('keytool',
          ['-exportcert', '-keystore', ks, '-alias', 'k', '-file', cer, '-storepass:env', 'FRK_TEST_KEYTOOL_PASS'],
          environment: env);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      return cer;
    }

    test('status shows owner and expiry; doctor flags expired and soon-expiring certificates', () {
      final good = certificate('Good', days: 400);
      final soon = certificate('Soon', days: 10);
      final old = certificate('Old', days: 1, startDays: 5);
      var r = s.frk(['keys', 'import', 'apple', '--team', 'S4B6L5VAFG', good, soon, old, '--yes']);
      expect(r.exitCode, 0, reason: output(r));

      r = s.frk(['keys', 'status', '--json']);
      expect(r.exitCode, 1, reason: 'an expired certificate makes status fail\n${output(r)}');
      final byName = {
        for (final i in (jsonDecode('${r.stdout}') as Map)['items'] as List) p.basename((i as Map)['path'] as String): i
      };
      expect(byName['Good.cer']!['status'], 'ok');
      expect(byName['Good.cer']!['owner'], 'CN=Good, C=AU');
      expect(byName['Soon.cer']!['status'], 'expiring');
      expect(byName['Old.cer']!['status'], 'expired');

      r = s.frk(['doctor']);
      final out = '${r.stdout}';
      expect(out, contains('frk store  (${s.frkHome})'), reason: output(r));
      expect(out, contains('layout version 1'));
      expect(out, contains('certificate Old.cer (S4B6L5VAFG) expired on'));
      expect(out, contains('! certificate Soon.cer (S4B6L5VAFG) expires on'));
      expect(out, isNot(contains('Good.cer')));
    });

    test('doctor finds a loose file anywhere in the store, and --fix makes it private', () {
      final good = certificate('Good', days: 400);
      s.frk(['keys', 'import', 'apple', '--team', 'T', good, '--yes']);
      final dest = p.join(s.frkHome, 'teams', 'T', 'apple', 'Good.cer');
      Process.runSync('chmod', ['644', dest]);
      var r = s.frk(['doctor']);
      expect('${r.stdout}', contains('644 $dest can be read by other users'), reason: output(r));
      r = s.frk(['doctor', '--fix']);
      expect('${r.stdout}', contains('fixed: 644 -> 600 $dest'));
      expect(File(dest).statSync().mode & 0x1FF, 0x180);
    });
  });

  test('doctor lists frk 0.2 settings that have not been migrated', () {
    final s = Sandbox()..webApp(releaseYaml: 'app: demo\ntargets: [web]\n');
    final keystore = File(p.join(s.root, 'k.p12'))..writeAsStringSync('k');
    final settings = File(p.join(s.configHome, 'other-app', 'android-signing.env'))..parent.createSync(recursive: true);
    settings.writeAsStringSync('ANDROID_KEYSTORE=${keystore.path}\n');
    final r = s.frk(['doctor']);
    expect('${r.stdout}', contains('frk 0.2 settings not yet in the store: other-app. Run: frk migrate'),
        reason: output(r));
  });
}
