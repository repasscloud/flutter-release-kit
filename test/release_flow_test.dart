// End-to-end `frk release` / `frk build` runs in a throwaway git repository,
// with a fake `flutter` on PATH so no real Flutter build is needed.
@TestOn('mac-os || linux')
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

final _frk = p.absolute('bin/frk.dart');

late Directory sandbox;
late String repo;
late String fakeBin;

ProcessResult git(List<String> args) {
  final r = Process.runSync('git', args, workingDirectory: repo);
  if (r.exitCode != 0) fail('git ${args.join(' ')}: ${r.stderr}');
  return r;
}

ProcessResult frk(List<String> args, {String flutterBehaviour = 'ok'}) => Process.runSync(
      Platform.resolvedExecutable,
      ['run', _frk, ...args],
      workingDirectory: repo,
      environment: {
        'PATH': '$fakeBin:${Platform.environment['PATH']}',
        'FAKE_FLUTTER': flutterBehaviour,
        'FRK_CONFIG_HOME': p.join(sandbox.path, 'config'),
      },
    );

String pubspecVersion() =>
    RegExp(r'^version: (.+)$', multiLine: true).firstMatch(File(p.join(repo, 'pubspec.yaml')).readAsStringSync())![1]!;

void main() {
  setUp(() {
    sandbox = Directory.systemTemp.createTempSync('frk-flow');
    repo = p.join(sandbox.path, 'app');
    fakeBin = p.join(sandbox.path, 'bin');
    Directory(repo).createSync();
    Directory(fakeBin).createSync();
    // Fake flutter: `build web` writes build/web unless FAKE_FLUTTER=fail-build.
    File(p.join(fakeBin, 'flutter')).writeAsStringSync(r'''#!/bin/sh
echo "fake flutter $*" >> "$PWD/.flutter-calls"
case "$1 $2" in
  "build web")
    [ "$FAKE_FLUTTER" = fail-build ] && { echo "build failed" >&2; exit 1; }
    mkdir -p build/web && echo hi > build/web/index.html ;;
  "--version"*) echo "Flutter 0.0.0-fake" ;;
esac
exit 0
''');
    Process.runSync('chmod', ['+x', p.join(fakeBin, 'flutter')]);
    File(p.join(repo, 'pubspec.yaml')).writeAsStringSync('name: demo\nversion: 1.0.0+5\n');
    File(p.join(repo, 'release.yaml'))
        .writeAsStringSync('app: demo\nchangelog: required\ntargets: [web]\n');
    File(p.join(repo, 'CHANGELOG.md')).writeAsStringSync('# Changelog\n\n## [1.1.0] - 2026-12-01\n- x\n');
    File(p.join(repo, '.gitignore')).writeAsStringSync('/dist/\n/build/\n.flutter-calls\n');
    git(['init', '-q', '-b', 'main']);
    git(['config', 'user.email', 't@example.invalid']);
    git(['config', 'user.name', 'Test']);
    git(['add', '.']);
    git(['commit', '-q', '-m', 'init']);
    git(['tag', 'v1.0.0']);
  });

  tearDown(() => sandbox.deleteSync(recursive: true));

  test('a successful release commits, builds, writes dist and tags', () {
    final r = frk(['release', 'v1.1.0', 'web']);
    expect(r.exitCode, 0, reason: '${r.stdout}\n${r.stderr}');
    expect(pubspecVersion(), '1.1.0+6');
    expect(git(['log', '-1', '--format=%s']).stdout.toString().trim(), 'release v1.1.0');
    expect(git(['tag', '--list', 'v1.1.0']).stdout.toString().trim(), 'v1.1.0');
    final dist = p.join(repo, 'dist', 'v1.1.0');
    expect(File(p.join(dist, 'demo-1.1.0+6-web.zip')).existsSync(), isTrue);
    expect(File(p.join(dist, 'SHA256SUMS')).readAsStringSync(), contains('demo-1.1.0+6-web.zip'));
    expect(File(p.join(dist, 'release-record.txt')).readAsStringSync(), contains('version:        1.1.0+6'));
    expect('${r.stdout}', contains('git push origin main v1.1.0'));
  });

  test('a failed build leaves no commit, no tag and the old version', () {
    final head = git(['rev-parse', 'HEAD']).stdout.toString().trim();
    final r = frk(['release', 'v1.1.0', 'web'], flutterBehaviour: 'fail-build');
    expect(r.exitCode, isNot(0));
    expect(git(['rev-parse', 'HEAD']).stdout.toString().trim(), head);
    expect(git(['tag', '--list', 'v1.1.0']).stdout.toString().trim(), isEmpty);
    expect(pubspecVersion(), '1.0.0+5');
    expect(git(['status', '--porcelain', '--untracked-files=no']).stdout.toString().trim(), isEmpty);
    expect(Directory(p.join(repo, 'dist', 'v1.1.0')).existsSync(), isFalse);
  });

  test('rejects a version that is not higher than the last tag', () {
    for (final v in ['v1.0.0', 'v0.9.9']) {
      final r = frk(['release', v, 'web']);
      expect(r.exitCode, isNot(0), reason: v);
      expect('${r.stderr}', anyOf(contains('not higher'), contains('already exists')));
    }
  });

  test('requires a changelog section when configured', () {
    final r = frk(['release', 'v1.2.0', 'web']);
    expect(r.exitCode, isNot(0));
    expect('${r.stderr}', contains('CHANGELOG.md has no'));
  });

  test('refuses uncommitted changes but accepts a frk build bump', () {
    File(p.join(repo, 'release.yaml')).writeAsStringSync('app: demo\nchangelog: required\ntargets: [web]\n# x\n');
    var r = frk(['release', 'v1.1.0', 'web', '--dry-run']);
    expect(r.exitCode, isNot(0));
    expect('${r.stderr}', contains('commit or stash'));
    git(['checkout', '--', 'release.yaml']);

    r = frk(['build', 'web']);
    expect(r.exitCode, 0, reason: '${r.stdout}\n${r.stderr}');
    expect(pubspecVersion(), '1.0.0+6');
    r = frk(['release', 'v1.1.0', 'web']);
    expect(r.exitCode, 0, reason: '${r.stdout}\n${r.stderr}');
    expect(pubspecVersion(), '1.1.0+7');
  });

  test('dry run changes nothing', () {
    final r = frk(['release', 'v1.1.0', 'web', '--dry-run']);
    expect(r.exitCode, 0, reason: '${r.stdout}\n${r.stderr}');
    expect('${r.stdout}', contains('Dry run'));
    expect(pubspecVersion(), '1.0.0+5');
    expect(git(['tag', '--list', 'v1.1.0']).stdout.toString().trim(), isEmpty);
  });

  test('targets that this OS cannot build are refused, not silently skipped', () {
    File(p.join(repo, 'release.yaml')).writeAsStringSync('app: demo\nchangelog: required\ntargets: [web, windows]\n');
    git(['commit', '-qam', 'windows']);
    var r = frk(['release', 'v1.1.0', '--all', '--dry-run']);
    expect(r.exitCode, isNot(0));
    expect('${r.stderr}', contains('windows'));
    r = frk(['release', 'v1.1.0', '--all', '--skip-unavailable', '--dry-run']);
    expect(r.exitCode, 0, reason: '${r.stdout}\n${r.stderr}');
  });

  test('releases only from the configured branch', () {
    git(['checkout', '-q', '-b', 'feature']);
    final r = frk(['release', 'v1.1.0', 'web', '--dry-run']);
    expect(r.exitCode, isNot(0));
    expect('${r.stderr}', contains("releases are made from 'main'"));
  });
}
