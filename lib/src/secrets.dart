import 'dart:io';

import 'package:path/path.dart' as p;

import 'links.dart';
import 'shell.dart';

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

/// Android signing settings from `~/.config/flutter-release/<app>/android-signing.env`.
class AndroidSigning {
  AndroidSigning({
    required this.file,
    required this.keystore,
    required this.storePassword,
    required this.keyAlias,
    required this.keyPassword,
  });

  final String file;
  final String keystore;
  final String storePassword;
  final String keyAlias;
  final String keyPassword;

  static const keys = {
    'ANDROID_KEYSTORE',
    'ANDROID_STORE_PASSWORD',
    'ANDROID_KEY_ALIAS',
    'ANDROID_KEY_PASSWORD',
  };

  static String pathFor(String secretsName) => p.join(secretsRoot(), secretsName, 'android-signing.env');

  /// Loads and validates the file. Does not check permissions (see doctor).
  static AndroidSigning load(String secretsName, {required String repoRoot}) {
    final file = pathFor(secretsName);
    if (!File(file).existsSync()) {
      throw FrkException('$file not found. Run `frk keys init android` for a new key, or create it '
          'for an existing key (${guidePart(3)}).');
    }
    if (!isPrivate(file)) {
      throw FrkException(
          '$file can be read by other users (mode ${octal(permissionBits(file)!)}). Run: frk doctor --fix');
    }
    final values = parseEnvFile(File(file).readAsStringSync(), name: file, allowed: keys);
    for (final key in keys) {
      if ((values[key] ?? '').isEmpty) throw FrkException('$file is missing $key.');
    }
    var keystore = expandHome(values['ANDROID_KEYSTORE']!);
    if (!p.isAbsolute(keystore)) {
      throw FrkException('$file: ANDROID_KEYSTORE must be an absolute path (or start with ~/).');
    }
    keystore = p.normalize(keystore);
    if (!File(keystore).existsSync()) throw FrkException('keystore not found: $keystore');
    if (p.isWithin(p.normalize(p.absolute(repoRoot)), keystore)) {
      throw FrkException('the keystore $keystore is inside the repository. Keep it in ~/.android-keys/<app>/.');
    }
    return AndroidSigning(
      file: file,
      keystore: keystore,
      storePassword: values['ANDROID_STORE_PASSWORD']!,
      keyAlias: values['ANDROID_KEY_ALIAS']!,
      keyPassword: values['ANDROID_KEY_PASSWORD']!,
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
