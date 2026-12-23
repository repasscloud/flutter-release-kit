// End-to-end `frk release`, `build`, `verify` and recovery runs in throwaway
// git repositories, with a fake `flutter` on PATH so no real build is needed.
@TestOn('mac-os || linux')
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../support/harness.dart';

void main() {
  late Sandbox s;
  setUp(() {
    s = Sandbox()..webApp();
  });

  test('a successful release commits, builds, writes dist and tags', () {
    final r = s.frk(['release', 'v1.1.0', 'web']);
    expect(r.exitCode, 0, reason: output(r));
    expect(s.pubspecVersion(), '1.1.0+6');
    expect(s.gitOut(['log', '-1', '--format=%s']), 'release v1.1.0');
    expect(s.gitOut(['tag', '--list', 'v1.1.0']), 'v1.1.0');
    const dist = 'dist/v1.1.0';
    expect(s.exists('$dist/demo-1.1.0+6-web.zip'), isTrue);
    expect(s.read('$dist/SHA256SUMS'), contains('demo-1.1.0+6-web.zip'));
    expect(s.read('$dist/release-record.txt'), contains('version:        1.1.0+6'));
    expect('${r.stdout}', contains('git push origin main v1.1.0'));
    expect(s.releaseLockReleased(), isTrue, reason: 'the lock is released');
  });

  group('--no-bump', () {
    test('tags the current commit when it already has the version', () {
      s.write('pubspec.yaml', 'name: demo\nversion: 1.1.0+5\n');
      s.git(['commit', '-qam', 'prepare 1.1.0']);
      final head = s.gitOut(['rev-parse', 'HEAD']);
      final dry = s.frk(['release', 'v1.1.0', 'web', '--no-bump', '--dry-run']);
      expect(dry.exitCode, 0, reason: output(dry));
      expect('${dry.stdout}', contains('Would make no commit'));
      final r = s.frk(['release', 'v1.1.0', 'web', '--no-bump']);
      expect(r.exitCode, 0, reason: output(r));
      expect(s.pubspecVersion(), '1.1.0+5');
      expect(s.gitOut(['rev-parse', 'HEAD']), head);
      expect(s.gitOut(['rev-parse', 'v1.1.0^{commit}']), head);
      expect(s.exists('dist/v1.1.0/demo-1.1.0+5-web.zip'), isTrue);
    });

    test('a failed build never undoes a commit frk did not make', () {
      s.write('pubspec.yaml', 'name: demo\nversion: 1.1.0+5\n');
      s.git(['commit', '-qam', 'prepare 1.1.0']);
      final head = s.gitOut(['rev-parse', 'HEAD']);
      final r = s.frk(['release', 'v1.1.0', 'web', '--no-bump'], env: {'FAKE_FLUTTER': 'fail-build'});
      expect(r.exitCode, 1, reason: output(r));
      expect(s.gitOut(['rev-parse', 'HEAD']), head);
      expect(s.pubspecVersion(), '1.1.0+5');
      expect(s.gitOut(['tag', '--list', 'v1.1.0']), isEmpty);
      expect(s.exists('dist/v1.1.0'), isFalse);
    });

    test('commits a new version name with the same build number', () {
      final r = s.frk(['release', 'v1.1.0', 'web', '--no-bump']);
      expect(r.exitCode, 0, reason: output(r));
      expect(s.pubspecVersion(), '1.1.0+5');
      expect(s.gitOut(['log', '-1', '--format=%s']), 'release v1.1.0');
    });

    test('needs a build number to keep', () {
      s.write('pubspec.yaml', 'name: demo\nversion: 1.1.0\n');
      s.git(['commit', '-qam', 'no build number']);
      final r = s.frk(['release', 'v1.1.0', 'web', '--no-bump']);
      expect(r.exitCode, 1);
      expect('${r.stderr}', contains('--no-bump needs a build number'));
    });
  });

  test('the release manifest describes the artefacts without host details', () {
    expect(s.frk(['release', 'v1.1.0', 'web']).exitCode, 0);
    final m = jsonDecode(s.read('dist/v1.1.0/release-manifest.json')) as Map<String, dynamic>;
    expect(m['schemaVersion'], 1);
    expect(m['app'], 'demo');
    expect(m['version'], '1.1.0');
    expect(m['build'], 6);
    expect(m['tag'], 'v1.1.0');
    expect(m['commit'], s.gitOut(['rev-parse', 'HEAD']));
    expect(m['flutter'], 'Flutter 0.0.0-fake');
    expect(m['targets'], ['web']);
    final a = (m['artifacts'] as List).single as Map<String, dynamic>;
    expect(a['file'], 'demo-1.1.0+6-web.zip');
    expect(a['size'], File(p.join(s.repo, 'dist/v1.1.0', a['file'] as String)).lengthSync());
    expect(s.read('dist/v1.1.0/SHA256SUMS'), startsWith('${a['sha256']}  '));
    final text = s.read('dist/v1.1.0/release-manifest.json');
    expect(text, isNot(contains(Platform.localHostname)));
    expect(text, isNot(contains(s.root)));
  });

  test('a failed build leaves no commit, no tag and the old version', () {
    final head = s.gitOut(['rev-parse', 'HEAD']);
    final r = s.frk(['release', 'v1.1.0', 'web'], env: {'FAKE_FLUTTER': 'fail-build'});
    expect(r.exitCode, 1, reason: output(r));
    expect(s.gitOut(['rev-parse', 'HEAD']), head);
    expect(s.gitOut(['tag', '--list', 'v1.1.0']), isEmpty);
    expect(s.pubspecVersion(), '1.0.0+5');
    expect(s.gitOut(['status', '--porcelain', '--untracked-files=no']), isEmpty);
    expect(s.exists('dist/v1.1.0'), isFalse);
  });

  test('Ctrl-C during the build undoes the version commit (exit 130)', () async {
    final head = s.gitOut(['rev-parse', 'HEAD']);
    final process = await s.startFrk(['release', 'v1.1.0', 'web', '--skip-checks'], env: {'FAKE_FLUTTER': 'slow'});
    final out = StringBuffer();
    process.stdout.transform(utf8.decoder).listen(out.write);
    process.stderr.transform(utf8.decoder).listen(out.write);
    // Wait until the slow build has started.
    final deadline = DateTime.now().add(const Duration(seconds: 20));
    while (!s.calls().any((c) => c.startsWith('flutter build web')) && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(s.gitOut(['log', '-1', '--format=%s']), 'release v1.1.0', reason: 'the commit exists mid-build');
    process.kill(ProcessSignal.sigint);
    final code = await process.exitCode.timeout(const Duration(seconds: 20));
    expect(code, 130, reason: '$out');
    expect('$out', contains('interrupted'));
    expect(s.gitOut(['rev-parse', 'HEAD']), head);
    expect(s.pubspecVersion(), '1.0.0+5');
    expect(s.gitOut(['tag', '--list', 'v1.1.0']), isEmpty);
    expect(s.exists('dist/v1.1.0'), isFalse);
    expect(s.releaseLockReleased(), isTrue);
  });

  test('an interrupted release that could not clean up is detected and undone with --abort', () {
    // Simulate a machine that died mid-release: an untagged release commit.
    s.write('pubspec.yaml', 'name: demo\nversion: 1.1.0+6\n');
    s.git(['commit', '-qam', 'release v1.1.0']);
    s.write('dist/v1.1.0/partial.zip', 'x');

    var r = s.frk(['release', 'v1.1.0', 'web', '--dry-run']);
    expect(r.exitCode, 1);
    expect('${r.stderr}', contains('frk release --abort'));
    r = s.frk(['doctor']);
    expect('${r.stdout}', contains('a release was interrupted'));

    r = s.frk(['release', '--abort']);
    expect(r.exitCode, 0, reason: output(r));
    expect(s.gitOut(['log', '-1', '--format=%s']), 'init');
    expect(s.pubspecVersion(), '1.0.0+5');
    expect(s.exists('dist/v1.1.0'), isFalse);

    r = s.frk(['release', '--abort']);
    expect(r.exitCode, 1, reason: 'nothing left to undo');
    expect('${r.stderr}', contains('no interrupted release'));
  });

  test('--abort --dry-run shows what it would undo and changes nothing', () {
    s.write('pubspec.yaml', 'name: demo\nversion: 1.1.0+6\n');
    s.git(['commit', '-qam', 'release v1.1.0']);
    s.write('dist/v1.1.0/partial.zip', 'x');
    final head = s.gitOut(['rev-parse', 'HEAD']);
    final r = s.frk(['release', '--abort', '--dry-run']);
    expect(r.exitCode, 0, reason: output(r));
    expect('${r.stdout}', contains('Dry run: nothing changed'));
    expect('${r.stdout}', contains('remove the incomplete dist/v1.1.0/'));
    expect(s.gitOut(['rev-parse', 'HEAD']), head);
    expect(s.exists('dist/v1.1.0/partial.zip'), isTrue);
    expect(s.exists('.dart_tool/frk/release.lock'), isFalse, reason: 'a dry run takes no lock');
  });

  test('--abort rejects options that have no effect with it', () {
    final r = s.frk(['release', '--abort', '--all']);
    expect(r.exitCode, 2);
    expect('${r.stderr}', contains('--all has no effect'));
  });

  test('--abort refuses when other files are modified', () {
    s.write('pubspec.yaml', 'name: demo\nversion: 1.1.0+6\n');
    s.git(['commit', '-qam', 'release v1.1.0']);
    s.write('CHANGELOG.md', 'edited');
    final r = s.frk(['release', '--abort']);
    expect(r.exitCode, 1);
    expect('${r.stderr}', contains('commit or stash'));
    expect(s.gitOut(['log', '-1', '--format=%s']), 'release v1.1.0');
  });

  test('--abort is refused while a release holds the lock, before HEAD is inspected', () {
    // A release in another terminal holds the lock (this test process is
    // alive) and has just tagged its commit. --abort must not look at HEAD.
    s.write('pubspec.yaml', 'name: demo\nversion: 1.1.0+6\n');
    s.git(['commit', '-qam', 'release v1.1.0']);
    s.git(['tag', 'v1.1.0']);
    s.holdReleaseLock();
    final r = s.frk(['release', '--abort']);
    expect(r.exitCode, 1);
    expect('${r.stderr}', contains('another frk release is running'));
    expect(s.gitOut(['log', '-1', '--format=%s']), 'release v1.1.0', reason: 'nothing was undone');
  });

  test('a second release while one is running is refused', () {
    s.holdReleaseLock(record: '$pid 2026-01-01T00:00:00Z\n');
    final r = s.frk(['release', 'v1.1.0', 'web']);
    expect(r.exitCode, 1);
    expect('${r.stderr}', contains('another frk release is running'));
    expect(s.gitOut(['tag', '--list', 'v1.1.0']), isEmpty);
  });

  test('a lock that names a process which has gone is not trusted while it is held', () {
    // The file names a dead process, but someone holds the lock: that one
    // wins. (Guessing staleness from the process ID let two releases in.)
    s.holdReleaseLock(record: '999999 2026-01-01T00:00:00Z\n');
    final r = s.frk(['release', 'v1.1.0', 'web']);
    expect(r.exitCode, 1, reason: output(r));
    expect('${r.stderr}', contains('another frk release is running'));
    expect(s.gitOut(['tag', '--list', 'v1.1.0']), isEmpty);
  });

  test('a lock file left by a release that has gone is ignored', () {
    s.write('.dart_tool/frk/release.lock', '999999 2026-01-01T00:00:00Z\n');
    final r = s.frk(['release', 'v1.1.0', 'web']);
    expect(r.exitCode, 0, reason: output(r));
  });

  test('release patch and minor pick the next version after the last tag', () {
    var r = s.frk(['release', 'patch', 'web', '--dry-run']);
    expect(r.exitCode, 0, reason: output(r));
    expect('${r.stdout}', contains('Next patch version after v1.0.0: v1.0.1'));
    r = s.frk(['release', 'minor', 'web']);
    expect(r.exitCode, 0, reason: output(r));
    expect(s.gitOut(['tag', '--list', 'v1.1.0']), 'v1.1.0');
  });

  test('release patch needs an earlier tag', () {
    s.git(['tag', '-d', 'v1.0.0']);
    final r = s.frk(['release', 'patch', 'web', '--dry-run', '--offline']);
    expect(r.exitCode, 1);
    expect('${r.stderr}', contains('Give the first version explicitly'));
  });

  test('rejects a version that is not higher than the last tag', () {
    for (final v in ['v1.0.0', 'v0.9.9']) {
      final r = s.frk(['release', v, 'web']);
      expect(r.exitCode, isNot(0), reason: v);
      expect('${r.stderr}', anyOf(contains('not higher'), contains('already exists')));
    }
  });

  test('requires a changelog section when configured', () {
    final r = s.frk(['release', 'v1.2.0', 'web']);
    expect(r.exitCode, isNot(0));
    expect('${r.stderr}', contains('CHANGELOG.md has no'));
  });

  test('refuses uncommitted changes but accepts a frk build bump', () {
    s.write('release.yaml', 'app: demo\nchangelog: required\ntargets: [web]\n# x\n');
    var r = s.frk(['release', 'v1.1.0', 'web', '--dry-run']);
    expect(r.exitCode, isNot(0));
    expect('${r.stderr}', contains('commit or stash'));
    s.git(['checkout', '--', 'release.yaml']);

    r = s.frk(['build', 'web']);
    expect(r.exitCode, 0, reason: output(r));
    expect(s.pubspecVersion(), '1.0.0+6');
    r = s.frk(['release', 'v1.1.0', 'web']);
    expect(r.exitCode, 0, reason: output(r));
    expect(s.pubspecVersion(), '1.1.0+7');
  });

  test('lists untracked files, which are not part of the release commit', () {
    s.write('lib/new_screen.dart', '// not added');
    final r = s.frk(['release', 'v1.1.0', 'web', '--dry-run']);
    expect(r.exitCode, 0, reason: output(r));
    expect('${r.stderr}', contains('lib/new_screen.dart'));
  });

  test('a commit refused by a pre-commit hook leaves the repository as it was', () {
    // An earlier `frk build` bump, not staged, which a release accepts.
    expect(s.frk(['build', 'web']).exitCode, 0);
    final statusBefore = s.gitOut(['status', '--porcelain']);
    final hook = File(p.join(s.repo, '.git', 'hooks', 'pre-commit'))
      ..writeAsStringSync('#!/bin/sh\necho "hook says no" >&2\nexit 1\n');
    Process.runSync('chmod', ['+x', hook.path]);

    var r = s.frk(['release', 'v1.1.0', 'web', '--skip-checks']);
    expect(r.exitCode, 1, reason: output(r));
    expect(s.gitOut(['log', '-1', '--format=%s']), 'init');
    expect(s.gitOut(['status', '--porcelain']), statusBefore, reason: 'nothing left staged');
    expect(s.pubspecVersion(), '1.0.0+6');

    // Once the hook allows it, the same release goes through.
    hook.deleteSync();
    r = s.frk(['release', 'v1.1.0', 'web', '--skip-checks']);
    expect(r.exitCode, 0, reason: output(r));
    expect(s.pubspecVersion(), '1.1.0+7');
  });

  test('dry run changes nothing', () {
    final r = s.frk(['release', 'v1.1.0', 'web', '--dry-run']);
    expect(r.exitCode, 0, reason: output(r));
    expect('${r.stdout}', contains('Dry run'));
    expect(s.pubspecVersion(), '1.0.0+5');
    expect(s.gitOut(['tag', '--list', 'v1.1.0']), isEmpty);
  });

  test('targets that this OS cannot build are refused, not silently skipped', () {
    s.write('release.yaml', 'app: demo\nchangelog: required\ntargets: [web, windows]\n');
    s.git(['commit', '-qam', 'windows']);
    var r = s.frk(['release', 'v1.1.0', '--all', '--dry-run']);
    expect(r.exitCode, isNot(0));
    expect('${r.stderr}', contains('windows'));
    r = s.frk(['release', 'v1.1.0', '--all', '--skip-unavailable', '--dry-run']);
    expect(r.exitCode, 0, reason: output(r));
  });

  test('releases only from the configured branch', () {
    s.git(['checkout', '-q', '-b', 'feature']);
    final r = s.frk(['release', 'v1.1.0', 'web', '--dry-run']);
    expect(r.exitCode, isNot(0));
    expect('${r.stderr}', contains("releases are made from 'main'"));
  });

  test('--no-tree-shake-icons reaches flutter build exactly once', () {
    s.write('release.yaml',
        'app: demo\nchangelog: required\ntargets: [web]\nweb:\n  build_args: [--no-tree-shake-icons]\n');
    s.git(['commit', '-qam', 'args']);
    var r = s.frk(['build', 'web', '--no-tree-shake-icons', '--no-bump']);
    expect(r.exitCode, 0, reason: output(r));
    r = s.frk(['release', 'v1.1.0', 'web', '--no-tree-shake-icons', '--skip-checks']);
    expect(r.exitCode, 0, reason: output(r));
    final builds = s.calls().where((c) => c.startsWith('flutter build web')).toList();
    expect(builds, hasLength(2));
    for (final b in builds) {
      expect('--no-tree-shake-icons'.allMatches(b), hasLength(1), reason: b);
    }
  });

  test('without the flag, builds are unchanged', () {
    expect(s.frk(['build', 'web', '--no-bump']).exitCode, 0);
    expect(s.calls().singleWhere((c) => c.startsWith('flutter build')), 'flutter build web --release');
  });

  group('verify', () {
    setUp(() => expect(s.frk(['release', 'v1.1.0', 'web']).exitCode, 0));

    test('passes for an untouched release (default: the last tag)', () {
      final r = s.frk(['verify']);
      expect(r.exitCode, 0, reason: output(r));
      expect('${r.stdout}', contains('v1.1.0 verified.'));
    });

    test('fails when an artefact was changed', () {
      File(p.join(s.repo, 'dist/v1.1.0/demo-1.1.0+6-web.zip')).writeAsStringSync('tampered');
      final r = s.frk(['verify', 'v1.1.0']);
      expect(r.exitCode, 1);
      expect('${r.stdout}', contains('does not match its checksum'));
    });

    test('fails when another release was copied into the folder', () {
      // Every checksum agrees, but these are v1.1.0's files, not v1.2.0's.
      final from = Directory(p.join(s.repo, 'dist/v1.1.0'));
      final to = Directory(p.join(s.repo, 'dist/v1.2.0'))..createSync();
      for (final f in from.listSync().whereType<File>()) {
        f.copySync(p.join(to.path, p.basename(f.path)));
      }
      final r = s.frk(['verify', 'v1.2.0']);
      expect(r.exitCode, 1, reason: output(r));
      expect('${r.stdout}', contains('manifest is for release v1.1.0, not v1.2.0'));
      expect('${r.stdout}', isNot(contains('verified.')));
    });

    test('fails for a file that is not in SHA256SUMS', () {
      s.write('dist/v1.1.0/extra.apk', 'x');
      final r = s.frk(['verify', 'v1.1.0']);
      expect(r.exitCode, 1);
      expect('${r.stdout}', contains('extra.apk is not listed'));
    });
  });

  test('changelog prints one version\'s notes', () {
    var r = s.frk(['changelog', 'v1.0.1']);
    expect(r.exitCode, 0, reason: output(r));
    expect('${r.stdout}'.trim(), '- y');
    r = s.frk(['changelog', 'v9.9.9']);
    expect(r.exitCode, 1);
  });

  test('version --json is machine-readable', () {
    final r = s.frk(['version', '--json']);
    expect(r.exitCode, 0, reason: output(r));
    final v = jsonDecode('${r.stdout}') as Map<String, dynamic>;
    expect(v['version'], '1.0.0');
    expect(v['build'], 5);
    expect(v['lastRelease'], 'v1.0.0');
    expect(v['next'], {'patch': 'v1.0.1', 'minor': 'v1.1.0', 'major': 'v2.0.0'});
  });

  test('doctor --json reports checks without extra text on stdout', () {
    final r = s.frk(['doctor', '--json']);
    final d = jsonDecode('${r.stdout}') as Map<String, dynamic>;
    expect(d['schemaVersion'], 1);
    expect(d['app'], 'demo');
    expect(d['ok'], r.exitCode == 0);
    expect((d['checks'] as List).map((c) => (c as Map)['message']), contains('pubspec.yaml version 1.0.0+5'));
  });

  test('-C runs in another folder', () {
    final r = s.frk(['-C', s.repo, 'version'], workingDirectory: s.root);
    expect(r.exitCode, 0, reason: output(r));
    expect('${r.stdout}', contains('1.0.0+5'));
  });

  test('a project pinned with FVM builds with its own Flutter', () {
    s.write('.fvmrc', '{"flutter": "3.0.0"}');
    var r = s.frk(['build', 'web', '--no-bump']);
    expect(r.exitCode, 1);
    expect('${r.stderr}', contains('fvm install'));
    final sdkBin = p.join(s.repo, '.fvm', 'flutter_sdk', 'bin');
    Directory(sdkBin).createSync(recursive: true);
    File(p.join(sdkBin, 'flutter'))
        .writeAsStringSync('#!/bin/sh\necho "fvm-flutter \$*" >> "${s.callLog}"\nmkdir -p build/web\n');
    Process.runSync('chmod', ['+x', p.join(sdkBin, 'flutter')]);
    r = s.frk(['build', 'web', '--no-bump']);
    expect(r.exitCode, 0, reason: output(r));
    expect(s.calls(), contains('fvm-flutter build web --release'));
  });
}
