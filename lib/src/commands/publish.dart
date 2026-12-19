import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../config.dart';
import '../git.dart';
import '../manifest.dart';
import '../output.dart';
import '../publish/api_client.dart';
import '../publish/google_play.dart';
import '../secrets.dart';
import '../shell.dart';
import '../version.dart';
import 'verify.dart';

/// `frk publish google auth validate`: signs in with the service account and
/// checks it can read this app in Google Play. Changes nothing.
Future<int> publishGoogleAuthValidate({String? credentials, required bool json, ApiClient? client}) async {
  final cfg = loadConfig();
  final android = cfg.android ?? (throw FrkException('android is not a target in release.yaml.'));
  final account = resolveServiceAccount(explicitPath: credentials, play: android.play);
  final api = client ?? ApiClient();
  try {
    if (!json) {
      step('Checking Google Play access for ${android.applicationId}');
      info('Read-only: frk reads the production releases. It opens no edit, so nothing in Play Console changes.');
    }
    final checks = await validatePlayAccess(account, android.applicationId, api);
    final ok = checks.every((c) => c.ok);
    if (json) {
      printJson({
        'schema': 1,
        'provider': 'google-play',
        'package': android.applicationId,
        'ok': ok,
        'checks': [for (final c in checks) c.toJson()],
      });
    } else {
      for (final c in checks) {
        info('  ${c.ok ? '✓' : '✗'} ${c.name}: ${c.message}');
      }
      info(ok
          ? '\nThe service account can see ${android.applicationId}. Whether it may release depends on its '
              'Play Console permissions, which the API does not report.'
          : '\nGoogle Play access is not working yet; see the message above.');
    }
    return ok ? 0 : 1;
  } finally {
    if (client == null) api.close();
  }
}

/// `frk publish google tracks`: the releases on each Play track. Read-only
/// and edit-free: the standard tracks plus any named with [extraTracks].
Future<int> publishGoogleTracks(
    {String? credentials, List<String> extraTracks = const [], required bool json, ApiClient? client}) async {
  final cfg = loadConfig();
  final android = cfg.android ?? (throw FrkException('android is not a target in release.yaml.'));
  final account = resolveServiceAccount(explicitPath: credentials, play: android.play);
  final http = client ?? ApiClient();
  try {
    final api = PlayApi(PlayAuth(account, http), android.applicationId);
    final names = [...standardTracks, ...extraTracks.where((t) => !standardTracks.contains(t))];
    final tracks = await readTrackReleases(api, names);
    if (json) {
      printJson({
        'schema': 1,
        'provider': 'google-play',
        'package': android.applicationId,
        'tracks': [
          for (final e in tracks.entries)
            {
              'track': e.key,
              'exists': e.value != null,
              'releases': [for (final r in e.value ?? const <PlayReleaseSummary>[]) r.toJson()]
            }
        ],
      });
      return 0;
    }
    step('Google Play tracks for ${android.applicationId}');
    for (final e in tracks.entries) {
      final releases = e.value;
      if (releases == null) {
        info('  ${e.key}: no such track');
      } else if (releases.isEmpty) {
        info('  ${e.key}: no releases');
      } else {
        info('  ${e.key}:');
        for (final r in releases) {
          final codes = r.versionCodes.isEmpty ? 'no version codes' : 'version code ${r.versionCodes.join(', ')}';
          info('    ${r.state}: ${r.name ?? '(unnamed)'} ($codes)');
        }
      }
    }
    info('Custom tracks are listed with --track <name>. Rollout percentages are not shown: Google reports them '
        'only inside an edit, and opening one would cancel an edit open elsewhere.');
    return 0;
  } finally {
    if (client == null) http.close();
  }
}

/// What `frk publish google upload` was asked to do.
class PlayUploadRequest {
  const PlayUploadRequest({
    required this.track,
    this.versionArg,
    this.rolloutPercent,
    this.draft = false,
    this.releaseNotesFile,
    this.language = 'en-US',
    this.changesNotSentForReview = false,
    this.cancelInReview = false,
  });

