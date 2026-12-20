import 'dart:io';

import 'package:path/path.dart' as p;

import '../android_tools.dart';
import '../apple_tools.dart';
import '../config.dart';
import '../flutter_sdk.dart';
import '../git.dart';
import '../links.dart';
import '../output.dart';
import '../release_lock.dart';
import '../report.dart';
import '../secret_store.dart';
import '../secrets.dart';
import '../store.dart';
import 'keys_store.dart';
import 'migrate.dart';
import '../shell.dart';
import '../version.dart';

/// Warn when the upload certificate expires within this many days.
const certificateWarningDays = 180;

/// The app's Gradle build file that holds the frk signing snippet, Kotlin
/// (`build.gradle.kts`) or Groovy (`build.gradle`); null if neither exists.
File? appGradleFile(String root) {
  for (final name in ['build.gradle.kts', 'build.gradle']) {
    final f = File(p.join(root, 'android', 'app', name));
    if (f.existsSync()) return f;
  }
  return null;
}

/// Checks tools, config, secrets and permissions. Returns the exit code.
int doctor({required bool fix, bool json = false, DateTime? now}) {
  final r = Report(json: json);
  r.section('Tools');
  String? flutter;
  try {
    flutter = flutterExecutable();
  } on FrkException catch (e) {
    r.bad(e.message);
  }
  if (flutter != null) {
    final found = flutter == 'flutter' ? which('flutter') : (File(flutter).existsSync() ? flutter : null);
    if (found == null) {
      r.bad('$flutter is not on PATH');
    } else {
      r.ok(flutter == 'flutter' ? 'flutter' : 'flutter: $flutter');
    }
  }
  which('git') == null ? r.bad('git is not on PATH') : r.ok('git');
  // A note, not a problem: env: and file: references work everywhere.
  final secrets = nativeBackendStatus();
  secrets.ok ? r.ok(secrets.message) : r.note(secrets.message);

  AppConfig cfg;
  try {
    cfg = loadConfig();
  } on FrkException catch (e) {
    r.bad(e.message);
    return _finish(r, json, null);
  }
  final android = cfg.targets.contains(Target.android);
  if (android) {
    which('keytool') == null ? r.bad('keytool is not on PATH (install a JDK 17+)') : r.ok('keytool');
    findApksigner() == null ? r.bad('apksigner not found (Android SDK build-tools)') : r.ok('apksigner');
    findAdb() == null ? r.note('adb not found (needed to deploy to Android devices)') : r.ok('adb');
    final sdk = androidSdk();
    if (sdk != null) {
      // A note, not a problem: Flutter may use another SDK (`flutter config --android-sdk`).
      androidSdkLicenceAccepted(sdk)
          ? r.ok('Android SDK licence accepted ($sdk)')
          : r.note('the Android SDK licence has not been accepted in $sdk. '
              'Run: flutter doctor --android-licenses');
    } else {
      r.note('Android SDK not found, so its licence was not checked (set ANDROID_HOME)');
    }
  }
  final ios = cfg.targets.contains(Target.ios);
  if (Platform.isMacOS && (ios || cfg.targets.contains(Target.macos))) {
    if (which('xcrun') == null) {
      r.bad('Xcode command line tools are missing');
    } else {
      r.ok('xcrun (Xcode)');
      _xcode(r, cfg, ios: ios);
    }
  }

  r.section('App: ${cfg.app}  (${cfg.root})');
  r.ok('release.yaml: targets ${cfg.targets.map((t) => t.name).join(', ')}; releases from ${cfg.branch}');
  try {
    final v = readPubspecVersion(File(cfg.pubspecPath).readAsStringSync());
    r.ok('pubspec.yaml version $v');
    final git = Git(cfg.root);
    if (git.isRepo) {
      final last = highestReleaseTag(git.tags());
      r.ok('last release tag: ${last == null ? '(none yet)' : 'v$last'}');
      if (!git.isIgnored('dist/x')) r.note('dist/ is not git-ignored; add `/dist/` to .gitignore');
      final interrupted = interruptedRelease(git);
      if (interrupted != null) {
        r.bad('the last commit, "release $interrupted", has no tag: a release was interrupted. '
            'Run: frk release --abort');
      }
    } else {
      r.bad('not a git repository');
    }
  } on FrkException catch (e) {
    r.bad(e.message);
  }

  if (android) _androidSigning(r, cfg, fix: fix, now: now ?? DateTime.now());
  _store(r, fix: fix, now: (now ?? DateTime.now()).toUtc());
  return _finish(r, json, cfg);
}

