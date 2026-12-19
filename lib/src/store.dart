import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import 'secrets.dart';
import 'shell.dart';

/// The layout version of the frk store. A later frk that changes the layout
/// bumps this, and `frk migrate` upgrades older stores.
const storeSchemaVersion = 1;

/// The frk store: the one place frk keeps signing material and credentials.
///
/// ```
/// <root>/store.yaml                         schema_version
/// <root>/apps/<app>/android/signing.env     keystore path, alias, passwords or references
/// <root>/apps/<app>/android/upload.p12      the upload key (new keys)
/// <root>/apps/<app>/apple/                  app provisioning profiles
/// <root>/teams/<team>/apple/                team certificates, profiles, asc.yaml
/// <root>/teams/<team>/google/               Play service-account JSON
/// ```
///
/// The root is `FRK_HOME` when set; otherwise `%APPDATA%\frk` on Windows and
/// `$XDG_CONFIG_HOME/frk` (default `~/.config/frk`) elsewhere. Folders are
/// 700 and files 600.
class FrkStore {
  FrkStore._();

  static String get root {
    final env = Platform.environment;
    final override = env['FRK_HOME'];
    if (override != null && override.isNotEmpty) return override;
    if (Platform.isWindows) {
      final appData = env['APPDATA'];
      if (appData != null && appData.isNotEmpty) return p.join(appData, 'frk');
    }
    final xdg = env['XDG_CONFIG_HOME'];
    if (xdg != null && xdg.isNotEmpty && p.isAbsolute(xdg)) return p.join(xdg, 'frk');
    return p.join(homeDir(), '.config', 'frk');
  }

  /// Where frk 0.2 and earlier kept per-app settings:
  /// `<legacy>/<app>/android-signing.env`. `FRK_CONFIG_HOME` still moves it,
  /// so existing CI jobs keep working.
  static String get legacyRoot => secretsRoot();

  static String get manifest => p.join(root, 'store.yaml');
  static String appDir(String app) => p.join(root, 'apps', app);
  static String androidDir(String app) => p.join(appDir(app), 'android');
  static String appleAppDir(String app) => p.join(appDir(app), 'apple');
  static String teamDir(String team) => p.join(root, 'teams', team);
  static String teamAppleDir(String team) => p.join(teamDir(team), 'apple');
  static String teamGoogleDir(String team) => p.join(teamDir(team), 'google');

  /// The `schema_version` in store.yaml, or null when there is no store yet.
  static int? schemaVersion() {
    final file = File(manifest);
    if (!file.existsSync()) return null;
    final Object? doc;
    try {
      doc = loadYaml(file.readAsStringSync());
    } on YamlException catch (e) {
      throw FrkException('$manifest is not valid YAML: ${e.message}');
    }
    final version = doc is YamlMap ? doc['schema_version'] : null;
    if (version is! int) throw FrkException('$manifest has no schema_version.');
    if (version > storeSchemaVersion) {
      throw FrkException('$manifest has schema_version $version, which is newer than this frk understands '
          '($storeSchemaVersion). Update frk.');
    }
    return version;
  }

  /// Creates [dir] and every folder between it and the store root as 700,
  /// and writes store.yaml when it is missing.
  static void ensureDir(String dir) {
    ensurePrivateDir(root);
    if (!File(manifest).existsSync()) {
      File(manifest).createSync();
      makePrivate(manifest);
      File(manifest).writeAsStringSync('# The frk store. Managed by frk; see doc/storage.md.\n'
          'schema_version: $storeSchemaVersion\n');
    }
    final relative = p.relative(dir, from: root);
    if (relative == '.' || relative.startsWith('..')) return;
    var current = root;
    for (final part in p.split(relative)) {
      current = p.join(current, part);
      ensurePrivateDir(current);
    }
  }

  /// Writes [content] to [path] as a private (600) file, atomically: it goes
  /// to a private temporary file in the same folder, which is renamed into
  /// place only once complete. An interrupted write never leaves a partial
  /// [path] behind.
  static void writePrivateFile(String path, String content) => writePrivateBytes(path, utf8.encode(content));

  /// Like [writePrivateFile], for bytes. When [expectedSha256] is given, the
  /// temporary file must have that SHA-256 before it is renamed into place.
  static void writePrivateBytes(String path, List<int> bytes, {String? expectedSha256}) {
    ensureDir(p.dirname(path));
    final tmp = File(p.join(p.dirname(path), '.${p.basename(path)}.tmp-$pid'));
    try {
      tmp.createSync();
      makePrivate(tmp.path);
      tmp.writeAsBytesSync(bytes, flush: true);
      if (expectedSha256 != null && sha256.convert(tmp.readAsBytesSync()).toString() != expectedSha256) {
        throw FrkException('the copy written to ${tmp.path} does not match; nothing was replaced.');
      }
      tmp.renameSync(path);
    } finally {
      if (tmp.existsSync()) tmp.deleteSync();
    }
  }
}
