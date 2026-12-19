import 'dart:io';

import 'package:path/path.dart' as p;

import 'links.dart';
import 'secret_store.dart';
import 'shell.dart';
import 'store.dart';

/// Root for per-app secrets. `FRK_CONFIG_HOME` overrides it (used by tests).
String secretsRoot() {
  final override = Platform.environment['FRK_CONFIG_HOME'];
  if (override != null && override.isNotEmpty) return override;
  return p.join(homeDir(), '.config', 'flutter-release');
}

String homeDir() => Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? Directory.current.path;

String expandHome(String path) {
  if (path == '~') return homeDir();
  if (path.startsWith('~/')) return p.join(homeDir(), path.substring(2));
  return path;
}

/// Parses `KEY=value` lines without executing anything. The value is taken
/// verbatim after the first `=`, so passwords may contain spaces, `=` or `#`.
/// Blank lines and lines starting with `#` are skipped; `export ` is allowed.
Map<String, String> parseEnvFile(String text, {required String name, Set<String>? allowed}) {
  final values = <String, String>{};
  final lines = text.split('\n');
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i].endsWith('\r') ? lines[i].substring(0, lines[i].length - 1) : lines[i];
    if (RegExp(r'^\s*(#|$)').hasMatch(line)) continue;
    final eq = line.indexOf('=');
    if (eq < 0) throw FrkException('$name line ${i + 1} is not KEY=value.');
    var key = line.substring(0, eq).trim();
    if (key.startsWith('export ')) key = key.substring(7).trim();
    if (allowed != null && !allowed.contains(key)) {
      throw FrkException("$name line ${i + 1} has unknown setting '$key'. Allowed: ${allowed.join(', ')}.");
    }
    values[key] = line.substring(eq + 1);
  }
  return values;
}

/// The permission bits of [path] (e.g. 0x180 for 600), or null on Windows / missing.
int? permissionBits(String path) {
  if (Platform.isWindows) return null;
  final stat = FileStat.statSync(path);
  if (stat.type == FileSystemEntityType.notFound) return null;
  return stat.mode & 0x1FF;
}

String octal(int bits) => bits.toRadixString(8).padLeft(3, '0');

/// True when group and others have no access at all.
bool isPrivate(String path) {
  final bits = permissionBits(path);
  return bits == null || (bits & 0x3F) == 0;
}

/// chmod 700 for folders, 600 for files.
void makePrivate(String path) {
  if (Platform.isWindows) return;
  final isDir = FileSystemEntity.isDirectorySync(path);
  captureOrThrow('chmod', [isDir ? '700' : '600', path], what: 'could not chmod $path');
}

/// Creates [dir] (and parents under the home folder) as 700.
void ensurePrivateDir(String dir) {
  Directory(dir).createSync(recursive: true);
  makePrivate(dir);
}

/// Where this app's Android signing settings come from.
enum SigningSourceKind {
  /// `<frk store>/apps/<app>/android/signing.env`.
  store,

  /// `~/.config/flutter-release/<app>/android-signing.env` (frk 0.2 and
  /// earlier; `FRK_CONFIG_HOME` moves it).
  legacy,

  /// `FRK_ANDROID_*` environment variables, for CI.
  environment,
}

/// Android signing settings: a private settings file in the frk store (or the
/// older location), or `FRK_ANDROID_*` environment variables on CI.
///
/// A password may be given directly (`ANDROID_STORE_PASSWORD=...`) or as a
/// reference to a secret store (`ANDROID_STORE_PASSWORD_REF=keychain:...`).
class AndroidSigning {
  AndroidSigning({
    required this.file,
    required this.keystore,
    required this.storePassword,
    required this.keyAlias,
    required this.keyPassword,
    this.source = SigningSourceKind.store,
  });

  /// The settings file, or a description such as `FRK_ANDROID_* environment variables`.
  final String file;
  final String keystore;
  final String storePassword;
  final String keyAlias;
  final String keyPassword;
  final SigningSourceKind source;

  static const keys = {
    'ANDROID_KEYSTORE',
    'ANDROID_STORE_PASSWORD',
    'ANDROID_KEY_ALIAS',
    'ANDROID_KEY_PASSWORD',
  };

  static const _refKeys = {'ANDROID_STORE_PASSWORD_REF', 'ANDROID_KEY_PASSWORD_REF'};

  /// The environment variables CI sets instead of a settings file. The same
  /// names reach the Gradle snippet.
  static const environmentKeys = {
    'FRK_ANDROID_KEYSTORE',
    'FRK_ANDROID_STORE_PASSWORD',
    'FRK_ANDROID_KEY_ALIAS',
    'FRK_ANDROID_KEY_PASSWORD',
  };

