import 'shell.dart';

class Git {
  Git(this.root);
  final String root;

  String _git(List<String> args, {required String what}) =>
      captureOrThrow('git', args, what: what, workingDirectory: root);

  bool get isRepo => capture('git', ['rev-parse', '--git-dir'], workingDirectory: root).exitCode == 0;

  String get head => _git(['rev-parse', 'HEAD'], what: 'could not read HEAD').trim();

  String get branch => _git(['branch', '--show-current'], what: 'could not read the branch').trim();

  /// Tracked files with uncommitted changes (staged or not).
  List<String> changedTrackedFiles() =>
      _git(['status', '--porcelain', '--untracked-files=no'], what: 'git status failed')
          .split('\n')
          .where((l) => l.trim().isNotEmpty)
          .map((l) => l.substring(3).trim())
          .toList();

  /// Untracked files that are not ignored, relative to [root].
  List<String> untrackedFiles() => _git(['ls-files', '--others', '--exclude-standard'], what: 'git ls-files failed')
      .split('\n')
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty)
      .toList();

  /// The subject line of the HEAD commit.
  String get headSubject => _git(['log', '-1', '--format=%s'], what: 'could not read the last commit').trim();

  /// Tags that point at HEAD.
  List<String> tagsAtHead() => _git(['tag', '--points-at', 'HEAD'], what: 'could not list tags')
      .split('\n')
      .map((t) => t.trim())
      .where((t) => t.isNotEmpty)
      .toList();

  /// True when the only uncommitted change in [file] is its `version:` line
  /// (what `frk build` leaves behind).
  bool onlyVersionLineChanged(String file) {
    final diff = _git(['diff', 'HEAD', '-U0', '--', file], what: 'git diff failed');
    final changed = diff
        .split('\n')
        .where((l) => (l.startsWith('+') || l.startsWith('-')) && !l.startsWith('+++') && !l.startsWith('---'));
    return changed.isNotEmpty && changed.every((l) => l.substring(1).startsWith('version:'));
  }

  bool hasRemote(String name) => capture('git', ['remote', 'get-url', name], workingDirectory: root).exitCode == 0;

  void fetchTags(String remote) =>
      _git(['fetch', '--tags', '--quiet', remote], what: 'git fetch --tags $remote failed');

  List<String> tags() => _git(['tag', '--list', 'v*'], what: 'could not list tags')
      .split('\n')
      .map((t) => t.trim())
      .where((t) => t.isNotEmpty)
      .toList();

  bool tagExists(String tag) =>
      capture('git', ['rev-parse', '-q', '--verify', 'refs/tags/$tag'], workingDirectory: root).exitCode == 0;

  bool isTracked(String path) =>
      capture('git', ['ls-files', '--error-unmatch', path], workingDirectory: root).exitCode == 0;

  bool isIgnored(String path) => capture('git', ['check-ignore', '-q', path], workingDirectory: root).exitCode == 0;

  /// Stages and commits [file]. If the commit is refused (for example by a
  /// pre-commit hook), the index entry for [file] is put back as it was, so
  /// nothing is left staged.
  void commitFile(String file, String message) {
    final before = _indexEntry(file);
    _git(['add', '--', file], what: 'git add failed');
    try {
      _git(['commit', '-q', '-m', message, '--', file], what: 'git commit failed');
    } catch (_) {
      if (before == null) {
        _git(['rm', '-q', '--cached', '--', file], what: 'git rm --cached failed');
      } else {
        _git(['update-index', '--cacheinfo', '${before.mode},${before.sha},$file'], what: 'git update-index failed');
      }
      rethrow;
    }
  }

  /// The index entry (mode and blob) for [file], or null if it isn't tracked.
  ({String mode, String sha})? _indexEntry(String file) {
    final line = _git(['ls-files', '-s', '--', file], what: 'git ls-files failed').trim();
    if (line.isEmpty) return null;
    final parts = line.split(RegExp(r'\s+'));
    return (mode: parts[0], sha: parts[1]);
  }

  void annotatedTag(String tag, String message) => _git(['tag', '-a', tag, '-m', message], what: 'git tag failed');

  /// Undoes the last commit, restoring files it changed (tree must be clean).
  void undoLastCommit() => _git(['reset', '-q', '--keep', 'HEAD~1'], what: 'git reset failed');

  void restoreFile(String file) => _git(['checkout', 'HEAD', '--', file], what: 'git checkout failed');
}
