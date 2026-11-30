import 'dart:io';

import 'package:path/path.dart' as p;

import '../android_tools.dart';
import '../config.dart';
import '../git.dart';
import '../host.dart';
import '../links.dart';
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

Future<void> release(
  AppConfig cfg, {
  required String versionArg,
  required List<String> targetNames,
  required bool all,
  required bool dryRun,
  required bool skipChecks,
  required bool skipUnavailable,
  required bool offline,
}) async {
  final git = Git(cfg.root);
  if (!git.isRepo) throw FrkException('${cfg.root} is not a git repository.');
  final requested = parseReleaseTag(versionArg);
  final tag = 'v$requested';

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
  if (git.hasUntrackedFiles) warn('there are untracked files; they are not part of the release commit.');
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
  if (git.tagExists(tag)) throw FrkException('tag $tag already exists. Pick a higher version.');
  final pubspecText = File(cfg.pubspecPath).readAsStringSync();
  final current = readPubspecVersion(pubspecText);
  final lastTag = highestReleaseTag(git.tags());
  final problem = releaseVersionProblem(requested, lastTag: lastTag, pubspec: current.name);
  if (problem != null) throw FrkException(problem);
  final newBuild = current.build + 1;
  info('Last release: ${lastTag == null ? '(none yet)' : 'v$lastTag'}');
  info('pubspec.yaml: $current  ->  $requested+$newBuild');

  // 3. Changelog -------------------------------------------------------------
  final changelog = File(p.join(cfg.root, 'CHANGELOG.md'));
  final hasSection = changelog.existsSync() &&
      RegExp('^## \\[${RegExp.escape('$requested')}\\]', multiLine: true).hasMatch(changelog.readAsStringSync());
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

  if (dryRun) {
    step('Dry run: nothing was changed');
    info('Would run checks: ${skipChecks || cfg.checks.isEmpty ? '(skipped)' : cfg.checks.join(', ')}');
    info('Would commit pubspec.yaml as "release $tag" (version $requested+$newBuild)');
    info('Would build ${targets.map((t) => t.name).join(', ')} into dist/$tag/ and tag $tag');
    return;
  }

  // 6. Checks ----------------------------------------------------------------
  if (!skipChecks) {
    if (cfg.checks.contains('analyze')) {
      step('flutter analyze');
      await exec('flutter', ['analyze'], workingDirectory: cfg.root);
    }
    if (cfg.checks.contains('test') && Directory(p.join(cfg.root, 'test')).existsSync()) {
      step('flutter test');
      await exec('flutter', ['test'], workingDirectory: cfg.root);
    }
  }

  // 7. Version commit ---------------------------------------------------------
  step('Committing version $requested+$newBuild');
  File(cfg.pubspecPath).writeAsStringSync(writePubspecVersion(pubspecText, requested, newBuild));
  git.commitFile('pubspec.yaml', 'release $tag');
  final commit = git.head;

  // 8-10. Build, verify, package, tag (undo the commit on any failure) -------
  final artifacts = <Target, List<Artifact>>{};
  try {
    Directory(dist).createSync(recursive: true);
    for (final t in targets) {
      step('Building ${t.name}');
      artifacts[t] = await releaseBuild(cfg, t, baseName: baseName, dist: dist, signing: signing, signingCert: cert);
    }
    step('Writing checksums and the release record');
    final all = artifacts.values.expand((a) => a).toList();
    File(p.join(dist, 'SHA256SUMS')).writeAsStringSync(all.map((a) => '${a.sha256}  ${a.name}\n').join());
    final flutterVersion = capture('flutter', ['--version']).stdout.toString().split('\n').first.trim();
    File(p.join(dist, 'release-record.txt')).writeAsStringSync([
      'app:            ${cfg.app}',
      'version:        $requested+$newBuild',
      'tag:            $tag',
      'commit:         $commit',
      'targets:        ${targets.map((t) => t.name).join(', ')}',
      'built on:       ${hostName()} (${Platform.localHostname})',
      'flutter:        $flutterVersion',
      'built at (UTC): ${DateTime.now().toUtc().toIso8601String()}',
      '',
      for (final a in all) ...[
        a.name,
        '  sha256:        ${a.sha256}',
        if (a.signer != null) '  signer:        ${a.signer!.owner}',
        if (a.signer != null) '  signer sha256: ${a.signer!.prettySha256}',
      ],
      '',
    ].join('\n'));
    git.annotatedTag(tag, '${cfg.app} $requested (build $newBuild): ${targets.map((t) => t.name).join(', ')}');
  } catch (e) {
    stderr.writeln('\nThe release failed; undoing the version commit (no tag was created).');
    try {
      git.undoLastCommit();
    } catch (undoError) {
      stderr.writeln('Could not undo the commit automatically: $undoError\n'
          'Run: git reset --keep HEAD~1');
    }
    if (Directory(dist).existsSync()) Directory(dist).deleteSync(recursive: true);
    rethrow;
  }

  // 11. Next steps -------------------------------------------------------------
  step('Released ${cfg.app} $tag (build $newBuild)');
  for (final a in artifacts.values.expand((a) => a)) {
    info('  dist/$tag/${a.name}');
  }
  info('  dist/$tag/SHA256SUMS');
  info('  dist/$tag/release-record.txt');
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
