import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'config.dart';
import 'shell.dart';

/// Where the Xcode command line tools live when installed without Xcode.
const commandLineToolsDir = '/Library/Developer/CommandLineTools';

/// The fix for a developer directory that is not Xcode's.
const xcodeSelectFix = 'sudo xcode-select --switch /Applications/Xcode.app/Contents/Developer';

/// A problem with the developer directory `xcode-select -p` prints, or null.
String? developerDirProblem(String path) {
  final dir = path.trim();
  if (dir.isEmpty) return 'no developer directory is selected. Run: $xcodeSelectFix';
  if (p.equals(dir, commandLineToolsDir) || p.isWithin(commandLineToolsDir, dir)) {
    return 'the developer directory is the Command Line Tools ($dir), not Xcode. Run: $xcodeSelectFix';
  }
  return null;
}

/// `Xcode 27.2 (27B52)` from `xcodebuild -version` output, or null.
String? parseXcodeVersion(String output) {
  final version = RegExp(r'^Xcode\s+(\S+)', multiLine: true).firstMatch(output)?.group(1);
  if (version == null) return null;
  final build = RegExp(r'^Build version\s+(\S+)', multiLine: true).firstMatch(output)?.group(1);
  return build == null ? 'Xcode $version' : 'Xcode $version ($build)';
}

/// Whether `xcodebuild` output says the Xcode licence has not been accepted.
bool mentionsLicence(String output) => RegExp(r'licen[cs]e', caseSensitive: false).hasMatch(output);

/// Major and minor of a dotted version (`27.2.1` gives `27.2`).
String majorMinor(String version) => version.trim().split('.').take(2).join('.');

/// Versions of the available iOS simulator runtimes in
/// `xcrun simctl list runtimes --json` output; null if it cannot be read.
List<String>? parseIosRuntimes(String json) {
  try {
    final runtimes = (jsonDecode(json) as Map<String, Object?>)['runtimes'] as List<Object?>;
    return [
      for (final r in runtimes.whereType<Map<String, Object?>>())
        if (r['isAvailable'] == true && _isIos(r) && r['version'] is String) r['version'] as String,
    ];
  } on Object {
    return null;
  }
}

bool _isIos(Map<String, Object?> runtime) =>
    runtime['platform'] == 'iOS' || '${runtime['identifier']}'.startsWith('com.apple.CoreSimulator.SimRuntime.iOS-');

/// A problem when no available iOS runtime matches the iOS SDK [sdkVersion];
/// null otherwise.
String? iosPlatformProblem(String sdkVersion, List<String> runtimes) {
  const fix = 'Run: xcodebuild -downloadPlatform iOS';
  final want = majorMinor(sdkVersion);
  if (runtimes.any((v) => majorMinor(v) == want)) return null;
  return 'the iOS $want platform is not installed'
      '${runtimes.isEmpty ? '' : ' (installed: ${runtimes.map(majorMinor).toSet().join(', ')})'}. $fix';
}

/// The Podfiles of the Apple targets in [targets] that exist under [root],
/// relative to it. An app that uses only Swift Package Manager has none.
List<String> podfiles(String root, Iterable<Target> targets) => [
      for (final t in [Target.ios, Target.macos])
        if (targets.contains(t) && File(p.join(root, t.name, 'Podfile')).existsSync()) '${t.name}/Podfile',
    ];

/// Runs a command and returns its result; [capture] in real use, a fake in tests.
typedef Runner = ProcessResult Function(String executable, List<String> args);

/// One check result: [ok] false is a problem.
typedef Check = ({bool ok, String message});

/// Checks that Xcode is selected, licensed, launched once and (for [ios]) has
/// the iOS platform. Each command runs only after the checks before it pass:
/// on a Mac without developer tools, `/usr/bin/xcodebuild` and `xcrun` would
/// otherwise open the "install the command line developer tools" dialog.
List<Check> xcodeChecks({required bool ios, Runner run = capture}) {
  final out = <Check>[];
  final dir = run('xcode-select', ['-p']);
  if (dir.exitCode != 0) {
    return [(ok: false, message: 'xcode-select failed. Install Xcode, then run: $xcodeSelectFix')];
  }
  final dirProblem = developerDirProblem('${dir.stdout}');
  if (dirProblem != null) return [(ok: false, message: dirProblem)];
  out.add((ok: true, message: 'developer directory: ${'${dir.stdout}'.trim()}'));

  final v = run('xcodebuild', ['-version']);
  final vText = '${v.stdout}\n${v.stderr}';
  if (v.exitCode != 0) {
    out.add(mentionsLicence(vText)
        ? (ok: false, message: 'the Xcode licence has not been accepted. Run: sudo xcodebuild -license')
        : (ok: false, message: 'xcodebuild -version failed: ${_firstLine(vText)}'));
    return out;
  }
  out.add((ok: true, message: parseXcodeVersion(vText) ?? 'xcodebuild'));

  if (run('xcodebuild', ['-checkFirstLaunchStatus']).exitCode != 0) {
    out.add((ok: false, message: 'Xcode has not finished its first launch. Run: sudo xcodebuild -runFirstLaunch'));
    return out;
  }
  out.add((ok: true, message: 'Xcode first launch done'));

  if (ios) {
    final sdk = run('xcrun', ['--sdk', 'iphoneos', '--show-sdk-version']);
    final sdkVersion = '${sdk.stdout}'.trim();
    if (sdk.exitCode != 0 || sdkVersion.isEmpty) {
      // Simulator runtimes don't make up for a device SDK that can't be found.
      out.add((
        ok: false,
        message: 'could not find the iOS SDK (xcrun --sdk iphoneos --show-sdk-version: '
            '${_firstLine('${sdk.stderr}\n${sdk.stdout}')}). Reinstall Xcode, or check DEVELOPER_DIR',
      ));
      return out;
    }
    final runtimes = run('xcrun', ['simctl', 'list', 'runtimes', '--json']);
    final versions = runtimes.exitCode == 0 ? parseIosRuntimes('${runtimes.stdout}') : null;
    if (versions == null) {
      out.add((ok: false, message: 'could not list the iOS platforms (xcrun simctl failed)'));
    } else {
      final problem = iosPlatformProblem(sdkVersion, versions);
      out.add(problem == null
          ? (ok: true, message: 'iOS ${majorMinor(sdkVersion)} platform installed')
          : (ok: false, message: problem));
    }
  }
  return out;
}

/// Checks CocoaPods when [podfiles] is not empty: `pod` must be installed and
/// run. [version] is the result of `pod --version`, or null if not on PATH.
List<Check> cocoapodsChecks(List<String> podfiles, ProcessResult? version) {
  if (podfiles.isEmpty) return const [];
  final needed = podfiles.join(' and ');
  if (version == null) {
    return [(ok: false, message: 'CocoaPods is not installed ($needed needs it). Run: brew install cocoapods')];
  }
  if (version.exitCode != 0) {
    return [
      (
        ok: false,
        message: 'CocoaPods is installed but `pod --version` failed: '
            '${_firstLine('${version.stderr}\n${version.stdout}')}. Reinstall it: brew reinstall cocoapods'
      ),
    ];
  }
  return [(ok: true, message: 'CocoaPods ${'${version.stdout}'.trim()} (for $needed)')];
}

String _firstLine(String text) {
  final line = text.split('\n').map((l) => l.trim()).firstWhere((l) => l.isNotEmpty, orElse: () => '');
  return line.isEmpty ? 'no output' : line;
}
