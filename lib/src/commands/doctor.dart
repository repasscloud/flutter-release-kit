import 'dart:io';

import 'package:path/path.dart' as p;

import '../android_tools.dart';
import '../config.dart';
import '../git.dart';
import '../links.dart';
import '../secrets.dart';
import '../shell.dart';
import '../version.dart';

class _Report {
  int failures = 0;
  void ok(String m) => info('  ✓ $m');
  void bad(String m) {
    failures++;
    info('  ✗ $m');
  }

  void note(String m) => info('  ! $m');
}

/// Checks tools, config, secrets and permissions. Returns the exit code.
int doctor({required bool fix}) {
  final r = _Report();
  info('Tools');
  for (final tool in ['flutter', 'git']) {
    which(tool) == null ? r.bad('$tool is not on PATH') : r.ok(tool);
  }

  AppConfig cfg;
  try {
    cfg = loadConfig();
  } on FrkException catch (e) {
    r.bad(e.message);
    return 1;
  }
  final android = cfg.targets.contains(Target.android);
  if (android) {
    which('keytool') == null ? r.bad('keytool is not on PATH (install a JDK 17+)') : r.ok('keytool');
    findApksigner() == null ? r.bad('apksigner not found (Android SDK build-tools)') : r.ok('apksigner');
    findAdb() == null ? r.note('adb not found (needed to deploy to Android devices)') : r.ok('adb');
  }
  if (Platform.isMacOS && (cfg.targets.contains(Target.ios) || cfg.targets.contains(Target.macos))) {
    which('xcrun') == null ? r.bad('Xcode command line tools are missing') : r.ok('xcrun (Xcode)');
  }

  info('\nApp: ${cfg.app}  (${cfg.root})');
  r.ok('release.yaml: targets ${cfg.targets.map((t) => t.name).join(', ')}; releases from ${cfg.branch}');
  try {
    final v = readPubspecVersion(File(cfg.pubspecPath).readAsStringSync());
    r.ok('pubspec.yaml version $v');
    final git = Git(cfg.root);
    if (git.isRepo) {
      final last = highestReleaseTag(git.tags());
      r.ok('last release tag: ${last == null ? '(none yet)' : 'v$last'}');
      if (!git.isIgnored('dist/x')) r.note('dist/ is not git-ignored; add `/dist/` to .gitignore');
    } else {
      r.bad('not a git repository');
    }
  } on FrkException catch (e) {
    r.bad(e.message);
  }

  if (android) {
    info('\nAndroid signing');
    final a = cfg.android!;
    final gradle = File(p.join(cfg.root, 'android', 'app', 'build.gradle.kts'));
    if (gradle.existsSync() && gradle.readAsStringSync().contains('FRK_RELEASE_SIGNING')) {
      r.ok('android/app/build.gradle.kts has the frk signing snippet');
    } else {
      r.bad('android/app/build.gradle.kts has no frk signing snippet (run `frk init --gradle` to print it)');
    }
    for (final legacy in ['android/key.properties', 'android.keystore']) {
      if (File(p.join(cfg.root, legacy)).existsSync()) {
        r.note('$legacy still exists in the repository folder; frk does not use it. '
            'Move its values to ${AndroidSigning.pathFor(a.secrets)} and delete it.');
      }
    }

    final root = secretsRoot();
    final dir = p.dirname(AndroidSigning.pathFor(a.secrets));
    final file = AndroidSigning.pathFor(a.secrets);
    for (final path in [root, dir, file]) {
      if (!FileSystemEntity.isDirectorySync(path) && !File(path).existsSync()) continue;
      _checkPrivate(r, path, fix: fix);
    }
    if (!File(file).existsSync()) {
      r.bad('$file not found (`frk keys init android`, or ${guidePart(3)})');
    } else {
      try {
        final signing = AndroidSigning.load(a.secrets, repoRoot: cfg.root);
        r.ok('signing settings: $file');
        _checkPrivate(r, p.dirname(signing.keystore), fix: fix);
        _checkPrivate(r, signing.keystore, fix: fix);
        final cert = readSigningKey(signing);
        r.ok("key '${signing.keyAlias}' opens: ${cert.owner}");
        info('      SHA-256 ${cert.prettySha256}');
        if (cert.isDebug) r.bad('that is the Android DEBUG key');
        if (a.uploadCertSha256 == null) {
          r.note('pin it in release.yaml so a wrong keystore is caught:\n'
              '      android:\n        upload_cert_sha256: ${cert.prettySha256}');
        } else if (a.uploadCertSha256 == cert.sha256) {
          r.ok('matches upload_cert_sha256 in release.yaml');
        } else {
          r.bad('does NOT match upload_cert_sha256 in release.yaml');
        }
      } on FrkException catch (e) {
        r.bad(e.message);
      }
    }
  }

  info(r.failures == 0 ? '\nAll good.' : '\n${r.failures} problem(s) found.');
  return r.failures == 0 ? 0 : 1;
}

void _checkPrivate(_Report r, String path, {required bool fix}) {
  final bits = permissionBits(path);
  if (bits == null) return;
  final isDir = FileSystemEntity.isDirectorySync(path);
  final want = isDir ? '700' : '600';
  if ((bits & 0x3F) == 0) {
    r.ok('${octal(bits)} $path');
    return;
  }
  if (fix) {
    makePrivate(path);
    r.ok('fixed: ${octal(bits)} -> $want $path');
  } else {
    r.bad('${octal(bits)} $path can be read by other users (run `frk doctor --fix` to make it $want)');
  }
}
