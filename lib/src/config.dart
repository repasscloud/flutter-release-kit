import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import 'links.dart';
import 'shell.dart';

enum Target { android, ios, macos, windows, linux, web }

Target parseTarget(String name) => Target.values.firstWhere(
      (t) => t.name == name.trim().toLowerCase(),
      orElse: () =>
          throw FrkException("unknown target '$name'. Targets: ${Target.values.map((t) => t.name).join(', ')}."),
    );

enum ChangelogPolicy { required, optional }

/// Flavor / entrypoint / extra flutter args for one target.
class BuildOptions {
  const BuildOptions({this.flavor, this.entrypoint, this.args = const []});
  final String? flavor;
  final String? entrypoint;
  final List<String> args;

  List<String> get flutterArgs => [
        if (flavor != null) ...['--flavor', flavor!],
        if (entrypoint != null) ...['-t', entrypoint!],
        ...args,
      ];
}

class AndroidConfig {
  AndroidConfig({
    required this.applicationId,
    required this.release,
    required this.releaseArtifacts,
    required this.secrets,
    this.uploadCertSha256,
    this.play,
  });
  final String applicationId;
  final BuildOptions release;

  /// `aab` (Google Play) and/or `apk` (sideloading).
  final List<String> releaseArtifacts;

  /// The app's folder name in the frk store (and the frk 0.2 settings folder).
  final String secrets;

  /// Optional pinned SHA-256 of the signing certificate (public, not secret).
  final String? uploadCertSha256;

  /// Google Play publishing settings (`android.play`), or null.
  final PlayConfig? play;
}

/// `android.play` in release.yaml: which credentials `frk publish google` uses.
class PlayConfig {
  const PlayConfig({required this.team, this.serviceAccount});

  /// The folder `teams/<team>/google/` in the frk store.
  final String team;

  /// The service-account key's file name in that folder; optional when it
  /// holds exactly one `.json`.
  final String? serviceAccount;
}

/// `ios.app_store` / `macos.app_store` in release.yaml: which App Store
/// Connect key `frk publish apple` uses, and the app's bundle ID.
class AppStoreConfig {
  const AppStoreConfig({this.team, this.bundleId});

  /// The folder `teams/<team>/apple/` in the frk store holding asc.yaml.
  final String? team;
  final String? bundleId;
}

/// Settings allowed in `ios.app_store` and `macos.app_store`.
const appStoreKeys = {'team', 'bundle_id'};

/// Settings allowed in ios: and macos: besides [targetKeys].
const appleKeys = {'app_store'};

/// Settings allowed in `android.play`.
const playKeys = {'team', 'service_account'};

class DevOptions extends BuildOptions {
  const DevOptions({super.flavor, super.entrypoint, super.args, this.guardComponent});

  /// Android only: an activity (e.g. `.ReviewEntry`) that must exist in an
  /// already-installed app before a dev build may replace it.
  final String? guardComponent;
}

class AppConfig {
  AppConfig({
    required this.root,
    required this.app,
    required this.branch,
    required this.changelog,
    required this.checks,
    required this.targets,
    required this.android,
    required this.release,
    required this.dev,
    required this.pre,
    this.appStore = const {},
  });

  /// Repository root (the folder holding release.yaml and pubspec.yaml).
  final String root;
  final String app;
  final String branch;
  final ChangelogPolicy changelog;

  /// Commands run before a release build: `analyze`, `test`.
  final List<String> checks;
  final List<Target> targets;
  final AndroidConfig? android;

  /// Release build options per target (android's live in [android]).
  final Map<Target, BuildOptions> release;

  /// Options for quick builds, deploys and `frk run`, per target.
  final Map<Target, DevOptions> dev;

  /// Commands run before building or running a target, e.g. fetching a wasm file.
  final Map<Target, List<String>> pre;

  /// App Store Connect settings (`ios.app_store`, `macos.app_store`).
  final Map<Target, AppStoreConfig> appStore;

  BuildOptions releaseOptions(Target t) =>
      t == Target.android ? android!.release : (release[t] ?? const BuildOptions());

  /// Quick-build options: the `dev` section if present, else the release options.
  BuildOptions devOptions(Target t) => dev[t] ?? releaseOptions(t);

  String get pubspecPath => p.join(root, 'pubspec.yaml');
}

const configFileName = 'release.yaml';

/// Settings allowed at the top of release.yaml (also listed in
/// schema/release.schema.json; a test keeps the two in step).
const topLevelKeys = {
  'app',
  'branch',
  'changelog',
  'checks',
  'targets',
  'android',
  'ios',
  'macos',
  'windows',
  'linux',
  'web',
  'dev'
};

