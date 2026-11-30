import 'package:pub_semver/pub_semver.dart';

import 'shell.dart';

final _releaseTag = RegExp(r'^v(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$');

// version: 1.2.3+45   # optional comment
final _pubspecVersionLine = RegExp(
  r'^(version:[ \t]*)(\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?)(?:\+(\d+))?([ \t]*(?:#.*)?)$',
  multiLine: true,
);

/// The `version:` line of pubspec.yaml: `name+build`.
class PubspecVersion {
  PubspecVersion(this.name, this.build);
  final Version name;

  /// The build number after `+`; 0 when the line has none.
  final int build;

  @override
  String toString() => '$name+$build';
}

/// Parses `vX.Y.Z` (exactly; no pre-release, no build, no leading zeros).
Version parseReleaseTag(String tag) {
  final match = _releaseTag.firstMatch(tag.trim());
  if (match == null) {
    throw FrkException(
        "'$tag' is not a release version. Use the form vX.Y.Z, for example v1.4.0.");
  }
  return Version(int.parse(match[1]!), int.parse(match[2]!), int.parse(match[3]!));
}

bool isReleaseTag(String tag) => _releaseTag.hasMatch(tag);

/// Highest `vX.Y.Z` among [tags], ignoring anything else; null when none.
Version? highestReleaseTag(Iterable<String> tags) {
  Version? best;
  for (final tag in tags.where(isReleaseTag)) {
    final v = parseReleaseTag(tag);
    if (best == null || v > best) best = v;
  }
  return best;
}

PubspecVersion readPubspecVersion(String pubspec) {
  final matches = _pubspecVersionLine.allMatches(pubspec).toList();
  if (matches.length != 1) {
    throw FrkException(
        'pubspec.yaml needs exactly one top-level line like `version: 1.0.0+1` (found ${matches.length}).');
  }
  final m = matches.single;
  return PubspecVersion(Version.parse(m[2]!), m[3] == null ? 0 : int.parse(m[3]!));
}

/// Returns [pubspec] with only the version line changed (comments kept).
String writePubspecVersion(String pubspec, Version name, int build) {
  readPubspecVersion(pubspec); // validates there is exactly one line
  return pubspec.replaceFirstMapped(
      _pubspecVersionLine, (m) => '${m[1]}$name+$build${m[4] ?? ''}');
}

/// Why [requested] can't be released, or null when it can.
///
/// With tags, the new version must be strictly higher than the highest tag.
/// Without any tags (first release), it must be at least the pubspec version,
/// so an app that has never been tagged can release the version it already says.
String? releaseVersionProblem(Version requested,
    {required Version? lastTag, required Version pubspec}) {
  if (lastTag != null) {
    if (requested <= lastTag) {
      return 'v$requested is not higher than the last release v$lastTag. '
          'Pick a higher version, e.g. v${lastTag.nextPatch} or v${lastTag.nextMinor}.';
    }
    return null;
  }
  if (requested < pubspec) {
    return 'v$requested is lower than the version already in pubspec.yaml ($pubspec).';
  }
  return null;
}
