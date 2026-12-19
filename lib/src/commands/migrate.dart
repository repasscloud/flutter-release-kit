import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../android_tools.dart';
import '../output.dart';
import '../secrets.dart';
import '../shell.dart';
import '../store.dart';

/// Name of the note `frk migrate` leaves in each old settings folder.
const migratedNote = 'MIGRATED.txt';

/// One app's frk 0.2 settings and what `frk migrate` would do with them.
class MigrationItem {
  MigrationItem({
    required this.app,
    required this.legacyDir,
    required this.legacySettings,
    required this.keystore,
    required this.certificate,
    required this.targetDir,
    this.problem,
    this.done = false,
  });

  final String app;
  final String legacyDir;
  final String legacySettings;

  /// The keystore the old settings point to (null when unreadable).
  final String? keystore;

  /// `upload-certificate.pem` next to the keystore, when present.
  final String? certificate;
  final String targetDir;

  /// Why this app can't be migrated, or null.
  final String? problem;

  /// True when the store already has settings for this app.
  final bool done;

  String get targetSettings => p.join(targetDir, 'signing.env');
  String? get targetKeystore => keystore == null ? null : p.join(targetDir, p.basename(keystore!));
  String? get targetCertificate => certificate == null ? null : p.join(targetDir, p.basename(certificate!));
  bool get migratable => problem == null && !done;
}

/// Finds every app with frk 0.2 settings under [FrkStore.legacyRoot].
List<MigrationItem> planMigration() {
  final root = Directory(FrkStore.legacyRoot);
  if (!root.existsSync()) return const [];
  final items = <MigrationItem>[];
  final dirs = root.listSync().whereType<Directory>().toList()..sort((a, b) => a.path.compareTo(b.path));
  for (final dir in dirs) {
    final settings = p.join(dir.path, 'android-signing.env');
    if (!File(settings).existsSync()) continue;
    final app = p.basename(dir.path);
    final target = FrkStore.androidDir(app);
    String? keystore;
    String? certificate;
    String? problem;
    try {
      final values = parseEnvFile(File(settings).readAsStringSync(),
          name: settings, allowed: {...AndroidSigning.keys, 'ANDROID_STORE_PASSWORD_REF', 'ANDROID_KEY_PASSWORD_REF'});
      final raw = values['ANDROID_KEYSTORE'];
      if (raw == null || raw.isEmpty) {
        problem = 'it has no ANDROID_KEYSTORE';
      } else {
        keystore = p.normalize(expandHome(raw));
        if (!p.isAbsolute(keystore)) {
          problem = 'ANDROID_KEYSTORE is not an absolute path';
        } else if (!File(keystore).existsSync()) {
          problem = 'its keystore $keystore does not exist';
        } else {
          final pem = p.join(p.dirname(keystore), 'upload-certificate.pem');
          if (File(pem).existsSync()) certificate = pem;
        }
      }
    } on FrkException catch (e) {
      problem = e.message;
    }
    final done = File(p.join(target, 'signing.env')).existsSync();
    if (problem == null && !done && keystore != null) {
      for (final (source, dest) in [
        (keystore, p.join(target, p.basename(keystore))),
        if (certificate != null) (certificate, p.join(target, p.basename(certificate))),
      ]) {
        if (File(dest).existsSync() && _sha(dest) != _sha(source)) {
          problem = '$dest already exists and is a different file';
        }
      }
    }
    items.add(MigrationItem(
      app: app,
      legacyDir: dir.path,
      legacySettings: settings,
      keystore: keystore,
      certificate: certificate,
      targetDir: target,
      problem: problem,
      done: done,
    ));
  }
  return items;
}

String _sha(String path) => sha256.convert(File(path).readAsBytesSync()).toString();

/// Copies [source] to [dest] as a private file and checks the copy.
void _copyPrivate(String source, String dest) {
  if (File(dest).existsSync() && _sha(dest) == _sha(source)) {
    // From an earlier, interrupted run, or staged by hand: keep it, but private.
    makePrivate(dest);
    return;
  }
  // Written to a temporary file and renamed into place once verified, so an
  // interrupted copy never leaves a partial file that would block a rerun.
  FrkStore.writePrivateBytes(dest, File(source).readAsBytesSync(), expectedSha256: _sha(source));
}