/// Settings allowed in every target section (`web:`, `ios:`, ...).
const targetKeys = {'flavor', 'entrypoint', 'build_args', 'pre'};

/// Extra settings allowed in the `android:` section.
const androidKeys = {'application_id', 'release_artifacts', 'secrets', 'upload_cert_sha256', 'play'};

/// Settings allowed in each `dev.<target>:` section (`guard_component`: Android only).
const devKeys = {'flavor', 'entrypoint', 'args', 'guard_component'};

/// Like [loadConfig], but null when there is no release.yaml (an invalid one
/// still throws).
AppConfig? findConfig([String? start]) {
  var dir = Directory(start ?? Directory.current.path).absolute;
  while (true) {
    if (File(p.join(dir.path, configFileName)).existsSync()) return loadConfig(dir.path);
    final parent = dir.parent;
    if (parent.path == dir.path) return null;
    dir = parent;
  }
}

/// Finds release.yaml in [start] or a parent folder and loads it.
AppConfig loadConfig([String? start]) {
  var dir = Directory(start ?? Directory.current.path).absolute;
  while (true) {
    final file = File(p.join(dir.path, configFileName));
    if (file.existsSync()) return parseConfig(file.readAsStringSync(), root: dir.path);
    final parent = dir.parent;
    if (parent.path == dir.path) {
      throw FrkException('no $configFileName found here or in a parent folder. In the app repository run '
          '`frk init` to create one (guide: ${guidePart(3)}).');
    }
    dir = parent;
  }
}

