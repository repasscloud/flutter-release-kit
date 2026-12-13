import 'dart:io';

import 'package:path/path.dart' as p;

import 'shell.dart';

/// The `flutter` executable to use for the project at or above [start]
/// (default: the current folder).
///
/// In order:
/// 1. `FRK_FLUTTER`, when set (an explicit choice always wins);
/// 2. the project's FVM-pinned SDK, `.fvm/flutter_sdk/bin/flutter`, when the
///    project has an `.fvmrc` (or the older `.fvm/fvm_config.json`);
/// 3. `flutter` from PATH.
///
/// A project that pins a version with FVM but hasn't installed it is an error,
/// rather than silently building with a different Flutter.
String flutterExecutable([String? start, Map<String, String>? environment]) {
  final override = (environment ?? Platform.environment)['FRK_FLUTTER'];
  if (override != null && override.isNotEmpty) return override;
  final pinned = fvmProject(start);
  if (pinned == null) return 'flutter';
  final bin = p.join(pinned, '.fvm', 'flutter_sdk', 'bin', Platform.isWindows ? 'flutter.bat' : 'flutter');
  if (File(bin).existsSync()) return bin;
  throw FrkException('this project pins its Flutter version with FVM ($pinned), but '
      '.fvm/flutter_sdk is not installed. Run `fvm install` in the project, or set FRK_FLUTTER '
      'to the flutter executable to use.');
}

/// The folder at or above [start] that has an FVM configuration, or null.
String? fvmProject([String? start]) {
  var dir = Directory(start ?? Directory.current.path).absolute;
  while (true) {
    if (File(p.join(dir.path, '.fvmrc')).existsSync() ||
        File(p.join(dir.path, '.fvm', 'fvm_config.json')).existsSync()) {
      return dir.path;
    }
    final parent = dir.parent;
    if (parent.path == dir.path) return null;
    dir = parent;
  }
}