  final String track;
  final String? versionArg;

  /// A staged rollout (0 < x < 100), or null for everyone.
  final double? rolloutPercent;
  final bool draft;
  final String? releaseNotesFile;
  final String language;
  final bool changesNotSentForReview;

  /// Cancel changes already in review (Google's default) instead of failing.
  final bool cancelInReview;

  String get status => draft
      ? 'draft'
      : rolloutPercent != null
          ? 'inProgress'
          : 'completed';
}

/// The releases a track holds after adding [release]: a completed release
/// replaces the track's releases; a staged rollout or draft keeps the
/// completed release users already have.
List<Map<String, Object?>> plannedTrackReleases(PlayTrack? current, Map<String, Object?> release) => [
      release,
      if (release['status'] != 'completed')
        for (final r in current?.releases ?? const <PlayRelease>[])
          if (r.status == 'completed') r.raw,
    ];

/// The release tag (`vX.Y.Z`): [versionArg] or the newest release tag.
String _releaseTag(AppConfig cfg, String? versionArg) {
  if (versionArg != null) return 'v${parseReleaseTag(versionArg.startsWith('v') ? versionArg : 'v$versionArg')}';
  final last = Git(cfg.root).isRepo ? highestReleaseTag(Git(cfg.root).tags()) : null;
  if (last == null) {
    throw FrkException('no release tag found; say which release to upload: frk publish google upload vX.Y.Z');
  }
  return 'v$last';
}

