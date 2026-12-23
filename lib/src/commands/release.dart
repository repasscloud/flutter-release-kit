import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:pub_semver/pub_semver.dart';

import '../android_tools.dart';
import '../config.dart';
import '../flutter_sdk.dart';
import '../git.dart';
import '../host.dart';
import '../links.dart';
import '../manifest.dart';
import '../release_lock.dart';
import '../secrets.dart';
import '../shell.dart';
import '../targets.dart';
import '../version.dart';

/// Parses the target list (`android web`, `android,web` or `--all`).
List<Target> selectTargets(AppConfig cfg, List<String> names, {required bool all}) {
  if (all && names.isNotEmpty) throw FrkException('give either target names or --all, not both.');
  if (!all && names.isEmpty) {
    throw FrkException('say which targets to release, e.g. `android web`, or --all '
        '(this app: ${cfg.targets.map((t) => t.name).join(', ')}).');
  }
  if (all) return List.of(cfg.targets);
  final selected = <Target>{};
  for (final name in names.expand((n) => n.split(',')).where((n) => n.trim().isNotEmpty)) {
    if (name.trim() == 'all') return List.of(cfg.targets);
    final t = parseTarget(name);
    if (!cfg.targets.contains(t)) {
      throw FrkException("${t.name} is not in this app's release.yaml targets "
          '(${cfg.targets.map((t) => t.name).join(', ')}).');
    }
    selected.add(t);
  }
  return selected.toList()..sort((a, b) => a.index.compareTo(b.index));
}

/// `patch`, `minor` and `major` ask frk to pick the next version.
const versionBumps = ['patch', 'minor', 'major'];

/// The version [bump] (`patch`, `minor` or `major`) gives after [lastTag].
Version nextVersion(String bump, Version? lastTag) {
  if (lastTag == null) {
    throw FrkException('there is no vX.Y.Z release tag yet, so "$bump" has nothing to count from. '
        'Give the first version explicitly, e.g. frk release v1.0.0 ...');
  }
  return switch (bump) {
    'patch' => lastTag.nextPatch,
    'minor' => lastTag.nextMinor,
    'major' => lastTag.nextMajor,
    _ => throw FrkException('unknown version "$bump"'),
  };
}

Future<void> release(
  AppConfig cfg, {
  required String versionArg,
  required List<String> targetNames,
  required bool all,
  required bool dryRun,
  required bool skipChecks,
  required bool skipUnavailable,
  required bool offline,
  bool bumpBuild = true,
  List<String> extraArgs = const [],
}) async {
  final git = Git(cfg.root);
  if (!git.isRepo) throw FrkException('${cfg.root} is not a git repository.');
  final bump = versionBumps.contains(versionArg.trim().toLowerCase()) ? versionArg.trim().toLowerCase() : null;
  // Check the form now, before any slow step.
  final explicit = bump == null ? parseReleaseTag(versionArg) : null;

  // Take the lock before looking at HEAD and tags, so a release finishing
  // in another terminal can't change them between the check and the use.
  final lock = dryRun ? null : ReleaseLock.acquire(cfg.root);
  try {
    final interrupted = interruptedRelease(git);
    if (interrupted != null) {
      throw FrkException('the last commit, "release $interrupted", has no tag: an earlier release was interrupted '
          'before it finished.\nUndo it with: frk release --abort');
    }
    await _release(cfg, git,
        bump: bump,
        explicit: explicit,
        targetNames: targetNames,
        all: all,
        dryRun: dryRun,
        skipChecks: skipChecks,
        skipUnavailable: skipUnavailable,
        offline: offline,
        bumpBuild: bumpBuild,
        extraArgs: extraArgs);
  } finally {
    lock?.release();
  }
}