AppConfig parseConfig(String text, {required String root}) {
  final Object? doc;
  try {
    doc = loadYaml(text);
  } on YamlException catch (e) {
    throw FrkException('$configFileName is not valid YAML: ${e.message}');
  }
  final top = _map(doc, configFileName);
  _onlyKeys(top, configFileName, topLevelKeys);

  final app = _string(top, 'app', configFileName, required: true)!;
  if (!RegExp(r'^[a-z0-9][a-z0-9-]*$').hasMatch(app)) {
    throw FrkException("$configFileName: app '$app' must be lower-case letters, digits and '-'.");
  }
  final changelogName = _string(top, 'changelog', configFileName) ?? 'optional';
  final changelog = ChangelogPolicy.values.firstWhere((c) => c.name == changelogName,
      orElse: () => throw FrkException("$configFileName: changelog must be 'required' or 'optional'."));
  final checks = _stringList(top, 'checks', configFileName) ?? ['analyze', 'test'];
  for (final c in checks) {
    if (c != 'analyze' && c != 'test') {
      throw FrkException("$configFileName: checks may only contain 'analyze' and 'test' (got '$c').");
    }
  }
  final targetNames = _stringList(top, 'targets', configFileName);
  if (targetNames == null || targetNames.isEmpty) {
    throw FrkException('$configFileName: list the targets this app ships, e.g. targets: [android, web].');
  }
  final targets = targetNames.map(parseTarget).toSet().toList()..sort((a, b) => a.index.compareTo(b.index));

  final release = <Target, BuildOptions>{};

  final appStore = <Target, AppStoreConfig>{};
  final pre = <Target, List<String>>{};
  AndroidConfig? android;
  for (final t in Target.values) {
    if (!top.containsKey(t.name)) continue;
    if (!targets.contains(t)) {
      throw FrkException('$configFileName has a ${t.name}: section but ${t.name} is not in targets.');
    }
    final where = '$configFileName ${t.name}';
    final section = _map(top[t.name], where);
    final allowed = {
      ...targetKeys,
      if (t == Target.android) ...androidKeys,
      if (t == Target.ios || t == Target.macos) ...appleKeys,
    };
    _onlyKeys(section, where, allowed);
    final options = BuildOptions(
      flavor: _string(section, 'flavor', where),
      entrypoint: _string(section, 'entrypoint', where),
      args: _stringList(section, 'build_args', where) ?? const [],
    );
    release[t] = options;
    if (section['app_store'] != null) {
      final asWhere = '$where.app_store';
      final asSection = _map(section['app_store'], asWhere);
      _onlyKeys(asSection, asWhere, appStoreKeys);
      final team = _string(asSection, 'team', asWhere);
      if (team != null && !RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]*$').hasMatch(team)) {
        throw FrkException("$asWhere: team '$team' must be letters, digits, '.', '_' or '-'.");
      }
      final bundleId = _string(asSection, 'bundle_id', asWhere);
      if (bundleId != null && !RegExp(r'^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$').hasMatch(bundleId)) {
        throw FrkException("$asWhere: bundle_id '$bundleId' is not a bundle ID such as com.example.app.");
      }
      appStore[t] = AppStoreConfig(team: team, bundleId: bundleId);
    }
    final preCommand = _stringList(section, 'pre', where);
    if (preCommand != null && preCommand.isNotEmpty) pre[t] = preCommand;
    if (t == Target.android) {
      final artifacts = _stringList(section, 'release_artifacts', where) ?? ['aab'];
      if (artifacts.isEmpty || artifacts.any((a) => a != 'aab' && a != 'apk')) {
        throw FrkException("$where: release_artifacts may contain 'aab' and 'apk'.");
      }
      final cert = _string(section, 'upload_cert_sha256', where);
      PlayConfig? play;
      if (section['play'] != null) {
        final playWhere = '$where.play';
        final playSection = _map(section['play'], playWhere);
        _onlyKeys(playSection, playWhere, playKeys);
        final team = _string(playSection, 'team', playWhere, required: true)!;
        if (!RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]*$').hasMatch(team)) {
          throw FrkException("$playWhere: team '$team' must be letters, digits, '.', '_' or '-'.");
        }
        final sa = _string(playSection, 'service_account', playWhere);
        if (sa != null && (sa.contains('/') || sa.contains(r'\') || !sa.endsWith('.json'))) {
          throw FrkException('$playWhere: service_account is a .json file name in the frk store, not a path.');
        }
        play = PlayConfig(team: team, serviceAccount: sa);
      }
      android = AndroidConfig(
        applicationId: _string(section, 'application_id', where, required: true)!,
        release: options,
        releaseArtifacts: artifacts,
        secrets: _string(section, 'secrets', where) ?? app,
        uploadCertSha256: cert == null ? null : normaliseFingerprint(cert),
        play: play,
      );
    }
  }
  if (targets.contains(Target.android) && android == null) {
    throw FrkException(
        '$configFileName: android is a target, so add an android: section with at least application_id.');
  }

  final dev = <Target, DevOptions>{};
  if (top['dev'] != null) {
    final devSection = _map(top['dev'], '$configFileName dev');
    for (final entry in devSection.entries) {
      final t = parseTarget('${entry.key}');
      final where = '$configFileName dev.${t.name}';
      final section = _map(entry.value, where);
      _onlyKeys(section, where, {...devKeys}..removeWhere((k) => k == 'guard_component' && t != Target.android));
      dev[t] = DevOptions(
        flavor: _string(section, 'flavor', where),
        entrypoint: _string(section, 'entrypoint', where),
        args: _stringList(section, 'args', where) ?? const [],
        guardComponent: _string(section, 'guard_component', where),
      );
    }
  }

  return AppConfig(
    root: root,
    app: app,
    branch: _string(top, 'branch', configFileName) ?? 'main',
    changelog: changelog,
    checks: checks,
    targets: targets,
    android: android,
    release: release,
    dev: dev,
    pre: pre,
    appStore: appStore,
  );
}

/// `AB:cd:...` or `abcd...` -> `ABCD...`.
String normaliseFingerprint(String value) => value.replaceAll(RegExp(r'[^0-9A-Fa-f]'), '').toUpperCase();

YamlMap _map(Object? value, String where) {
  if (value is YamlMap) return value;
  throw FrkException('$where must be a mapping (key: value lines).');
}

void _onlyKeys(YamlMap map, String where, Set<String> allowed) {
  for (final key in map.keys) {
    if (!allowed.contains('$key')) {
      throw FrkException("$where: unknown setting '$key'. Allowed: ${allowed.join(', ')}.");
    }
  }
}

String? _string(YamlMap map, String key, String where, {bool required = false}) {
  final value = map[key];
  if (value == null) {
    if (required) throw FrkException('$where: $key is required.');
    return null;
  }
  if (value is YamlMap || value is YamlList) throw FrkException('$where: $key must be text.');
  final text = '$value'.trim();
  if (text.isEmpty && required) throw FrkException('$where: $key is required.');
  return text.isEmpty ? null : text;
}

List<String>? _stringList(YamlMap map, String key, String where) {
  final value = map[key];
  if (value == null) return null;
  if (value is! YamlList) throw FrkException('$where: $key must be a list, e.g. [a, b].');
  return value.map((e) => '$e').toList();
}
