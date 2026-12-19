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

/// A fake [Runner] that answers like a ready Mac unless told otherwise, and
/// records each command it is asked to run in [calls].
Runner fakeXcode(
  List<String> calls, {
  ProcessResult? dir,
  ProcessResult? version,
  ProcessResult? firstLaunch,
  ProcessResult? sdk,
  ProcessResult? runtimes,
}) =>
    (executable, args) {
      final command = [executable, ...args].join(' ');
      calls.add(command);
      return switch (command) {
        'xcode-select -p' => dir ?? ok('/Applications/Xcode.app/Contents/Developer\n'),
        'xcodebuild -version' => version ?? ok('Xcode 27.2\nBuild version 27B52\n'),
        'xcodebuild -checkFirstLaunchStatus' => firstLaunch ?? ok(''),
        'xcrun --sdk iphoneos --show-sdk-version' => sdk ?? ok('27.2\n'),
        'xcrun simctl list runtimes --json' => runtimes ?? ok(runtimesJson([iosRuntime('27.0'), iosRuntime('27.2')])),
        _ => throw StateError('unexpected command: $command'),
      };
    };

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
  });

  group('xcodeChecks', () {
    // Regression: on a Mac without developer tools, the /usr/bin/xcodebuild and
    // xcrun stubs open the install dialog, so nothing may run after a failure.
    test('runs no later command after an early failure', () {
      for (final dir in [failed('no developer tools', code: 2), ok('/Library/Developer/CommandLineTools\n')]) {
        final calls = <String>[];
        xcodeChecks(run: fakeXcode(calls, dir: dir), ios: true);
        expect(calls, ['xcode-select -p']);
      }
      final calls = <String>[];
      xcodeChecks(run: fakeXcode(calls, version: failed('agree to the license', code: 69)), ios: true);
      expect(calls, ['xcode-select -p', 'xcodebuild -version']);
      calls.clear();
      xcodeChecks(run: fakeXcode(calls, firstLaunch: failed('')), ios: true);
      expect(calls, isNot(contains(startsWith('xcrun'))));
    });

    test('macOS-only apps run no iOS command', () {
      final calls = <String>[];
      xcodeChecks(run: fakeXcode(calls), ios: false);
      expect(calls, isNot(contains(startsWith('xcrun'))));
    });

    test('everything in place', () {
      final checks = xcodeChecks(run: fakeXcode([]), ios: true);
      expect(problems(checks), isEmpty);
      expect(checks.map((c) => c.message),
          containsAll(['Xcode 27.2 (27B52)', 'Xcode first launch done', 'iOS 27.2 platform installed']));
    });

    test('Command Line Tools selected stops early', () {
      final checks = xcodeChecks(run: fakeXcode([], dir: ok('/Library/Developer/CommandLineTools\n')), ios: true);
      expect(checks, hasLength(1));
      expect(problems(checks).single, contains(xcodeSelectFix));
    });

    test('licence not accepted', () {
      final checks = xcodeChecks(
          run: fakeXcode([], version: failed('You have not agreed to the Xcode license agreements.', code: 69)),
          ios: true);
      expect(problems(checks).single, contains('sudo xcodebuild -license'));
    });

    test('first launch not done', () {
      final checks = xcodeChecks(run: fakeXcode([], firstLaunch: failed('')), ios: true);
      expect(problems(checks).single, contains('sudo xcodebuild -runFirstLaunch'));
    });

    test('iOS platform missing', () {
      final checks = xcodeChecks(run: fakeXcode([], runtimes: ok(runtimesJson([]))), ios: true);
      expect(problems(checks).single, contains('xcodebuild -downloadPlatform iOS'));
    });

    // Regression (Codex review on #61): a failed iOS SDK probe was treated as an
    // unknown version, so any simulator runtime passed the check.
    test('a failed iOS SDK probe is a problem, even with runtimes installed', () {
      final calls = <String>[];
      final checks = xcodeChecks(
          run: fakeXcode(calls, sdk: failed('xcrun: error: SDK "iphoneos" cannot be located', code: 64)), ios: true);
      expect(problems(checks).single,
          allOf(contains('could not find the iOS SDK'), contains('SDK "iphoneos" cannot be located')));
      expect(checks.map((c) => c.message).join('\n'), isNot(contains('platform installed')));
      expect(calls, isNot(contains('xcrun simctl list runtimes --json')));
    });

    test('an empty iOS SDK version is a problem', () {
      final checks = xcodeChecks(run: fakeXcode([], sdk: ok('\n')), ios: true);
      expect(problems(checks).single, allOf(contains('could not find the iOS SDK'), contains('no output')));
    });

    test('macOS-only apps skip the iOS platform', () {
      final checks = xcodeChecks(run: fakeXcode([], runtimes: ok(runtimesJson([]))), ios: false);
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