Future<void> _release(
  AppConfig cfg,
  Git git, {
  required String? bump,
  required Version? explicit,
  required List<String> targetNames,
  required bool all,
  required bool dryRun,
  required bool skipChecks,
  required bool skipUnavailable,
  required bool offline,
  required bool bumpBuild,
  required List<String> extraArgs,
}) async {
  // 1. Repository state ------------------------------------------------------
  step('Checking the repository');
  final branch = git.branch;
  if (branch != cfg.branch) {
    throw FrkException(
        "releases are made from '${cfg.branch}', but you are on '${branch.isEmpty ? '(detached)' : branch}'. "
        'Run: git checkout ${cfg.branch}');
  }
  final changed = git.changedTrackedFiles();
  final pubspecDirty = changed.contains('pubspec.yaml');
  final others = changed.where((f) => f != 'pubspec.yaml').toList();
  if (others.isNotEmpty || (pubspecDirty && !git.onlyVersionLineChanged('pubspec.yaml'))) {
    throw FrkException('commit or stash your changes first; the release must match a commit:\n'
        '${changed.map((f) => '  $f').join('\n')}');
  }
  if (pubspecDirty) info('pubspec.yaml only has a build-number change from `frk build`; that is fine.');
  final untracked = git.untrackedFiles();
  if (untracked.isNotEmpty) {
    const shown = 10;
    warn('these files are not committed, so they are not part of the release commit. If the app uses any of '
        'them, the release cannot be rebuilt from its tag:\n'
        '${untracked.take(shown).map((f) => '  $f').join('\n')}'
        '${untracked.length > shown ? '\n  ... and ${untracked.length - shown} more' : ''}');
  }
  info('Branch ${cfg.branch}, commit ${git.head.substring(0, 12)}');

  // 2. Version ---------------------------------------------------------------
  step('Checking the version');
  if (git.hasRemote('origin') && !offline) {
    git.fetchTags('origin');
    info('Fetched tags from origin.');
  } else if (offline) {
    warn('--offline: tags were not fetched, so a release made on another machine would not be seen.');
  } else {
    warn('no origin remote; comparing against local tags only.');
  }
  final lastTag = highestReleaseTag(git.tags());
  final requested = explicit ?? nextVersion(bump!, lastTag);
  if (bump != null) info('Next $bump version after v$lastTag: v$requested');
  final tag = 'v$requested';
  if (git.tagExists(tag)) throw FrkException('tag $tag already exists. Pick a higher version.');
  final pubspecText = File(cfg.pubspecPath).readAsStringSync();
  final current = readPubspecVersion(pubspecText);
  final problem = releaseVersionProblem(requested, lastTag: lastTag, pubspec: current.name);
  if (problem != null) throw FrkException(problem);
  if (!bumpBuild && current.build == 0) {
    throw FrkException('--no-bump needs a build number to keep: pubspec.yaml says $current. '
        'Set one, e.g. `version: $requested+1`.');
  }
  final newBuild = bumpBuild ? current.build + 1 : current.build;
  final newPubspecText = writePubspecVersion(pubspecText, requested, newBuild);
  // With --no-bump the committed pubspec.yaml may already say this version.
  // Then there is nothing to commit, and the tag goes on the current commit.
  final needsCommit = pubspecDirty || newPubspecText != pubspecText;
  info('Last release: ${lastTag == null ? '(none yet)' : 'v$lastTag'}');
  info('pubspec.yaml: $current  ->  $requested+$newBuild${bumpBuild ? '' : '  (--no-bump: build number kept)'}');

  // 3. Changelog -------------------------------------------------------------
  final changelog = File(p.join(cfg.root, 'CHANGELOG.md'));
  final hasSection = changelog.existsSync() && changelogSection(changelog.readAsStringSync(), '$requested') != null;
  if (!hasSection) {
    if (cfg.changelog == ChangelogPolicy.required) {
      throw FrkException('CHANGELOG.md has no "## [$requested] - YYYY-MM-DD" section. Add it and commit first.');
    }
    info('CHANGELOG.md has no [$requested] section (optional for this app).');
  } else {
    info('CHANGELOG.md has a [$requested] section.');
  }

  // 4. Targets ---------------------------------------------------------------
  step('Checking targets');
  final wanted = selectTargets(cfg, targetNames, all: all);
  final targets = <Target>[];
  final unavailable = <String>[];
  for (final t in wanted) {
    final why = hostProblem(t) ?? releaseSupportProblem(t);
    if (why == null) {
      targets.add(t);
    } else {
      unavailable.add('  ${t.name}: $why');
    }
  }
  if (unavailable.isNotEmpty) {
    if (!skipUnavailable || targets.isEmpty) {
      throw FrkException('these targets cannot be released from this ${hostName()} machine:\n'
          '${unavailable.join('\n')}\n'
          '${targets.isEmpty ? '' : 'Add --skip-unavailable to release only: ${targets.map((t) => t.name).join(', ')}'}');
    }
    warn('skipping:\n${unavailable.join('\n')}');
  }
  info('Releasing: ${targets.map((t) => t.name).join(', ')}');

  // 5. Signing (fails fast, before the slow build) ---------------------------
  AndroidSigning? signing;
  Certificate? cert;
  if (targets.contains(Target.android)) {
    step('Opening the Android signing key');
    signing = AndroidSigning.load(cfg.android!.secrets, repoRoot: cfg.root);
    if (!isPrivate(signing.keystore)) {
      throw FrkException('${signing.keystore} can be read by other users. Run: frk doctor --fix');
    }
    cert = readSigningKey(signing);
    info('Key: ${cert.owner}');
    info('SHA-256: ${cert.prettySha256}');
    if (cert.isDebug) throw FrkException('the configured keystore holds the Android DEBUG key.');
    final pinned = cfg.android!.uploadCertSha256;
    if (pinned != null && pinned != cert.sha256) {
      throw FrkException('this key is not the one pinned in release.yaml (upload_cert_sha256). '
          'Wrong keystore for ${cfg.app}?');
    }
  }

  final dist = p.join(cfg.root, 'dist', tag);
  final baseName = '${cfg.app}-$requested+$newBuild';
  if (Directory(dist).existsSync()) throw FrkException('$dist already exists; remove it first.');
  final flutter = flutterExecutable(cfg.root);

  if (dryRun) {
    step('Dry run: nothing was changed');
    info('Would run checks: ${skipChecks || cfg.checks.isEmpty ? '(skipped)' : cfg.checks.join(', ')}');
    info(needsCommit
        ? 'Would commit pubspec.yaml as "release $tag" (version $requested+$newBuild)'
        : 'Would make no commit: pubspec.yaml already says $requested+$newBuild');
    info('Would build ${targets.map((t) => t.name).join(', ')} into dist/$tag/ and tag $tag');
    return;
  }

  // 6. Checks ----------------------------------------------------------------
  await guardInterrupts(() async {
    if (skipChecks) return;
    if (cfg.checks.contains('analyze')) {
      step('flutter analyze');
      await exec(flutter, ['analyze'], workingDirectory: cfg.root);
    }
    if (cfg.checks.contains('test') && Directory(p.join(cfg.root, 'test')).existsSync()) {
      step('flutter test');
      await exec(flutter, ['test'], workingDirectory: cfg.root);
    }
  });

  // 7-10. Version commit, build, verify, package, tag. Any failure, including
  // Ctrl-C, undoes the commit and removes dist/vX.Y.Z.
  final artifacts = <Target, List<Artifact>>{};
  await guardInterrupts(() async {
    if (needsCommit) {
      step('Committing version $requested+$newBuild');
      File(cfg.pubspecPath).writeAsStringSync(newPubspecText);
      try {
        git.commitFile('pubspec.yaml', 'release $tag');
      } catch (_) {
        // Nothing was committed (a pre-commit hook may have refused). commitFile
        // has put the index back; put the file back too.
        File(cfg.pubspecPath).writeAsStringSync(pubspecText);
        rethrow;
      }
    } else {
      step('Version $requested+$newBuild is already committed');
    }
    final commit = git.head;
    try {
      Directory(dist).createSync(recursive: true);
      for (final t in targets) {
        throwIfInterrupted();
        step('Building ${t.name}');
        artifacts[t] = await releaseBuild(cfg, t,
            baseName: baseName, dist: dist, signing: signing, signingCert: cert, extraArgs: extraArgs);
      }
      throwIfInterrupted();
      step('Writing checksums, the release record and the manifest');
      final all = artifacts.values.expand((a) => a).toList();
      File(p.join(dist, 'SHA256SUMS')).writeAsStringSync(all.map((a) => '${a.sha256}  ${a.name}\n').join());
      final flutterVersion = capture(flutter, ['--version']).stdout.toString().split('\n').first.trim();
      final now = DateTime.now().toUtc();
      File(p.join(dist, 'release-record.txt')).writeAsStringSync([
        'app:            ${cfg.app}',
        'version:        $requested+$newBuild',
        'tag:            $tag',
        'commit:         $commit',
        'targets:        ${targets.map((t) => t.name).join(', ')}',
        'built on:       ${hostName()} (${Platform.localHostname})',
        'flutter:        $flutterVersion',
        'built at (UTC): ${now.toIso8601String()}',
        '',
        for (final a in all) ...[
          a.name,
          '  sha256:        ${a.sha256}',
          if (a.signer != null) '  signer:        ${a.signer!.owner}',
          if (a.signer != null) '  signer sha256: ${a.signer!.prettySha256}',
        ],
        '',
      ].join('\n'));
      File(p.join(dist, manifestFileName)).writeAsStringSync('${const JsonEncoder.withIndent('  ').convert(
        buildManifest(
          app: cfg.app,
          version: '$requested',
          build: newBuild,
          tag: tag,
          commit: commit,
          flutterVersion: flutterVersion,
          artifacts: all,
          createdAt: now,
        ),
      )}\n');
      throwIfInterrupted();
      git.annotatedTag(tag, '${cfg.app} $requested (build $newBuild): ${targets.map((t) => t.name).join(', ')}');
    } catch (e) {
      // Without a commit of its own, HEAD is the user's work: never undo that.
      if (needsCommit) {
        stderr.writeln('\nThe release failed; undoing the version commit (no tag was created).');
        try {
          git.undoLastCommit();
        } catch (undoError) {
          stderr.writeln('Could not undo the commit automatically: $undoError\n'
              'Run: frk release --abort');
        }
      } else {
        stderr.writeln('\nThe release failed; no commit was made and no tag was created.');
      }
      if (Directory(dist).existsSync()) Directory(dist).deleteSync(recursive: true);
      rethrow;
    }
  });

  // 11. Next steps -------------------------------------------------------------
  step('Released ${cfg.app} $tag (build $newBuild)');
  for (final a in artifacts.values.expand((a) => a)) {
    info('  dist/$tag/${a.name}');
  }
  info('  dist/$tag/SHA256SUMS');
  info('  dist/$tag/release-record.txt');
  info('  dist/$tag/$manifestFileName');
  info('''

Nothing has been pushed. Next:
  1. Push the release commit and tag:
       git push origin ${cfg.branch} $tag''');
  var n = 2;
  if (artifacts.containsKey(Target.android) && cfg.android!.releaseArtifacts.contains('aab')) {
    info('''
  $n. Upload dist/$tag/$baseName.aab in Google Play Console:
       Test and release > Testing > Internal testing > Create new release
       (full steps: ${guidePart(6)})''');
    n++;
  }
  if (artifacts.containsKey(Target.web)) {
    info('  $n. Publish dist/$tag/$baseName-web.zip to your web host.');
  }
}

