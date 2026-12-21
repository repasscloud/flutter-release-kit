// The frk store, secret references and `frk secrets`.
@TestOn('mac-os || linux')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../support/harness.dart';

const _androidYaml = 'app: demo\ntargets: [android]\nandroid:\n  application_id: com.example.demo\n';

void _private(String path) => Process.runSync('chmod', [FileSystemEntity.isDirectorySync(path) ? '700' : '600', path]);

/// Writes [content] to [path] with every folder from [root] down made 700 and the file 600.
void _writePrivate(String root, String path, String content) {
  File(path).parent.createSync(recursive: true);
  File(path).writeAsStringSync(content);
  for (var dir = p.dirname(path); dir == root || p.isWithin(root, dir); dir = p.dirname(dir)) {
    _private(dir);
  }
  _private(path);
}

void main() {
  group('frk secrets with file: and env: references', () {
    late Sandbox s;
    setUp(() => s = Sandbox()..webApp(releaseYaml: _androidYaml));

    test('set --stdin writes a private file; exists and delete report it; the value is never printed', () async {
      final secret = p.join(s.root, 'secrets', 'play.txt');
      final process = await s.startFrk(['secrets', 'set', 'file:$secret', '--stdin']);
      process.stdin.write('s3cret value\n');
      await process.stdin.close();
      final out = await process.stdout.transform(utf8.decoder).join();
      expect(await process.exitCode, 0, reason: out);
      expect(out, isNot(contains('s3cret')));
      expect(File(secret).readAsStringSync(), 's3cret value');
      expect(File(secret).statSync().mode & 0x1FF, 0x180);

      var r = s.frk(['secrets', 'exists', 'file:$secret']);
      expect(r.exitCode, 0, reason: output(r));
      expect('${r.stdout}', isNot(contains('s3cret')));

      r = s.frk(['secrets', 'delete', 'file:$secret', '--yes']);
      expect(r.exitCode, 0, reason: output(r));
      expect(File(secret).existsSync(), isFalse);
      expect(s.frk(['secrets', 'exists', 'file:$secret']).exitCode, 1);
    });

    test('env: references can be checked but not set', () {
      expect(s.frk(['secrets', 'exists', 'env:FRK_TEST_TOKEN'], env: {'FRK_TEST_TOKEN': 'x'}).exitCode, 0);
      expect(s.frk(['secrets', 'exists', 'env:FRK_TEST_TOKEN']).exitCode, 1);
      final r = s.frk(['secrets', 'set', 'env:FRK_TEST_TOKEN', '--stdin']);
      expect(r.exitCode, 1);
      expect('${r.stderr}', contains('cannot set an environment variable'));
    });

    test('bad references are refused with the list of backends', () {
      for (final bad in ['nocolon', 'vault:x', 'env:1BAD']) {
        final r = s.frk(['secrets', 'exists', bad]);
        expect(r.exitCode, 1, reason: '$bad\n${output(r)}');
      }
      expect('${s.frk(['secrets', 'exists', 'vault:x']).stderr}',
          contains('keychain, secret-service, wincred, env, file'));
    });

    test('wincred: says it is planned for 0.5.0 and points to the issue', () {
      final r = s.frk(['secrets', 'exists', 'wincred:x']);
      expect(r.exitCode, 1);
      expect('${r.stderr}', contains('planned for frk 0.5.0'));
      expect('${r.stderr}', contains('issues/75'));
    });

    test('ci-env lists the Android variable names', () {
      final r = s.frk(['secrets', 'ci-env', '--json']);
      expect(r.exitCode, 0, reason: output(r));
      final names = [for (final v in (jsonDecode('${r.stdout}') as Map)['variables'] as List) (v as Map)['name']];
      expect(names,
          ['FRK_ANDROID_KEYSTORE', 'FRK_ANDROID_STORE_PASSWORD', 'FRK_ANDROID_KEY_ALIAS', 'FRK_ANDROID_KEY_PASSWORD']);
    });

    test('doctor links the setup guide for this OS when it finds a problem', () {
      final r = s.frk(['doctor']);
      expect(r.exitCode, 1, reason: output(r));
      final os = Platform.isMacOS ? 'macos' : 'linux';
      expect(
          '${r.stdout}',
          contains(
              'Setting up this computer: https://github.com/repasscloud/flutter-release-kit/blob/main/doc/setup/$os.md'));
    });

    test('list reports a missing settings file and exits 1', () {
      final r = s.frk(['secrets', 'list', '--json']);
      expect(r.exitCode, 1, reason: output(r));
      final doc = jsonDecode('${r.stdout}') as Map;
      expect(doc['store'], s.frkHome);
      expect(((doc['secrets'] as List).single as Map)['available'], isFalse);
    });
  });

  group('keychain backend with a fake security tool', skip: Platform.isMacOS ? null : 'macOS only', () {
    late Sandbox s;
    setUp(() {
      s = Sandbox()..webApp(releaseYaml: _androidYaml);
      // Logs arguments and stdin separately, so the test can prove the value
      // only ever travels on stdin.
      s.fakeTool('security', '''
echo "args: \$*" >> "${s.callLog}"
case "\$1" in
  -i) cat > "${s.root}/security-stdin" ;;
  find-generic-password) [ -f "${s.root}/security-stdin" ] && printf 'from keychain\\n' || exit 44 ;;
  delete-generic-password) rm -f "${s.root}/security-stdin" ;;
esac
''');
    });

    test('set sends the value on stdin only, and the existing token_* naming (service, \$USER) is used', () async {
      final process =
          await s.startFrk(['secrets', 'set', 'keychain:apple:developer-id-p12', '--stdin'], env: {'USER': 'alice'});
      process.stdin.write(r'pa "ss\word');
      await process.stdin.close();
      expect(await process.exitCode, 0);
      expect(s.calls().join('\n'), isNot(contains('pa ')));
      expect(s.calls(), ['args: -i']);
      expect(
          File(p.join(s.root, 'security-stdin')).readAsStringSync(),
          'add-generic-password -U -a "alice" -s "apple:developer-id-p12" -l "frk: apple:developer-id-p12" '
          '-w "pa \\"ss\\\\word"\n');

      final r = s.frk(['secrets', 'exists', 'keychain:apple:developer-id-p12'], env: {'USER': 'alice'});
      expect(r.exitCode, 0, reason: output(r));
      expect(s.calls().last, 'args: find-generic-password -a alice -s apple:developer-id-p12 -w');
    });

    test('an explicit @account overrides the user', () {
      s.frk(['secrets', 'exists', 'keychain:svc@bob']);
      expect(s.calls().last, 'args: find-generic-password -a bob -s svc -w');
    });
  });

  group('secret-service backend with a fake secret-tool', skip: Platform.isWindows ? 'not on Windows' : null, () {
    late Sandbox s;
    late Directory items;

    // Matches items by attribute subset, as libsecret does. FAKE_SS=down
    // answers like a session with no Secret Service.
    setUp(() {
      s = Sandbox()..webApp(releaseYaml: _androidYaml);
      items = Directory(p.join(s.root, 'ss-items'))..createSync();
      s.fakeTool('secret-tool', '''
echo "args: \$*" >> "${s.callLog}"
if [ "\$FAKE_SS" = down ]; then
  echo 'secret-tool: Cannot autolaunch D-Bus without X11 \$DISPLAY' >&2; exit 1
fi
cmd=\$1; shift
[ "\$cmd" = search ] && shift  # --all
[ "\$cmd" = store ] && shift
want=" "
while [ \$# -ge 2 ]; do want="\$want\$1=\$2 "; shift 2; done
match() { for kv in \$want; do case "\$(head -n 1 "\$1")" in *" \$kv "*) ;; *) return 1 ;; esac; done; }
case "\$cmd" in
  store) f="${items.path}/\$(printf %s "\$want" | cksum | cut -d' ' -f1)"; printf '%s\\n' "\$want" > "\$f"; cat >> "\$f" ;;
  lookup) [ "\$FAKE_SS" = locked ] && exit 1
    for f in "${items.path}"/*; do [ -f "\$f" ] && match "\$f" && { tail -n +2 "\$f"; exit 0; }; done; exit 1 ;;
  search) for f in "${items.path}"/*; do [ -f "\$f" ] && match "\$f" && printf '[/1]\\nlabel = frk\\n'; done ;;
  clear) for f in "${items.path}"/*; do [ -f "\$f" ] && match "\$f" && rm "\$f"; done ;;
esac
''');
    });

    Future<int> set(String ref, String value) async {
      final process = await s.startFrk(['secrets', 'set', ref, '--stdin'], env: {'USER': 'alice'});
      process.stdin.write(value);
      await process.stdin.close();
      return process.exitCode;
    }

    test('store tags the item application=frk and reads the value on stdin; lookup returns it', () async {
      expect(await set('secret-service:frk:demo', 'hunter2-long'), 0);
      expect(s.calls().join('\n'), isNot(contains('hunter2')));
      expect(s.calls(), [
        'args: store --label=frk: frk:demo application frk service frk:demo account alice',
        'args: lookup service frk:demo account alice', // read back: no older item shadows it
      ]);
      final item = items.listSync().single as File;
      expect(item.readAsLinesSync().first, contains('application=frk'));
      expect(s.frk(['secrets', 'exists', 'secret-service:frk:demo'], env: {'USER': 'alice'}).exitCode, 0);
      expect(s.calls().last, 'args: lookup service frk:demo account alice',
          reason: 'reads match service and account only');
    });

    test('an item saved the old way (no application attribute) still reads and deletes', () async {
      File(p.join(items.path, 'old')).writeAsStringSync(' service=frk:demo account=alice \nold-value-123');
      var r = s.frk(['secrets', 'exists', 'secret-service:frk:demo'], env: {'USER': 'alice'});
      expect(r.exitCode, 0, reason: output(r));
      r = s.frk(['secrets', 'delete', 'secret-service:frk:demo', '--yes'], env: {'USER': 'alice'});
      expect(r.exitCode, 0, reason: output(r));
      expect(items.listSync(), isEmpty);
    });

    test('updating an old-style item replaces it, so the new value is what reads back', () async {
      // Regression: the new item (with application=frk) sat beside the old
      // one, and a read could still return the old value.
      File(p.join(items.path, '0legacy')).writeAsStringSync(' service=frk:demo account=alice \nold-value-123');
      expect(await set('secret-service:frk:demo', 'new-value-456'), 0);
      expect(items.listSync(), hasLength(1));
      expect((items.listSync().single as File).readAsStringSync(), contains('application=frk'));
      expect((items.listSync().single as File).readAsStringSync(), endsWith('new-value-456'));
      expect(s.calls().join('\n'), isNot(contains('new-value')));
    });

    test('a locked keyring that fails quietly is reported as locked, not as missing', () async {
      // Regression, found against a real gnome-keyring: with the login
      // keyring locked and no prompt possible, lookup exits 1 with nothing on
      // stderr, so frk said "is not stored".
      expect(await set('secret-service:frk:demo', 'hunter2-long'), 0);
      var r = s.frk(['secrets', 'exists', 'secret-service:frk:demo'], env: {'USER': 'alice', 'FAKE_SS': 'locked'});
      expect(r.exitCode, isNot(0));
      expect('${r.stderr}', contains('the item exists, but its keyring is locked'), reason: output(r));
      expect('${r.stdout}${r.stderr}', isNot(contains('is not stored')));
      expect('${r.stdout}${r.stderr}', isNot(contains('hunter2')));
      expect(s.calls().last, 'args: search --all service frk:demo account alice');

      r = s.frk(['secrets', 'exists', 'secret-service:frk:other'], env: {'USER': 'alice', 'FAKE_SS': 'locked'});
      expect(r.exitCode, 1, reason: 'nothing stored under that name: still "not stored"');
      expect('${r.stdout}', contains('is not stored'));
    });

    test('a missing secret and a missing or locked keyring are told apart', () async {
      var r = s.frk(['secrets', 'exists', 'secret-service:frk:demo'], env: {'USER': 'alice'});
      expect(r.exitCode, isNot(0));
      expect('${r.stdout}${r.stderr}', isNot(contains('Secret Service could not be used')));

      for (final args in [
        ['secrets', 'exists', 'secret-service:frk:demo'],
        ['secrets', 'delete', 'secret-service:frk:demo', '--yes'],
      ]) {
        r = s.frk(args, env: {'USER': 'alice', 'FAKE_SS': 'down'});
        expect(r.exitCode, isNot(0), reason: '$args');
        expect('${r.stderr}', contains('the Secret Service could not be used for secret-service:frk:demo'),
            reason: output(r));
        expect('${r.stderr}', contains('Cannot autolaunch D-Bus'));
        expect('${r.stderr}', contains('use a file: or env: reference'));
        expect('${r.stderr}', isNot(contains('is not stored')));
      }

      final process = await s.startFrk(['secrets', 'set', 'secret-service:frk:demo', '--stdin'],
          env: {'USER': 'alice', 'FAKE_SS': 'down'});
      process.stdin.write('hunter2-long');
      await process.stdin.close();
      final err = await process.stderr.transform(utf8.decoder).join();
      expect(await process.exitCode, isNot(0));
      expect(err, contains('keyring may be locked'));
      expect(err, isNot(contains('hunter2')));
    });

    test('doctor reports the active secret store', () {
      var out = '${s.frk(['doctor']).stdout}';
      if (Platform.isMacOS) {
        expect(out, contains('secret store: macOS keychain'));
        return;
      }
      expect(out, contains('secret store: Secret Service via secret-tool'));
      expect(s.calls().last, 'args: lookup application frk service frk-doctor-probe');
      out = '${s.frk(['doctor'], env: {'FAKE_SS': 'down'}).stdout}';
      expect(out, contains('the Secret Service is not available here (secret-tool: Cannot autolaunch D-Bus'));
      expect(out, contains('Use file: or env: references'));
    });
  });

  final hasKeytool = Process.runSync('which', ['keytool']).exitCode == 0;
  group('Android signing from the store, the old location and CI variables',
      skip: hasKeytool ? null : 'keytool not installed', () {
    late Sandbox s;
    late String keystore;
    final password = 'throwaway-${Random.secure().nextInt(1 << 32).toRadixString(36)}';

    String storeSettings() => p.join(s.frkHome, 'apps', 'demo', 'android', 'signing.env');
    String legacySettings() => p.join(s.configHome, 'demo', 'android-signing.env');

    setUp(() {
      s = Sandbox()..webApp(releaseYaml: _androidYaml);
      s.write('android/app/build.gradle', '// FRK_RELEASE_SIGNING snippet installed\n');
      s.git(['add', '.']);
      s.git(['commit', '-qm', 'android']);
      final keyDir = Directory(p.join(s.root, 'keys'))..createSync();
      _private(keyDir.path);
      keystore = p.join(keyDir.path, 'upload.p12');
      final r = Process.runSync('keytool', [
        '-genkeypair', '-keystore', keystore, '-storetype', 'PKCS12', '-keyalg', 'RSA', '-keysize', '2048', //
        '-validity', '400', '-alias', 'upload', '-dname', 'CN=Frk Store Test, C=AU',
        '-storepass:env', 'FRK_TEST_KEYTOOL_PASS', '-keypass:env', 'FRK_TEST_KEYTOOL_PASS',
      ], environment: {
        'FRK_TEST_KEYTOOL_PASS': password
      });
      expect(r.exitCode, 0, reason: '${r.stderr}');
      _private(keystore);
    });

    test('the old location still works, and doctor says where new keys go', () {
      _writePrivate(s.configHome, legacySettings(),
          'ANDROID_KEYSTORE=$keystore\nANDROID_STORE_PASSWORD=$password\nANDROID_KEY_ALIAS=upload\nANDROID_KEY_PASSWORD=$password\n');
      final r = s.frk(['doctor']);
      final out = '${r.stdout}';
      expect(out, contains("key 'upload' opens: CN=Frk Store Test, C=AU"), reason: output(r));
      expect(out, contains('frk 0.2 location'));
      expect(out, contains(storeSettings()));
      expect(out, isNot(contains(password)));
    });

    test('the store wins over the old location, and passwords can be file: references', () {
      _writePrivate(s.configHome, legacySettings(), 'ANDROID_KEYSTORE=/nonexistent\n');
      final secret = p.join(s.root, 'pw.txt');
      _writePrivate(s.root, secret, '$password\n');
      _writePrivate(
          s.frkHome,
          storeSettings(),
          'ANDROID_KEYSTORE=$keystore\nANDROID_STORE_PASSWORD_REF=file:$secret\nANDROID_KEY_ALIAS=upload\n'
          'ANDROID_KEY_PASSWORD_REF=file:$secret\n');
      final r = s.frk(['doctor']);
      expect('${r.stdout}', contains('signing settings: ${storeSettings()}'), reason: output(r));
      expect('${r.stdout}', contains("key 'upload' opens"));
      expect('${r.stdout}', isNot(contains('frk 0.2 location')));

      final list = jsonDecode('${s.frk(['secrets', 'list', '--json']).stdout}') as Map;
      expect([for (final u in list['secrets'] as List) (u as Map)['available']], [true, true]);
    });

    test('a password and its _REF together are refused', () {
      _writePrivate(
          s.frkHome,
          storeSettings(),
          'ANDROID_KEYSTORE=$keystore\nANDROID_STORE_PASSWORD=x\nANDROID_STORE_PASSWORD_REF=env:X\n'
          'ANDROID_KEY_ALIAS=upload\nANDROID_KEY_PASSWORD=x\n');
      final r = s.frk(['doctor']);
      expect('${r.stdout}', contains('sets both ANDROID_STORE_PASSWORD and ANDROID_STORE_PASSWORD_REF'),
          reason: output(r));
    });

    test('a missing referenced secret names the command that stores it', () {
      _writePrivate(
          s.frkHome,
          storeSettings(),
          'ANDROID_KEYSTORE=$keystore\nANDROID_STORE_PASSWORD_REF=env:FRK_TEST_MISSING\nANDROID_KEY_ALIAS=upload\n'
          'ANDROID_KEY_PASSWORD=x\n');
      final r = s.frk(['doctor']);
      expect('${r.stdout}', contains('FRK_TEST_MISSING is not set'), reason: output(r));
    });

    test('CI can give FRK_ANDROID_* variables instead of a settings file', () {
      final r = s.frk([
        'doctor'
      ], env: {
        'FRK_ANDROID_KEYSTORE': keystore,
        'FRK_ANDROID_STORE_PASSWORD': password,
        'FRK_ANDROID_KEY_ALIAS': 'upload',
        'FRK_ANDROID_KEY_PASSWORD': password,
      });
      expect('${r.stdout}', contains('signing settings: FRK_ANDROID_* environment variables'), reason: output(r));
      expect('${r.stdout}', contains("key 'upload' opens"));
      expect('${r.stdout}', isNot(contains(password)));
    });

    test('an incomplete set of CI variables names the missing one', () {
      final r = s.frk(['doctor'], env: {'FRK_ANDROID_KEYSTORE': keystore, 'FRK_ANDROID_KEY_ALIAS': 'upload'});
      expect('${r.stdout}', contains('missing FRK_ANDROID_STORE_PASSWORD'), reason: output(r));
    });
  });
}
