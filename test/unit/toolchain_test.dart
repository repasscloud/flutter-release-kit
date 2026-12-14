import 'dart:convert';
import 'dart:io';

import 'package:flutter_release_kit/src/android_tools.dart';
import 'package:flutter_release_kit/src/apple_tools.dart';
import 'package:flutter_release_kit/src/config.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

Directory tempDir() {
  final d = Directory.systemTemp.createTempSync('frk-unit');
  addTearDown(() => d.deleteSync(recursive: true));
  return d;
}

ProcessResult ok(String stdout) => ProcessResult(0, 0, stdout, '');
ProcessResult failed(String stderr, {int code = 1}) => ProcessResult(0, code, '', stderr);

String runtimesJson(List<Map<String, Object?>> runtimes) => jsonEncode({'runtimes': runtimes});
Map<String, Object?> iosRuntime(String version, {bool available = true}) => {
      'isAvailable': available,
      'version': version,
      'platform': 'iOS',
      'identifier': 'com.apple.CoreSimulator.SimRuntime.iOS-${version.replaceAll('.', '-')}',
    };

XcodeProbe probe({
  ProcessResult? dir,
  ProcessResult? version,
  ProcessResult? firstLaunch,
  ProcessResult? sdk,
  ProcessResult? runtimes,
}) =>
    XcodeProbe(
      developerDir: dir ?? ok('/Applications/Xcode.app/Contents/Developer\n'),
      version: version ?? ok('Xcode 27.2\nBuild version 27B52\n'),
      firstLaunch: firstLaunch ?? ok(''),
      iosSdkVersion: sdk ?? ok('27.2\n'),
      iosRuntimes: runtimes ?? ok(runtimesJson([iosRuntime('27.0'), iosRuntime('27.2')])),
    );

List<String> problems(List<Check> checks) => [
      for (final c in checks)
        if (!c.ok) c.message
    ];

void main() {
  group('developer directory', () {
    test('Xcode is fine', () {
      expect(developerDirProblem('/Applications/Xcode.app/Contents/Developer\n'), isNull);
      expect(developerDirProblem('/Applications/Xcode-beta.app/Contents/Developer'), isNull);
    });

    test('the Command Line Tools alone are not enough', () {
      expect(developerDirProblem('/Library/Developer/CommandLineTools\n'),
          allOf(contains('Command Line Tools'), contains(xcodeSelectFix)));
    });

    test('an empty path is a problem', () {
      expect(developerDirProblem('  '), contains(xcodeSelectFix));
    });
  });

  test('parses xcodebuild -version', () {
    expect(parseXcodeVersion('Xcode 27.2\nBuild version 27B52\n'), 'Xcode 27.2 (27B52)');
    expect(parseXcodeVersion('Xcode 16.0\n'), 'Xcode 16.0');
    expect(parseXcodeVersion('nonsense'), isNull);
  });

  group('iOS platform', () {
    test('parses only available iOS runtimes', () {
      final json = runtimesJson([
        iosRuntime('27.0'),
        iosRuntime('26.4', available: false),
        {'isAvailable': true, 'version': '27.2', 'platform': 'tvOS', 'identifier': 'x.tvOS-27-2'},
      ]);
      expect(parseIosRuntimes(json), ['27.0']);
      expect(parseIosRuntimes('not json'), isNull);
    });

    test('needs a runtime that matches the SDK', () {
      expect(iosPlatformProblem('27.2', ['27.0', '27.2']), isNull);
      expect(iosPlatformProblem('27.2', ['27.2.1']), isNull);
      expect(
          iosPlatformProblem('27.2', ['27.0']),
          allOf(contains('iOS 27.2 platform is not installed'), contains('installed: 27.0'),
              contains('xcodebuild -downloadPlatform iOS')));
      expect(iosPlatformProblem('27.2', []), contains('xcodebuild -downloadPlatform iOS'));
    });

    test('with an unknown SDK version, any runtime will do', () {
      expect(iosPlatformProblem(null, ['26.0']), isNull);
      expect(iosPlatformProblem(null, []), contains('no iOS platform'));
    });
  });

  group('xcodeChecks', () {
    test('everything in place', () {
      final checks = xcodeChecks(probe(), ios: true);
      expect(problems(checks), isEmpty);
      expect(checks.map((c) => c.message),
          containsAll(['Xcode 27.2 (27B52)', 'Xcode first launch done', 'iOS 27.2 platform installed']));
    });

    test('Command Line Tools selected stops early', () {
      final checks = xcodeChecks(probe(dir: ok('/Library/Developer/CommandLineTools\n')), ios: true);
      expect(checks, hasLength(1));
      expect(problems(checks).single, contains(xcodeSelectFix));
    });

    test('licence not accepted', () {
      final checks = xcodeChecks(
          probe(version: failed('You have not agreed to the Xcode license agreements.', code: 69)),
          ios: true);
      expect(problems(checks).single, contains('sudo xcodebuild -license'));
    });

    test('first launch not done', () {
      final checks = xcodeChecks(probe(firstLaunch: failed('')), ios: true);
      expect(problems(checks).single, contains('sudo xcodebuild -runFirstLaunch'));
    });

    test('iOS platform missing', () {
      final checks = xcodeChecks(probe(runtimes: ok(runtimesJson([]))), ios: true);
      expect(problems(checks).single, contains('xcodebuild -downloadPlatform iOS'));
    });

    test('macOS-only apps skip the iOS platform', () {
      final checks = xcodeChecks(probe(runtimes: ok(runtimesJson([]))), ios: false);
      expect(problems(checks), isEmpty);
      expect(checks.map((c) => c.message).join('\n'), isNot(contains('iOS')));
    });
  });

  group('CocoaPods', () {
    test('only needed when a Podfile exists', () {
      final root = tempDir().path;
      expect(podfiles(root, [Target.ios, Target.macos]), isEmpty);
      File(p.join(root, 'ios', 'Podfile')).createSync(recursive: true);
      File(p.join(root, 'macos', 'Podfile')).createSync(recursive: true);
      expect(podfiles(root, [Target.ios, Target.macos]), ['ios/Podfile', 'macos/Podfile']);
      expect(podfiles(root, [Target.macos]), ['macos/Podfile']);
      expect(cocoapodsChecks(const [], null), isEmpty);
    });

    test('missing, broken and working', () {
      expect(problems(cocoapodsChecks(['ios/Podfile'], null)).single,
          allOf(contains('ios/Podfile'), contains('brew install cocoapods')));
      expect(problems(cocoapodsChecks(['ios/Podfile'], failed('LoadError: cannot load such file'))).single,
          allOf(contains('LoadError'), contains('brew reinstall cocoapods')));
      final good = cocoapodsChecks(['ios/Podfile'], ok('1.16.2\n'));
      expect(good.single.ok, isTrue);
      expect(good.single.message, 'CocoaPods 1.16.2 (for ios/Podfile)');
    });
  });

  test('Android SDK licence', () {
    final sdk = tempDir().path;
    expect(androidSdkLicenceAccepted(sdk), isFalse);
    File(p.join(sdk, 'licenses', 'android-sdk-license')).createSync(recursive: true);
    expect(androidSdkLicenceAccepted(sdk), isTrue);
  });
}