  /// The settings file in the frk store (where new keys go).
  static String pathFor(String secretsName) => p.join(FrkStore.androidDir(secretsName), 'signing.env');

  /// The settings file used by frk 0.2 and earlier.
  static String legacyPathFor(String secretsName) => p.join(FrkStore.legacyRoot, secretsName, 'android-signing.env');

  /// The settings file frk reads: the store's, else the legacy one when only
  /// that exists. Null when neither exists.
  static ({String path, SigningSourceKind kind})? locateFile(String secretsName) {
    final current = pathFor(secretsName);
    if (File(current).existsSync()) return (path: current, kind: SigningSourceKind.store);
    final legacy = legacyPathFor(secretsName);
    if (File(legacy).existsSync()) return (path: legacy, kind: SigningSourceKind.legacy);
    return null;
  }

  /// True when CI provides the signing settings as environment variables.
  static bool get environmentProvided => (Platform.environment['FRK_ANDROID_KEYSTORE'] ?? '').isNotEmpty;

  /// Loads and validates the settings. Does not check permissions of folders
  /// (see doctor).
  ///
  /// When [repoRoot] is given, a keystore inside it is refused. With [hint],
  /// settings found in the frk 0.2 location print a one-line reminder to run
  /// `frk migrate`.
  static AndroidSigning load(String secretsName,
      {String? repoRoot, bool hint = true, SecretStore store = const SecretStore()}) {
    final located = locateFile(secretsName);
    if (hint && located?.kind == SigningSourceKind.legacy) {
      warn('signing settings are in the old frk 0.2 location (${located!.path}). '
          'Run `frk migrate` to copy them into the frk store.');
    }
    final Map<String, String> values;
    final String file;
    final SigningSourceKind kind;
    if (located != null) {
      file = located.path;
      kind = located.kind;
      if (!isPrivate(file)) {
        throw FrkException(
            '$file can be read by other users (mode ${octal(permissionBits(file)!)}). Run: frk doctor --fix');
      }
      final raw = parseEnvFile(File(file).readAsStringSync(), name: file, allowed: {...keys, ..._refKeys});
      values = {...raw};
      for (final key in ['ANDROID_STORE_PASSWORD', 'ANDROID_KEY_PASSWORD']) {
        final ref = raw['${key}_REF'];
        if (ref == null || ref.isEmpty) continue;
        if ((raw[key] ?? '').isNotEmpty) throw FrkException('$file sets both $key and ${key}_REF; keep one.');
        values[key] = store.read(SecretRef.parse(ref));
      }
    } else if (environmentProvided) {
      file = 'FRK_ANDROID_* environment variables';
      kind = SigningSourceKind.environment;
      values = {for (final key in keys) key: Platform.environment['FRK_$key'] ?? ''};
    } else {
      throw FrkException('${pathFor(secretsName)} not found. Run `frk keys init android` for a new key, or '
          'create it for an existing key (${guidePart(3)}). On CI, set ${environmentKeys.join(', ')} instead.');
    }
    for (final key in keys) {
      if ((values[key] ?? '').isEmpty) {
        throw FrkException('$file is missing ${kind == SigningSourceKind.environment ? 'FRK_$key' : key}.');
      }
    }
    var keystore = expandHome(values['ANDROID_KEYSTORE']!);
    if (!p.isAbsolute(keystore)) {
      throw FrkException('$file: ANDROID_KEYSTORE must be an absolute path (or start with ~/).');
    }
    keystore = p.normalize(keystore);
    if (!File(keystore).existsSync()) throw FrkException('keystore not found: $keystore');
    if (repoRoot != null && p.isWithin(p.normalize(p.absolute(repoRoot)), keystore)) {
      throw FrkException(
          'the keystore $keystore is inside the repository. Keep it in ${FrkStore.androidDir('<app>')}/.');
    }
    return AndroidSigning(
      file: file,
      keystore: keystore,
      storePassword: values['ANDROID_STORE_PASSWORD']!,
      keyAlias: values['ANDROID_KEY_ALIAS']!,
      keyPassword: values['ANDROID_KEY_PASSWORD']!,
      source: kind,
    );
  }

  /// Variables read by the frk Gradle snippet (`frk init` prints it).
  Map<String, String> get gradleEnvironment => {
        'FRK_RELEASE_SIGNING': '1',
        'FRK_ANDROID_KEYSTORE': keystore,
        'FRK_ANDROID_STORE_PASSWORD': storePassword,
        'FRK_ANDROID_KEY_ALIAS': keyAlias,
        'FRK_ANDROID_KEY_PASSWORD': keyPassword,
      };
}