/// The old settings text with ANDROID_KEYSTORE pointing at [keystore];
/// every other line (comments, passwords, references) is kept as it was.
String rewriteSettings(String text, String keystore) {
  final lines = text.split('\n');
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i].endsWith('\r') ? lines[i].substring(0, lines[i].length - 1) : lines[i];
    final m = RegExp(r'^(\s*(?:export\s+)?ANDROID_KEYSTORE\s*)=').firstMatch(line);
    if (m != null) lines[i] = '${m[1]}=$keystore';
  }
  return lines.join('\n');
}

/// Migrates one app. Returns a line describing the result.
String migrateOne(MigrationItem item, {required DateTime now}) {
  if (!item.migratable) throw StateError('not migratable');
  final hasKeytool = which('keytool') != null;
  // The certificate the old settings open, to compare with the copy.
  final before = hasKeytool ? readSigningKey(AndroidSigning.load(item.app, hint: false)) : null;

  _copyPrivate(item.keystore!, item.targetKeystore!);
  if (item.certificate != null) _copyPrivate(item.certificate!, item.targetCertificate!);
  // The settings file goes last: while it is missing, frk keeps using the old
  // settings, so an interrupted run changes nothing and can simply be rerun.
  FrkStore.writePrivateFile(
      item.targetSettings, rewriteSettings(File(item.legacySettings).readAsStringSync(), item.targetKeystore!));

  if (before != null) {
    try {
      final signing = AndroidSigning.load(item.app, hint: false);
      if (signing.source != SigningSourceKind.store) throw FrkException('the store settings were not picked up');
      final after = readSigningKey(signing);
      if (after.sha256 != before.sha256) throw FrkException('the copied key has a different certificate');
    } on FrkException catch (e) {
      // Undo only what this run made visible; the copies stay for inspection.
      File(item.targetSettings).deleteSync();
      throw FrkException('${item.app}: ${e.message}. Nothing changed: frk still uses ${item.legacySettings}.');
    }
  }

  File(p.join(item.legacyDir, migratedNote)).writeAsStringSync('''
frk migrate copied this app's Android signing settings into the frk store on ${now.toIso8601String().substring(0, 10)}:
  ${item.targetSettings}
frk now reads that file, and no longer reads this folder.
The original keystore was not moved or deleted: ${item.keystore}
`frk migrate --cleanup` removes this folder once you no longer need it.
''');
  return '${item.app}: copied to ${item.targetDir}'
      '${before == null ? ' (keystore copy checked by SHA-256; install a JDK to also check it opens)' : ', key opens, certificate matches (SHA-256 ${before.prettySha256})'}';
}

/// `frk migrate`.
int migrate({required bool dryRun, required bool yes, DateTime? now}) {
  final items = planMigration();
  if (items.isEmpty) {
    info('Nothing to migrate: no frk 0.2 settings in ${FrkStore.legacyRoot}.');
    return 0;
  }
  info('frk 0.2 settings in ${FrkStore.legacyRoot}:');
  for (final item in items) {
    if (item.done) {
      info('  ${item.app}: already in the store (${item.targetSettings})');
    } else if (item.problem != null) {
      info('  ${item.app}: cannot migrate: ${item.problem}');
    } else {
      info('  ${item.app}: copy ${item.keystore}'
          '${item.certificate == null ? '' : ' and ${p.basename(item.certificate!)}'} to ${item.targetDir}/');
    }
  }
  final todo = items.where((i) => i.migratable).toList();
  final problems = items.where((i) => i.problem != null && !i.done).length;
  if (todo.isEmpty) return problems == 0 ? 0 : 1;
  info('\nNothing is moved or deleted: the old files stay where they are, and each old folder gets a $migratedNote.');
  if (dryRun) {
    info('Dry run: nothing copied. Run `frk migrate` to copy.');
    return 0;
  }
  if (!yes) {
    if (!stdin.hasTerminal) throw FrkException('run `frk migrate --yes` to copy without being asked.');
    final answer =
        prompt('Copy ${todo.length == 1 ? 'it' : 'these ${todo.length}'} into the frk store? [y/N]', defaultValue: 'n');
    if (!{'y', 'yes'}.contains(answer.toLowerCase())) {
      info('Nothing copied.');
      return 1;
    }
  }
  step('Migrating');
  var failed = problems;
  for (final item in todo) {
    try {
      info(migrateOne(item, now: now ?? DateTime.now()));
    } on FrkException catch (e) {
      error(e.message);
      failed++;
    }
  }
  if (failed == 0) {
    info('\nDone. Check each app with `frk doctor`. When you no longer need the old folders: frk migrate --cleanup');
  }
  return failed == 0 ? 0 : 1;
}

