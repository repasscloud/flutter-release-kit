import 'dart:io';

import 'package:path/path.dart' as p;

import 'git.dart';
import 'shell.dart';
import 'version.dart';

/// Stops two `frk release` runs in the same repository at once.
///
/// The lock is a file in `.dart_tool/frk/` (git-ignored in Flutter projects)
/// holding the owner's process ID. It is created exclusively, removed when the
/// release ends, and treated as stale when that process is no longer running.
class ReleaseLock {
  ReleaseLock._(this._file);
  final File _file;

  static String pathFor(String root) => p.join(root, '.dart_tool', 'frk', 'release.lock');

  static ReleaseLock acquire(String root) {
    final file = File(pathFor(root));
    file.parent.createSync(recursive: true);
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        file.createSync(exclusive: true);
        file.writeAsStringSync('$pid ${DateTime.now().toUtc().toIso8601String()}\n');
        return ReleaseLock._(file);
      } on FileSystemException {
        final owner = _ownerPid(file);
        if (owner != null && !_isRunning(owner)) {
          file.deleteSync();
          continue; // stale: the process that made it has gone
        }
        throw FrkException('another frk release is running in this repository'
            '${owner == null ? '' : ' (process $owner)'}. If it is not, delete ${file.path}');
      }
    }
    throw FrkException('could not create ${file.path}');
  }

  void release() {
    if (_file.existsSync()) _file.deleteSync();
  }

  static int? _ownerPid(File file) {
    try {
      return int.tryParse(file.readAsStringSync().split(' ').first.trim());
    } on FileSystemException {
      return null;
    }
  }

  static bool _isRunning(int owner) {
    if (Platform.isWindows) {
      final r = capture('tasklist', ['/FI', 'PID eq $owner', '/NH']);
      return r.exitCode != 0 || '${r.stdout}'.contains(' $owner ');
    }
    return capture('kill', ['-0', '$owner']).exitCode == 0;
  }
}

final _releaseSubject = RegExp(r'^release (v\d+\.\d+\.\d+)$');

/// The tag of an interrupted release, or null.
///
/// `frk release` commits `release vX.Y.Z` and tags it only after every
/// artefact is built and verified. A HEAD commit with that subject but no tag
/// therefore means a release stopped part-way (for example the machine shut
/// down) before it could undo its own commit.
String? interruptedRelease(Git git) {
  final m = _releaseSubject.firstMatch(git.headSubject);
  if (m == null) return null;
  final tag = m[1]!;
  if (!isReleaseTag(tag) || git.tagsAtHead().contains(tag) || git.tagExists(tag)) return null;
  return tag;
}
