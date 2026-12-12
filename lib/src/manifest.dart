import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'host.dart';
import 'links.dart';
import 'shell.dart';
import 'targets.dart';

/// File name of the machine-readable release manifest in `dist/vX.Y.Z/`.
const manifestFileName = 'release-manifest.json';

/// Current manifest schema version. Bump only for incompatible changes;
/// adding fields is compatible.
const manifestSchemaVersion = 1;

/// The JSON manifest written next to `SHA256SUMS` and `release-record.txt`.
///
/// It holds no secrets, no absolute paths and no host name, so it can be
/// published with the artefacts.
Map<String, Object?> buildManifest({
  required String app,
  required String version,
  required int build,
  required String tag,
  required String commit,
  required String flutterVersion,
  required List<Artifact> artifacts,
  required DateTime createdAt,
}) =>
    {
      'schemaVersion': manifestSchemaVersion,
      'tool': {'name': 'frk', 'version': packageVersion},
      'app': app,
      'version': version,
      'build': build,
      'tag': tag,
      'commit': commit,
      'createdAt': createdAt.toUtc().toIso8601String(),
      'host': {'os': hostName()},
      'flutter': flutterVersion,
      'targets': [
        for (final t in {for (final a in artifacts) a.target.name}) t
      ],
      'artifacts': [
        for (final a in artifacts)
          {
            'file': a.name,
            'target': a.target.name,
            'size': a.size,
            'sha256': a.sha256,
            if (a.signer != null) 'signer': {'subject': a.signer!.owner, 'sha256': a.signer!.prettySha256},
            if (a.applicationId != null) 'applicationId': a.applicationId,
          },
      ],
    };

/// A manifest read back from disk (see [buildManifest]).
class Manifest {
  Manifest(this.data);
  final Map<String, Object?> data;

  String get app => data['app'] as String;
  String get version => data['version'] as String;
  int get build => data['build'] as int;
  String? get tag => data['tag'] as String?;

  List<Map<String, Object?>> get artifacts => (data['artifacts'] as List).cast<Map<String, Object?>>();

  static Manifest? read(String dist) {
    final file = File(p.join(dist, manifestFileName));
    if (!file.existsSync()) return null;
    try {
      final data = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
      final schema = data['schemaVersion'];
      if (schema is! int || schema > manifestSchemaVersion) {
        throw FrkException('${file.path} has schemaVersion $schema; this frk understands up to '
            '$manifestSchemaVersion. Update frk.');
      }
      return Manifest(data);
    } on FormatException catch (e) {
      throw FrkException('${file.path} is not valid JSON: ${e.message}');
    } on TypeError {
      throw FrkException('${file.path} is not a frk release manifest.');
    }
  }
}

/// Reads `SHA256SUMS` (`<hex>  <name>` lines) into name → hash.
Map<String, String> readSha256Sums(String path) {
  final sums = <String, String>{};
  for (final line in File(path).readAsLinesSync()) {
    final m = RegExp(r'^([0-9a-fA-F]{64}) [ *](.+)$').firstMatch(line.trim());
    if (m != null) sums[m[2]!] = m[1]!.toLowerCase();
  }
  return sums;
}
