// `frk install` with fake flutter, adb and bundletool on PATH.
@TestOn('mac-os || linux')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../support/harness.dart';

// A throwaway value made per run, with a space to prove nothing splits it.
final _password = 'throwaway ${Random.secure().nextInt(1 << 32).toRadixString(36)}';

void main() {
  late Sandbox s;
  late String secretsLog;

  setUp(() {
    s = Sandbox();
    secretsLog = p.join(s.root, 'secrets.log');
    s.fakeFlutter(
        devicesJson: '[{"id":"emulator-5554","name":"Pixel 9","targetPlatform":"android-arm64",'
            '"emulator":true,"isSupported":true}]');
    s.fakeTool('adb', '''
echo "adb \$*" >> "${s.callLog}"
case "\$*" in
  *"dumpsys package"*) [ -n "\$FAKE_INSTALLED" ] && echo "    versionCode=\$FAKE_INSTALLED minSdk=21 targetSdk=35" ;;
esac
exit 0
''');
    s.fakeTool('bundletool', '''
echo "bundletool \$*" >> "${s.callLog}"
for a in "\$@"; do
  case "\$a" in
    --ks-pass=file:*|--key-pass=file:*) f="\${a#*=file:}"; cat "\$f" >> "$secretsLog"; echo >> "$secretsLog"
      ls -l "\$f" | cut -c1-10 >> "$secretsLog" ;;
    --output=*) touch "\${a#--output=}" ;;
  esac
done
# FAKE_BUNDLETOOL=slow: note where the password file is, then hang in build-apks.
if [ "\$FAKE_BUNDLETOOL" = slow ] && [ "\$1" = build-apks ]; then
  for a in "\$@"; do case "\$a" in --ks-pass=file:*) echo "\${a#*=file:}" > "${s.root}/passfile" ;; esac; done
  sleep 30
fi
exit 0
''');
    s.write('pubspec.yaml', 'name: demo\nversion: 1.0.0+5\n');
    s.write('release.yaml', 'app: demo\ntargets: [android]\nandroid:\n  application_id: com.example.demo\n');
    s.write('dist/v1.0.0/demo-1.0.0+5.aab', 'aab');
    s.write('dist/v1.0.0/demo-1.0.0+5.apk', 'apk');
    // Signing settings outside the repository, private as frk requires.
    final keyDir = Directory(p.join(s.root, 'keys'))..createSync();
    final keystore = File(p.join(keyDir.path, 'upload.p12'))..writeAsStringSync('ks');
    final settings = File(p.join(s.configHome, 'demo', 'android-signing.env'))..parent.createSync(recursive: true);
    settings.writeAsStringSync('ANDROID_KEYSTORE=${keystore.path}\nANDROID_STORE_PASSWORD=$_password\n'
        'ANDROID_KEY_ALIAS=upload\nANDROID_KEY_PASSWORD=$_password\n');
    Process.runSync('chmod', ['600', settings.path]);
  });

  test('installs the .aab through bundletool, passing passwords only in private files', () {
    final r = s.frk(['install', 'v1.0.0', 'Pixel 9', '--launch'], env: {'FAKE_INSTALLED': '3'});
    expect(r.exitCode, 0, reason: output(r));
    final calls = s.calls();
    final build = calls.singleWhere((c) => c.startsWith('bundletool build-apks'));
    expect(build, contains('--bundle=${p.join(s.repo, 'dist/v1.0.0/demo-1.0.0+5.aab')}'));
    expect(build, contains('--device-id=emulator-5554'));
    expect(build, contains('--ks-key-alias=upload'));
    expect(calls.where((c) => c.startsWith('bundletool install-apks')), hasLength(1));
    expect(calls.any((c) => c.contains('monkey -p com.example.demo')), isTrue);

    // bundletool read the passwords from files only it and the user could read...
    expect(File(secretsLog).readAsLinesSync(), [_password, '-rw-------', _password, '-rw-------']);
    // ...which never appeared on a command line or in frk's output...
    expect(calls.join('\n'), isNot(contains(_password)));
    expect(output(r), isNot(contains(_password)));
    // ...and were deleted afterwards.
    final apks = RegExp(r'--output=(\S+)').firstMatch(build)![1]!;
    expect(Directory(p.dirname(apks)).existsSync(), isFalse);
    expect('${r.stdout}', contains('Updating build 3 to 5'));
  });

  test('Ctrl-C during bundletool still deletes the password files (exit 130)', () async {
    final process = await s.startFrk(['install', 'v1.0.0', 'Pixel 9'], env: {'FAKE_BUNDLETOOL': 'slow'});
    final out = StringBuffer();
    process.stdout.transform(utf8.decoder).listen(out.write);
    process.stderr.transform(utf8.decoder).listen(out.write);
    final marker = File(p.join(s.root, 'passfile'));
    final deadline = DateTime.now().add(const Duration(seconds: 20));
    while (!marker.existsSync() && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    final passFile = marker.readAsStringSync().trim();
    expect(File(passFile).existsSync(), isTrue, reason: 'the file exists while bundletool runs');
    process.kill(ProcessSignal.sigint);
    final code = await process.exitCode.timeout(const Duration(seconds: 20));
    expect(code, 130, reason: '$out');
    expect(Directory(p.dirname(passFile)).existsSync(), isFalse, reason: 'the private folder is deleted');
    expect('$out', isNot(contains(_password)));
  });

  test('refuses a downgrade unless --force', () {
    var r = s.frk(['install', 'v1.0.0', 'Pixel 9'], env: {'FAKE_INSTALLED': '9'});
    expect(r.exitCode, 1);
    expect('${r.stderr}', contains('downgrade'));
    expect(s.calls().where((c) => c.startsWith('bundletool')), isEmpty);

    r = s.frk(['install', 'v1.0.0', 'Pixel 9', '--force'], env: {'FAKE_INSTALLED': '9'});
    expect(r.exitCode, 0, reason: output(r));
    expect(s.calls().singleWhere((c) => c.startsWith('bundletool install-apks')), contains('--allow-downgrade'));
  });

  test('--apk installs the release .apk with adb', () {
    final r = s.frk(['install', 'v1.0.0+5', 'emulator-5554', '--apk']);
    expect(r.exitCode, 0, reason: output(r));
    expect(s.calls(), contains('adb -s emulator-5554 install -r ${p.join(s.repo, 'dist/v1.0.0/demo-1.0.0+5.apk')}'));
    expect(s.calls().where((c) => c.startsWith('bundletool')), isEmpty);
  });

  test('explains a missing release, wrong build number or missing bundletool', () {
    var r = s.frk(['install', 'v2.0.0', 'Pixel 9']);
    expect(r.exitCode, 1);
    expect('${r.stderr}', contains('dist/v2.0.0/ does not exist'));

    r = s.frk(['install', 'v1.0.0+4', 'Pixel 9']);
    expect(r.exitCode, 1);
    expect('${r.stderr}', contains('no demo-1.0.0+4'));

    File(p.join(s.bin, 'bundletool')).deleteSync();
    r = s.frk(['install', 'v1.0.0', 'Pixel 9'], env: {'PATH': '${s.bin}:/usr/bin:/bin'});
    expect(r.exitCode, 127, reason: output(r));
    expect('${r.stderr}', contains('BUNDLETOOL_JAR'));
  });

  test('refuses a device that is not Android', () {
    s.fakeFlutter(
        devicesJson: '[{"id":"chrome","name":"Chrome","targetPlatform":"web-javascript","isSupported":true}]');
    final r = s.frk(['install', 'v1.0.0', 'chrome']);
    expect(r.exitCode, 1);
    expect('${r.stderr}', contains('not an Android device'));
  });
}
