import 'dart:io';

import 'package:path/path.dart' as p;

import 'git.dart';
import 'shell.dart';
import 'version.dart';

/// Stops two `frk release` runs in the same repository at once.
///
/// The lock is an operating-system file lock on `.dart_tool/frk/release.lock`
/// (git-ignored in Flutter projects), held for the whole release. The system
/// drops it when the process exits for any reason, including a crash or
/// `kill -9`, so a lock is never stale and there is nothing to take over:
/// two contenders can never both believe they hold it. The file only records
/// the owner's process ID for the error message, and stays in place.
class ReleaseLock {
  ReleaseLock._(this._handle);
  final RandomAccessFile _handle;

  static String pathFor(String root) => p.join(root, '.dart_tool', 'frk', 'release.lock');

  static ReleaseLock acquire(String root) {
    final file = File(pathFor(root));
    file.parent.createSync(recursive: true);
    // Append mode: opening must not truncate the record of a running owner.
    final handle = file.openSync(mode: FileMode.append);
    try {
      handle.lockSync(FileLock.exclusive);
    } on FileSystemException {
      handle.closeSync();
      final owner = _ownerPid(file);
      throw FrkException('another frk release is running in this repository'
          '${owner == null ? '' : ' (process $owner)'}. Wait for it to finish.');
    }
    handle
      ..truncateSync(0)
      ..setPositionSync(0)
      ..writeStringSync('$pid ${DateTime.now().toUtc().toIso8601String()}\n')
      ..flushSync();
    return ReleaseLock._(handle);
  }

  /// Releases the lock. The file is emptied but not deleted: deleting it could
  /// let one waiting process lock the old file while another creates a new
  /// one.
  void release() {
    try {
      _handle
        ..truncateSync(0)
        ..unlockSync();
    } finally {
      _handle.closeSync();
    }
  }

  static int? _ownerPid(File file) {
    try {
      return int.tryParse(file.readAsStringSync().split(' ').first.trim());
    } on FileSystemException {
      return null; // Windows doesn't let other processes read a locked file.
    }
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