/// Every file any app's signing settings depend on, old or migrated: the
/// keystores, the certificates next to the old ones, and `file:` secret
/// references.
Set<String> signingDependencies(List<MigrationItem> items) {
  final deps = <String>{};
  void scan(String settings) {
    if (!File(settings).existsSync()) return;
    for (final line in File(settings).readAsLinesSync()) {
      final m =
          RegExp(r'^\s*(?:export\s+)?(ANDROID_KEYSTORE|ANDROID_\w+_REF)\s*=\s*(.+)$').firstMatch(line.trimRight());
      if (m == null) continue;
      final value = m[2]!;
      if (m[1] == 'ANDROID_KEYSTORE') {
        deps.add(p.normalize(expandHome(value)));
      } else if (value.startsWith('file:')) {
        deps.add(p.normalize(expandHome(value.substring(5))));
      }
    }
  }

  for (final item in items) {
    if (item.certificate != null) deps.add(item.certificate!);
    scan(item.legacySettings);
  }
  final apps = Directory(p.join(FrkStore.root, 'apps'));
  if (apps.existsSync()) {
    for (final dir in apps.listSync().whereType<Directory>()) {
      scan(p.join(dir.path, 'android', 'signing.env'));
    }
  }
  return deps;
}

/// The files in [dependencies] that are inside [item]'s old folder, as
/// written or once symlinks are resolved (a link outside the folder may point
/// at a file inside it).
List<String> cleanupBlockers(MigrationItem item, Set<String> dependencies) {
  final dir = p.normalize(item.legacyDir);
  final realDir = _real(item.legacyDir, directory: true);
  return [
    for (final d in dependencies)
      if (p.isWithin(dir, d) || p.isWithin(realDir, _real(d))) d
  ]..sort();
}

/// [path] with every symlink resolved; the normalised path when it does not
/// exist (nothing there for cleanup to delete).
String _real(String path, {bool directory = false}) {
  try {
    return directory ? Directory(path).resolveSymbolicLinksSync() : File(path).resolveSymbolicLinksSync();
  } on FileSystemException {
    return p.normalize(path);
  }
}

/// `frk migrate --cleanup`: removes old settings folders that were migrated.
/// Keystores are never deleted, and a folder holding a file signing still
/// uses is kept.
int migrateCleanup({required bool yes}) {
  final all = planMigration();
  // Every app's dependencies, so one app's folder is never removed while
  // another app (migrated or not) still uses a file inside it.
  final dependencies = signingDependencies(all);
  final items = <MigrationItem>[];
  var blocked = 0;
  for (final item in all.where((i) => i.done && File(p.join(i.legacyDir, migratedNote)).existsSync())) {
    final blockers = cleanupBlockers(item, dependencies);
    if (blockers.isEmpty) {
      items.add(item);
      continue;
    }
    blocked++;
    warn('kept ${item.legacyDir}: it holds files that are still used (${blockers.join(', ')}). '
        'Move them out of the folder and update the settings, then run --cleanup again.');
  }
  if (items.isEmpty) {
    if (blocked == 0) info('Nothing to clean up: no migrated frk 0.2 settings folders in ${FrkStore.legacyRoot}.');
    return blocked == 0 ? 0 : 1;
  }
  info('These old settings folders were migrated and are no longer read:');
  for (final item in items) {
    info('  ${item.legacyDir}');
  }
  if (!yes) {
    if (!stdin.hasTerminal) throw FrkException('run `frk migrate --cleanup --yes` to remove them without being asked.');
    final answer = prompt('Delete them? [y/N]', defaultValue: 'n');
    if (!{'y', 'yes'}.contains(answer.toLowerCase())) {
      info('Nothing deleted.');
      return 1;
    }
  }
  for (final item in items) {
    Directory(item.legacyDir).deleteSync(recursive: true);
  }
  final root = Directory(FrkStore.legacyRoot);
  if (root.existsSync() && root.listSync().isEmpty) root.deleteSync();
  final keystores = {for (final i in items) i.keystore}.whereType<String>().where((k) => File(k).existsSync());
  info('Deleted.');
  if (keystores.isNotEmpty) {
    info('The original keystores were left in place (the store has copies):');
    for (final k in keystores) {
      info('  $k');
    }
    info('Delete them yourself once your password-manager backup is confirmed.');
  }
  return blocked == 0 ? 0 : 1;
}