/// `frk release --abort`: undoes the version commit of an interrupted release.
///
/// Only acts when HEAD is an untagged `release vX.Y.Z` commit (see
/// [interruptedRelease]) and no other tracked file is modified, so it can never
/// discard anyone's work.
void abortRelease(AppConfig cfg, {bool dryRun = false}) {
  final git = Git(cfg.root);
  if (!git.isRepo) throw FrkException('${cfg.root} is not a git repository.');
  // Take the lock first: a release still running elsewhere could tag its
  // commit between these checks and the undo, and its finished release must
  // never be undone. A dry run changes nothing, so it takes no lock, as with
  // `frk release --dry-run`.
  final lock = dryRun ? null : ReleaseLock.acquire(cfg.root);
  try {
    final tag = interruptedRelease(git);
    if (tag == null) {
      throw FrkException('there is no interrupted release to undo: the last commit is '
          '"${git.headSubject}", not an untagged "release vX.Y.Z" commit.');
    }
    final changed = git.changedTrackedFiles();
    if (changed.isNotEmpty) {
      throw FrkException('commit or stash these changes first, so undoing the release commit cannot touch them:\n'
          '${changed.map((f) => '  $f').join('\n')}');
    }
    final dist = Directory(p.join(cfg.root, 'dist', tag));
    if (dryRun) {
      info('Dry run: nothing changed. frk release --abort would:\n'
          '  - undo the "release $tag" commit (${git.head.substring(0, 12)}), putting pubspec.yaml back to its '
          'previous version;\n'
          '${dist.existsSync() ? '  - remove the incomplete dist/$tag/.\n' : ''}');
      return;
    }
    git.undoLastCommit();
    info('Undid the interrupted "release $tag" commit; pubspec.yaml is back to its previous version.');
    if (dist.existsSync()) {
      dist.deleteSync(recursive: true);
      info('Removed the incomplete dist/$tag/.');
    }
  } finally {
    lock?.release();
  }
}

/// The body of the `## [version]` section of a Keep a Changelog file, or null.
String? changelogSection(String changelog, String version) {
  final lines = changelog.split(RegExp(r'\r?\n'));
  final heading = RegExp('^## \\[${RegExp.escape(version)}\\]');
  final start = lines.indexWhere(heading.hasMatch);
  if (start < 0) return null;
  final end = lines.indexWhere((l) => l.startsWith('## ') || RegExp(r'^\[[^\]]+\]:\s').hasMatch(l), start + 1);
  return lines.sublist(start + 1, end < 0 ? lines.length : end).join('\n').trim();
}
