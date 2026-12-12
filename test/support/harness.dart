// Shared helpers for tests that run the real frk executable against throwaway
// git repositories, with fake `flutter`, `adb` and `bundletool` scripts on PATH.
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// frk compiled to a native executable once per test run (so signals reach
/// frk itself, and runs are fast). Rebuilt when any source file is newer.
String frkExecutable() {
  final out = p.absolute('.dart_tool', 'frk-test', Platform.isWindows ? 'frk.exe' : 'frk');
  final exe = File(out);
  final newest = [
    ...Directory('lib').listSync(recursive: true),
    ...Directory('bin').listSync(recursive: true),
  ].whereType<File>().map((f) => f.lastModifiedSync()).reduce((a, b) => a.isAfter(b) ? a : b);
  if (exe.existsSync() && exe.lastModifiedSync().isAfter(newest)) return out;
  exe.parent.createSync(recursive: true);
  // Compile to a private name, then rename: test files run in parallel, as
  // isolates of one process, so the name must be unique within the process.
  final tmp = '$out.$pid.${DateTime.now().microsecondsSinceEpoch}.${Random().nextInt(1 << 30)}';
  final r = Process.runSync(Platform.resolvedExecutable, ['compile', 'exe', 'bin/frk.dart', '-o', tmp]);
  if (r.exitCode != 0) throw StateError('could not compile frk:\n${r.stdout}\n${r.stderr}');
  File(tmp).renameSync(out);
  return out;
}

/// A temporary folder with an app repository, a fake-tools folder and a
/// private config home. Deleted after the test.
class Sandbox {
  Sandbox() : root = Directory.systemTemp.createTempSync('frk-test').resolveSymbolicLinksSync() {
    Directory(repo).createSync();
    Directory(bin).createSync();
    addTearDown(() => Directory(root).deleteSync(recursive: true));
  }

  final String root;
  String get repo => p.join(root, 'app');
  String get bin => p.join(root, 'bin');
  String get configHome => p.join(root, 'config');

  /// A log of every fake tool invocation, one line per call.
  String get callLog => p.join(root, 'calls.log');
  List<String> calls() => File(callLog).existsSync() ? File(callLog).readAsLinesSync() : const [];

  /// Writes an executable shell script called [name] into [bin].
  void fakeTool(String name, String script) {
    final f = File(p.join(bin, name))..writeAsStringSync('#!/bin/sh\n$script');
    Process.runSync('chmod', ['+x', f.path]);
  }

  /// A fake `flutter`: logs its arguments; `build web` writes build/web unless
  /// FAKE_FLUTTER=fail-build; FAKE_FLUTTER=slow makes builds wait 30 s.
  void fakeFlutter({String devicesJson = '[]'}) => fakeTool('flutter', '''
echo "flutter \$*" >> "$callLog"
case "\$1 \$2" in
  "build web")
    [ "\$FAKE_FLUTTER" = slow ] && sleep 30
    [ "\$FAKE_FLUTTER" = fail-build ] && { echo "build failed" >&2; exit 1; }
    mkdir -p build/web && echo hi > build/web/index.html ;;
  "devices --machine") echo '$devicesJson' ;;
  "--version"*) echo "Flutter 0.0.0-fake" ;;
esac
exit 0
''');

  void write(String relative, String content) {
    final f = File(p.join(repo, relative));
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(content);
  }

  String read(String relative) => File(p.join(repo, relative)).readAsStringSync();
  bool exists(String relative) => FileSystemEntity.typeSync(p.join(repo, relative)) != FileSystemEntityType.notFound;

  ProcessResult git(List<String> args) {
    final r = Process.runSync('git', args, workingDirectory: repo);
    if (r.exitCode != 0) fail('git ${args.join(' ')}: ${r.stderr}');
    return r;
  }

  String gitOut(List<String> args) => '${git(args).stdout}'.trim();

  /// A committed web app at version 1.0.0+5, tagged v1.0.0.
  void webApp({String releaseYaml = 'app: demo\nchangelog: required\ntargets: [web]\n'}) {
    fakeFlutter();
    write('pubspec.yaml', 'name: demo\nversion: 1.0.0+5\n');
    write('release.yaml', releaseYaml);
    write('CHANGELOG.md', '# Changelog\n\n## [1.1.0] - 2026-12-01\n- x\n\n## [1.0.1] - 2026-11-01\n- y\n');
    write('.gitignore', '/dist/\n/build/\n/.dart_tool/\n');
    git(['init', '-q', '-b', 'main']);
    git(['config', 'user.email', 't@example.invalid']);
    git(['config', 'user.name', 'Test']);
    git(['config', 'commit.gpgsign', 'false']);
    git(['config', 'tag.gpgsign', 'false']);
    git(['add', '.']);
    git(['commit', '-q', '-m', 'init']);
    git(['tag', 'v1.0.0']);
  }

  Map<String, String> env([Map<String, String> extra = const {}]) => {
        'PATH': '$bin${Platform.isWindows ? ';' : ':'}${Platform.environment['PATH']}',
        'FRK_CONFIG_HOME': configHome,
        'NO_COLOR': '1',
        ...extra,
      };

  ProcessResult frk(List<String> args, {Map<String, String> env = const {}, String? workingDirectory}) =>
      Process.runSync(frkExecutable(), args,
          workingDirectory: workingDirectory ?? repo,
          environment: this.env(env),
          stdoutEncoding: utf8,
          stderrEncoding: utf8);

  Future<Process> startFrk(List<String> args, {Map<String, String> env = const {}}) =>
      Process.start(frkExecutable(), args, workingDirectory: repo, environment: this.env(env));

  String pubspecVersion() => RegExp(r'^version: (.+)$', multiLine: true).firstMatch(read('pubspec.yaml'))![1]!;
}

/// stdout and stderr together, for failure messages.
String output(ProcessResult r) => 'exit ${r.exitCode}\n--- stdout\n${r.stdout}\n--- stderr\n${r.stderr}';
