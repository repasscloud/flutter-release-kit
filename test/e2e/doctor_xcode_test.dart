// `frk doctor` Xcode and CocoaPods checks, with fake Apple tools on PATH.
@TestOn('mac-os')
library;

import 'dart:convert';

import 'package:test/test.dart';

import '../support/harness.dart';

const _runtimes = '{"runtimes":[{"isAvailable":true,"version":"27.2","platform":"iOS",'
    '"identifier":"com.apple.CoreSimulator.SimRuntime.iOS-27-2"}]}';

void main() {
  late Sandbox s;

  /// Fakes for xcode-select, xcodebuild, xcrun and pod. FAKE_XCODE picks a
  /// failure: clt, licence, first-launch, no-platform or broken-pod.
  setUp(() {
    s = Sandbox()..webApp(releaseYaml: 'app: demo\ntargets: [ios]\n');
    s.fakeTool('xcode-select', '''
[ "\$FAKE_XCODE" = clt ] && { echo /Library/Developer/CommandLineTools; exit 0; }
echo /Applications/Xcode.app/Contents/Developer
''');
    s.fakeTool('xcodebuild', '''
case "\$1" in
  -version)
    [ "\$FAKE_XCODE" = licence ] && { echo "You have not agreed to the Xcode license agreements." >&2; exit 69; }
    printf 'Xcode 27.2\\nBuild version 27B52\\n' ;;
  -checkFirstLaunchStatus) [ "\$FAKE_XCODE" = first-launch ] && exit 1 ;;
esac
exit 0
''');
    s.fakeTool('xcrun', '''
case "\$*" in
  "--sdk iphoneos --show-sdk-version") echo 27.2 ;;
  "simctl list runtimes --json")
    if [ "\$FAKE_XCODE" = no-platform ]; then echo '{"runtimes":[]}'; else echo '$_runtimes'; fi ;;
esac
exit 0
''');
    s.fakeTool('pod', '''
[ "\$FAKE_XCODE" = broken-pod ] && { echo "LoadError: cannot load such file -- ffi" >&2; exit 1; }
echo 1.16.2
''');
  });

  test('a ready Mac passes, and no Podfile means no CocoaPods check', () {
    final r = s.frk(['doctor']);
    final out = '${r.stdout}';
    expect(out, contains('✓ Xcode 27.2 (27B52)'), reason: output(r));
    expect(out, contains('✓ Xcode first launch done'));
    expect(out, contains('✓ iOS 27.2 platform installed'));
    expect(out, isNot(contains('CocoaPods')));
    expect(r.exitCode, 0, reason: output(r));
  });

  test('a Podfile adds the CocoaPods check', () {
    s.write('ios/Podfile', "platform :ios, '13.0'\n");
    var r = s.frk(['doctor']);
    expect('${r.stdout}', contains('✓ CocoaPods 1.16.2 (for ios/Podfile)'), reason: output(r));
    r = s.frk(['doctor'], env: {'FAKE_XCODE': 'broken-pod'});
    expect(r.exitCode, 1);
    expect('${r.stdout}', contains('brew reinstall cocoapods'));
  });

  for (final (failure, fix) in [
    ('clt', 'sudo xcode-select --switch /Applications/Xcode.app/Contents/Developer'),
    ('licence', 'sudo xcodebuild -license'),
    ('first-launch', 'sudo xcodebuild -runFirstLaunch'),
    ('no-platform', 'xcodebuild -downloadPlatform iOS'),
  ]) {
    test('$failure is a problem with its fix', () {
      final r = s.frk(['doctor'], env: {'FAKE_XCODE': failure});
      expect(r.exitCode, 1, reason: output(r));
      expect('${r.stdout}', contains(fix));
    });
  }

  test('--json includes the Xcode section', () {
    final r = s.frk(['doctor', '--json'], env: {'FAKE_XCODE': 'licence'});
    final checks = (jsonDecode('${r.stdout}') as Map<String, dynamic>)['checks'] as List;
    final xcode = checks.cast<Map<String, dynamic>>().where((c) => c['section'] == 'Xcode').toList();
    expect(xcode.map((c) => c['message']).join('\n'), contains('sudo xcodebuild -license'), reason: output(r));
    expect(xcode.last['status'], 'problem');
  });
}