/// The frk store on this computer: layout version, permissions, team
/// certificates and profiles that expire, and frk 0.2 settings not yet migrated.
void _store(Report r, {required bool fix, required DateTime now}) {
  final root = FrkStore.root;
  final pending = planMigration().where((i) => i.migratable).map((i) => i.app).toList();
  if (!Directory(root).existsSync() && pending.isEmpty) return;
  r.section('frk store  ($root)');
  if (Directory(root).existsSync()) {
    try {
      final version = FrkStore.schemaVersion();
      version == null
          ? r.note('store.yaml is missing (frk writes it the next time it saves something)')
          : r.ok('layout version $version');
    } on FrkException catch (e) {
      r.bad(e.message);
    }
    var private = 0;
    final entries = [Directory(root), ...Directory(root).listSync(recursive: true, followLinks: false)];
    for (final e in entries) {
      final bits = permissionBits(e.path);
      if (bits == null || (bits & 0x3F) == 0) {
        private++;
        continue;
      }
      _checkPrivate(r, e.path, fix: fix);
    }
    if (private == entries.length) r.ok('all ${entries.length} files and folders are private');
    for (final item in storeItems(android: false)) {
      final day = item.validUntil?.toIso8601String().substring(0, 10);
      switch (item.status(now)) {
        case 'expired':
          r.bad('${item.kind} ${p.basename(item.path)} (${item.usedBy}) expired on $day');
        case 'expiring':
          r.note('${item.kind} ${p.basename(item.path)} (${item.usedBy}) expires on $day');
        case 'problem':
          r.bad('${p.basename(item.path)} (${item.usedBy}): ${item.problem}');
      }
    }
  }
  if (pending.isNotEmpty) {
    r.note('frk 0.2 settings not yet in the store: ${pending.join(', ')}. Run: frk migrate');
  }
}

void _xcode(Report r, AppConfig cfg, {required bool ios}) {
  r.section('Xcode');
  final checks = [
    ...xcodeChecks(ios: ios),
    ...cocoapodsChecks(
      podfiles(cfg.root, cfg.targets),
      which('pod') == null ? null : capture('pod', ['--version']),
    ),
  ];
  for (final c in checks) {
    c.ok ? r.ok(c.message) : r.bad(c.message);
  }
}

int _finish(Report r, bool json, AppConfig? cfg) {
  if (json) {
    printJson({
      'schemaVersion': 1,
      'ok': r.problems == 0,
      'problems': r.problems,
      if (cfg != null) 'app': cfg.app,
      if (cfg != null) 'root': cfg.root,
      'checks': r.checksJson(),
    });
  } else {
    r.summary();
    if (r.problems > 0) info('Setting up this computer: ${setupGuideUrl()}');
  }
  return r.exitCode;
}

void _androidSigning(Report r, AppConfig cfg, {required bool fix, required DateTime now}) {
  r.section('Android signing');
  final a = cfg.android!;
  final gradle = appGradleFile(cfg.root);
  final gradleName = gradle == null ? 'android/app/build.gradle.kts' : p.relative(gradle.path, from: cfg.root);
  if (gradle != null && gradle.readAsStringSync().contains('FRK_RELEASE_SIGNING')) {
    r.ok('$gradleName has the frk signing snippet');
  } else {
    r.bad('$gradleName has no frk signing snippet (run `frk init --gradle` to print it)');
  }
  for (final legacy in ['android/key.properties', 'android.keystore']) {
    if (File(p.join(cfg.root, legacy)).existsSync()) {
      r.note('$legacy still exists in the repository folder; frk does not use it. '
          'Move its values to ${AndroidSigning.pathFor(a.secrets)} and delete it.');
    }
  }

  final located = AndroidSigning.locateFile(a.secrets);
  if (located != null) {
    final file = located.path;
    final root = located.kind == SigningSourceKind.store ? FrkStore.root : FrkStore.legacyRoot;
    final paths = <String>[root];
    for (var dir = p.dirname(file); p.isWithin(root, dir); dir = p.dirname(dir)) {
      paths.insert(1, dir);
    }
    for (final path in [...paths, file]) {
      if (!FileSystemEntity.isDirectorySync(path) && !File(path).existsSync()) continue;
      _checkPrivate(r, path, fix: fix);
    }
    if (located.kind == SigningSourceKind.legacy) {
      r.note('signing settings are in the frk 0.2 location ($file). They keep working; '
          'run `frk migrate` to copy them to ${AndroidSigning.pathFor(a.secrets)}.');
    }
  } else if (!AndroidSigning.environmentProvided) {
    r.bad('${AndroidSigning.pathFor(a.secrets)} not found (`frk keys init android`, or ${guidePart(3)})');
    return;
  }
  try {
    final signing = AndroidSigning.load(a.secrets, repoRoot: cfg.root, hint: false);
    r.ok('signing settings: ${signing.file}');
    _checkPrivate(r, p.dirname(signing.keystore), fix: fix);
    _checkPrivate(r, signing.keystore, fix: fix);
    final cert = readSigningKey(signing);
    r.ok("key '${signing.keyAlias}' opens: ${cert.owner}");
    r.detail('SHA-256 ${cert.prettySha256}');
    if (cert.isDebug) r.bad('that is the Android DEBUG key');
    final expiry = certificateExpiryProblem(cert.validUntil, now);
    if (expiry != null) {
      cert.validUntil!.isBefore(now) ? r.bad(expiry) : r.note(expiry);
    }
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

/// A message when the certificate has expired or expires within
/// [certificateWarningDays] of [now]; null otherwise (or when unknown).
String? certificateExpiryProblem(DateTime? validUntil, DateTime now) {
  if (validUntil == null) return null;
  final day = validUntil.toIso8601String().substring(0, 10);
  if (validUntil.isBefore(now)) {
    return 'the upload certificate expired on $day. Ask Google Play support to reset the upload key '
        '(${guidePart(8)}).';
  }
  final days = validUntil.difference(now).inDays;
  if (days <= certificateWarningDays) {
    return 'the upload certificate expires on $day (in $days days). Plan an upload key reset with Google Play.';
  }
  return null;
}

void _checkPrivate(Report r, String path, {required bool fix}) {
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
