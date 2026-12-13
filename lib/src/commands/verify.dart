import 'dart:io';

import 'package:path/path.dart' as p;

import '../android_tools.dart';
import '../config.dart';
import '../git.dart';
import '../manifest.dart';
import '../report.dart';
import '../shell.dart';
import '../targets.dart';
import '../version.dart';

/// `frk verify [vX.Y.Z]`: checks `dist/vX.Y.Z/` before it is uploaded.
///
/// Every file listed in `SHA256SUMS` must exist with that hash; no artefact
/// may be missing from it; the manifest (when present) must agree; and each
/// Android artefact must be release-signed by the expected key for the right
/// application ID. Needs no passwords. Returns the exit code.
int verify(AppConfig cfg, {String? versionArg}) {
  final String tag;
  if (versionArg != null) {
    tag = 'v${parseReleaseTag(versionArg.startsWith('v') ? versionArg : 'v$versionArg')}';
  } else {
    final last = Git(cfg.root).isRepo ? highestReleaseTag(Git(cfg.root).tags()) : null;
    if (last == null) throw FrkException('no release tag found; say which release to check: frk verify vX.Y.Z');
    tag = 'v$last';
  }
  final dist = p.join(cfg.root, 'dist', tag);
  if (!Directory(dist).existsSync()) throw FrkException('dist/$tag/ does not exist.');

  final r = Report();
  r.section('Checksums (dist/$tag/SHA256SUMS)');
  final sumsFile = p.join(dist, 'SHA256SUMS');
  if (!File(sumsFile).existsSync()) {
    r.bad('SHA256SUMS is missing');
    r.summary();
    return r.exitCode;
  }
  final sums = readSha256Sums(sumsFile);
  if (sums.isEmpty) r.bad('SHA256SUMS lists no files');
  for (final entry in sums.entries) {
    final file = File(p.join(dist, entry.key));
    if (!file.existsSync()) {
      r.bad('${entry.key} is listed but missing');
    } else if (sha256Of(file.path) != entry.value) {
      r.bad('${entry.key} does not match its checksum (changed or damaged)');
    } else {
      r.ok(entry.key);
    }
  }
  const records = {'SHA256SUMS', 'release-record.txt', manifestFileName};
  for (final f in Directory(dist).listSync().whereType<File>()) {
    final name = p.basename(f.path);
    if (!records.contains(name) && !sums.containsKey(name)) r.bad('$name is not listed in SHA256SUMS');
  }

  final manifest = Manifest.read(dist);
  if (manifest != null) {
    r.section('Manifest ($manifestFileName)');
    if (manifest.app != cfg.app) r.bad("manifest is for '${manifest.app}', not '${cfg.app}'");
    // A folder copied from another release must not pass as this one.
    if (manifest.tag != tag || manifest.version != tag.substring(1)) {
      r.bad('manifest is for release ${manifest.tag ?? 'v${manifest.version}'}, not $tag '
          '(was another release copied into dist/$tag/?)');
    } else {
      r.ok('manifest is for $tag (build ${manifest.build})');
    }
    for (final a in manifest.artifacts) {
      final name = a['file'] as String;
      final file = File(p.join(dist, name));
      if (sums[name] != a['sha256']) {
        r.bad('$name: the manifest and SHA256SUMS disagree');
      } else if (file.existsSync() && file.lengthSync() != a['size']) {
        r.bad('$name: size differs from the manifest');
      } else {
        r.ok('$name agrees with the manifest');
      }
    }
  }

  final android = cfg.android;
  final androidFiles = sums.keys.where((n) => n.endsWith('.aab') || n.endsWith('.apk')).toList();
  if (androidFiles.isNotEmpty) {
    r.section('Android signing');
    if (android == null) {
      r.bad('release.yaml has no android section to check against');
    } else {
      final expected = android.uploadCertSha256;
      for (final name in androidFiles) {
        final path = p.join(dist, name);
        if (!File(path).existsSync()) continue;
        try {
          final signer = name.endsWith('.aab') ? bundleSigner(path) : apkSigner(path);
          final fromManifest = manifest?.artifacts
              .where((a) => a['file'] == name)
              .map((a) => (a['signer'] as Map?)?['sha256'] as String?)
              .firstOrNull;
          final want = expected ?? (fromManifest == null ? null : normaliseFingerprint(fromManifest));
          if (signer.isDebug) {
            r.bad('$name is signed with the DEBUG key');
          } else if (want == null) {
            r.note('$name is signed by ${signer.prettySha256}; pin upload_cert_sha256 in release.yaml to check it');
          } else if (signer.sha256 != want) {
            r.bad('$name is signed by ${signer.prettySha256}, expected ${Certificate('', want).prettySha256}');
          } else {
            r.ok('$name is signed by the expected key');
          }
          if (name.endsWith('.aab')) {
            bundleDeclaresApplicationId(path, android.applicationId)
                ? r.ok('$name is for ${android.applicationId}')
                : r.bad('$name is not for ${android.applicationId}');
          } else {
            final id = apkApplicationId(path);
            if (id == null) {
              r.note('$name: application ID not checked (no apkanalyzer or aapt2 found)');
            } else {
              id == android.applicationId
                  ? r.ok('$name is for $id')
                  : r.bad('$name is for $id, expected ${android.applicationId}');
            }
          }
        } on FrkException catch (e) {
          r.bad('$name: ${e.message}');
        }
      }
    }
  }

  r.summary(success: '$tag verified.');
  return r.exitCode;
}