/// `frk publish google upload`: sends the release's app bundle to a Play track.
///
/// The release is checked with `frk verify` first. Nothing changes until the
/// edit is committed, and a failure before that discards the edit.
Future<int> publishGoogleUpload(PlayUploadRequest req,
    {String? credentials,
    required bool dryRun,
    required bool yes,
    String? confirmProduction,
    ApiClient? client}) async {
  final cfg = loadConfig();
  final android = cfg.android ?? (throw FrkException('android is not a target in release.yaml.'));
  final package = android.applicationId;
  final pct = req.rolloutPercent;
  if (pct != null && (pct <= 0 || pct >= 100)) {
    throw FrkException('--rollout is a percentage above 0 and below 100 (leave it out for everyone).');
  }
  if (pct != null && req.draft) throw FrkException('--draft and --rollout cannot be used together.');
  if (!RegExp(r'^[A-Za-z0-9][A-Za-z0-9:._-]*$').hasMatch(req.track)) {
    throw FrkException("'${req.track}' is not a track name.");
  }
  String? notes;
  if (req.releaseNotesFile != null) {
    final f = File(expandHome(req.releaseNotesFile!));
    if (!f.existsSync()) throw FrkException('${f.path} does not exist.');
    notes = f.readAsStringSync().trim();
    if (notes.isEmpty) throw FrkException('${f.path} is empty.');
    if (notes.runes.length > 500) {
      throw FrkException(
          'release notes are limited to 500 characters by Google Play (${f.path} has ${notes.runes.length}).');
    }
  }

  // The release must pass `frk verify`: hashes, signature, application ID.
  final tag = _releaseTag(cfg, req.versionArg);
  if (verify(cfg, versionArg: tag) != 0) {
    throw FrkException('dist/$tag/ did not pass frk verify, so it is not uploaded.');
  }
  final dist = p.join(cfg.root, 'dist', tag);
  final manifest = Manifest.read(dist) ?? (throw FrkException('dist/$tag/$manifestFileName is missing.'));
  final bundles = [
    for (final a in manifest.artifacts)
      if (a['target'] == 'android' && '${a['file']}'.endsWith('.aab')) a
  ];
  if (bundles.length != 1) {
    throw FrkException(bundles.isEmpty
        ? 'dist/$tag/ holds no .aab. Google Play needs an app bundle: add aab to android.release_artifacts.'
        : 'dist/$tag/ holds several .aab files; frk uploads one.');
  }
  final bundle = bundles.single;
  final bundlePath = p.join(dist, '${bundle['file']}');
  final bytes = File(bundlePath).readAsBytesSync();
  final sha = sha256.convert(bytes).toString();
  if (sha != bundle['sha256']) throw FrkException('${bundle['file']} changed after frk verify checked it.');
  final versionCode = manifest.build;

  final release = <String, Object?>{
    'name': manifest.version,
    'versionCodes': ['$versionCode'],
    'status': req.status,
    if (pct != null) 'userFraction': pct / 100,
    if (notes != null)
      'releaseNotes': [
        {'language': req.language, 'text': notes}
      ],
  };

  final account = resolveServiceAccount(explicitPath: credentials, play: android.play);
  final http = client ?? ApiClient();
  final api = PlayApi(PlayAuth(account, http), package);
  String? edit;
  var committed = false;
  try {
    if (dryRun) {
      // No edit: opening one would invalidate an edit open elsewhere.
      final names = [...standardTracks, if (!standardTracks.contains(req.track)) req.track];
      final tracks = await readTrackReleases(api, names);
      final used = {
        for (final rs in tracks.values)
          for (final r in rs ?? const <PlayReleaseSummary>[]) ...r.versionCodes
      };
      if (used.contains('$versionCode')) {
        throw FrkException(
            'version code $versionCode is already on Google Play; bump the build number and release again.');
      }
      final current = tracks[req.track];
      if (current == null) throw _missingTrack(req.track);
      step('Dry run: would upload $tag to Google Play');
      info('  app:          $package');
      info('  bundle:       dist/$tag/${bundle['file']} (${bytes.length} bytes, sha256 $sha)');
      info('  version code: $versionCode');
      info('  track:        ${req.track}${isProductionTrack(req.track) ? ' (production: real users)' : ''}');
      info('  release:      ${manifest.version}, ${req.status}${pct == null ? '' : ' to ${_pct(pct)} of users'}');
      if (notes != null) info('  notes:        ${req.language}, ${notes.runes.length} characters');
      for (final r in current) {
        info('  now on track: ${r.name ?? '(unnamed)'} (${r.state}, version code ${r.versionCodes.join(', ')})');
      }
      info('\nDry run: nothing was uploaded, no edit was opened and nothing in Play Console changed. '
          'A real run shows exactly which releases it keeps or replaces before asking.');
      return 0;
    }
    // Refuse before opening an edit when there is no way to confirm.
    if (isProductionTrack(req.track)) {
      if (confirmProduction != null && confirmProduction != package) {
        throw FrkException('--confirm-production must be the application ID, $package.');
      }
      if (confirmProduction == null && !stdin.hasTerminal) {
        throw FrkException('production changes need confirming: add --confirm-production $package.');
      }
    } else if (!yes && !stdin.hasTerminal) {
      throw FrkException('run with --yes to upload without being asked (or --dry-run first).');
    }

    // Read the track in the edit, so the plan shows exactly what changes.
    edit = await api.insertEdit();
    final tracks = [for (final t in await api.listTracks(edit)) PlayTrack.fromJson(t)];
    final used = {
      for (final t in tracks)
        for (final r in t.releases) ...r.versionCodes
    };
    if (used.contains('$versionCode')) {
      throw FrkException(
          'version code $versionCode is already on Google Play; bump the build number and release again.');
    }
    // Standard tracks always exist (an empty one may not be listed); only a
    // custom track can be missing.
    final current = tracks.where((t) => t.name == req.track).firstOrNull ??
        (standardTracks.contains(req.track) ? PlayTrack(req.track, const []) : throw _missingTrack(req.track));
    final planned = plannedTrackReleases(current, release);
    final kept = planned.skip(1).map((r) => PlayRelease.fromJson(r)).toList();
    final replaced = current.releases.where((r) => !kept.any((k) => identical(k.raw, r.raw))).toList();

    step('Uploading $tag to Google Play');
    info('  app:          $package');
    info('  bundle:       dist/$tag/${bundle['file']} (${bytes.length} bytes, sha256 $sha)');
    info('  version code: $versionCode');
    info('  track:        ${req.track}${isProductionTrack(req.track) ? ' (production: real users)' : ''}');
    info('  release:      ${manifest.version}, ${req.status}${pct == null ? '' : ' to ${_pct(pct)} of users'}');
    if (notes != null) info('  notes:        ${req.language}, ${notes.runes.length} characters');
    for (final k in kept) {
      info('  keeps:        ${k.name ?? '(unnamed)'} (${k.status}, version code ${k.versionCodes.join(', ')})');
    }
    for (final r in replaced) {
      info('  replaces:     ${r.name ?? '(unnamed)'} (${r.status}, version code ${r.versionCodes.join(', ')})');
    }
    if (req.changesNotSentForReview) info('  review:       changes are not sent for review; send them in Play Console');
    if (req.cancelInReview) info('  review:       changes already in review are cancelled and resubmitted with these');

    if (isProductionTrack(req.track)) {
      _confirmProduction(package, confirmProduction);
    } else if (!yes) {
      if (!stdin.hasTerminal) throw FrkException('run with --yes to upload without being asked (or --dry-run first).');
      final answer = prompt('Upload to the ${req.track} track? [y/N]', defaultValue: 'n');
      if (!{'y', 'yes'}.contains(answer.toLowerCase())) {
        info('Nothing was uploaded.');
        return 1;
      }
    }

    info('Uploading ${bytes.length} bytes…');
    final uploaded = await api.uploadBundle(edit, bytes);
    if (uploaded.sha256 != null && uploaded.sha256 != sha) {
      throw FrkException('Google Play received a bundle with SHA-256 ${uploaded.sha256}, not $sha; '
          'the edit was discarded.');
    }
    if (uploaded.versionCode != versionCode) {
      throw FrkException('the bundle has version code ${uploaded.versionCode} but the release record says '
          '$versionCode; the edit was discarded.');
    }
    await api.updateTrack(edit, req.track, planned);
    await api.commitEdit(edit,
        changesNotSentForReview: req.changesNotSentForReview, cancelInReview: req.cancelInReview);
    committed = true;
    info('✓ ${manifest.version} (version code $versionCode) is on the ${req.track} track as ${req.status}.');
    if (isProductionTrack(req.track) && !req.draft) {
      info('Google may review the release before users see it; Play Console shows its status.');
    }
    return 0;
  } finally {
    if (edit != null && !committed) {
      try {
        await api.deleteEdit(edit);
      } on ApiException {
        // An uncommitted edit expires by itself.
      }
    }
    if (client == null) http.close();
  }
}

/// Production needs more than --yes: the package name, typed or passed with
/// --confirm-production.
void _confirmProduction(String package, String? confirmProduction) {
  if (confirmProduction != null) {
    if (confirmProduction != package) {
      throw FrkException('--confirm-production must be the application ID, $package.');
    }
    return;
  }
  if (!stdin.hasTerminal) {
    throw FrkException('production changes need confirming: add --confirm-production $package.');
  }
  warn('This changes the production track: real users get this release.');
  final answer = prompt('Type the application ID ($package) to confirm');
  if (answer != package) throw FrkException('not confirmed; nothing was uploaded.');
}

/// A percentage for display: 10 → "10%", 12.5 → "12.5%".
String _pct(double percent) =>
    '${percent == percent.roundToDouble() ? percent.toStringAsFixed(0) : percent.toStringAsFixed(1)}%';

/// Whether [track] reaches real users: `production`, or a form-factor
/// production track such as `wear:production` or `automotive:production`.
bool isProductionTrack(String track) => track == 'production' || track.endsWith(':production');

FrkException _missingTrack(String track) => FrkException("Google Play has no '$track' track for this app. "
    'Create it in Play Console first (a custom track needs its testers set up there); nothing was uploaded.');
