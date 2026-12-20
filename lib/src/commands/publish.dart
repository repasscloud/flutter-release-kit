import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import '../config.dart';
import '../git.dart';
import '../manifest.dart';
import '../output.dart';
import '../publish/api_client.dart';
import '../publish/app_store.dart';
import '../publish/google_play.dart';
import '../publish/play_capabilities.dart';
import '../publish/play_listing.dart';
import '../publish/publish_record.dart';
import '../secrets.dart';
import '../shell.dart';
import '../targets.dart';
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
  var notesByLanguage = <String, String>{};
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

  // Without --release-notes, the notes kept in store/ (every language).
  if (notes != null) {
    notesByLanguage = {req.language: notes};
  } else {
    notesByLanguage = readLocalReleaseNotes(cfg.root);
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
    if (notesByLanguage.isNotEmpty)
      'releaseNotes': [
        for (final e in notesByLanguage.entries) {'language': e.key, 'text': e.value}
      ],
  };

  final account = resolveServiceAccount(explicitPath: credentials, play: android.play);
  final http = client ?? ApiClient();
  final api = PlayApi(PlayAuth(account, http), package);
  String? edit;
  var committed = false;
  PublishRecord? record;
  void show(String line) => info('  $line');
  try {
    // Refuse before contacting Play when there is no way to confirm.
    if (!dryRun) {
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
    }

    // Read the tracks without an edit first (an edit would invalidate one
    // open elsewhere). This makes a re-run safe: a version code already on
    // the target track means an earlier run got there, so nothing is sent.
    final names = [...standardTracks, if (!standardTracks.contains(req.track)) req.track];
    final before = await readTrackReleases(api, names);
    final previous = PublishRecord.latest(dist,
        provider: 'google-play', command: 'upload', match: {'track': req.track, 'versionCode': versionCode});
    final already = before[req.track]?.where((r) => r.versionCodes.contains('$versionCode')).firstOrNull;
    if (already != null) {
      if (previous != null && previous.status != 'committed') {
        // A dry run writes nothing, not even the record.
        if (!dryRun) previous.update('committed', message: 'confirmed on Google Play by a later run');
        info('The upload recorded in ${previous.shown(cfg.root)} did reach Google Play.');
      }
      info('${manifest.version} (version code $versionCode) is already on the ${req.track} track '
          '(${already.state}); nothing to upload.');
      return 0;
    }
    final usedBefore = {
      for (final rs in before.values)
        for (final r in rs ?? const <PlayReleaseSummary>[]) ...r.versionCodes
    };
    if (usedBefore.contains('$versionCode')) {
      throw FrkException(
          'version code $versionCode is already on Google Play; bump the build number and release again.');
    }
    if (before[req.track] == null) throw _missingTrack(req.track);
    if (previous != null && !{'committed', 'failed', 'cancelled'}.contains(previous.status)) {
      info('An earlier upload of $tag to ${req.track} stopped while ${previous.status} '
          '(${previous.shown(cfg.root)}). Version code $versionCode is not on the track, so it did not go through.');
    }

    if (dryRun) {
      step('Dry run: would upload $tag to Google Play');
      show('app:          $package');
      show('bundle:       dist/$tag/${bundle['file']} (${bytes.length} bytes, sha256 $sha)');
      show('version code: $versionCode');
      show('track:        ${req.track}${isProductionTrack(req.track) ? ' (production: real users)' : ''}');
      show('release:      ${manifest.version}, ${req.status}${pct == null ? '' : ' to ${_pct(pct)} of users'}');
      if (notesByLanguage.isNotEmpty) show('notes:        ${_notesSummary(notesByLanguage, fromStore: notes == null)}');
      for (final r in before[req.track]!) {
        show('now on track: ${r.name ?? '(unnamed)'} (${r.state}, version code ${r.versionCodes.join(', ')})');
      }
      info('\nDry run: nothing was uploaded, no edit was opened and nothing in Play Console changed. '
          'A real run shows exactly which releases it keeps or replaces before asking.');
      return 0;
    }
    List<String>? confirmed;
    for (var attempt = 1;; attempt++) {
      // Read the track in the edit, so the plan shows exactly what changes.
      edit = await api.insertEdit();
      record?.update('edit opened', details: {'editId': edit});
      final tracks = [for (final t in await api.listTracks(edit)) PlayTrack.fromJson(t)];
      // Standard tracks always exist (an empty one may not be listed); only a
      // custom track can be missing.
      final current = tracks.where((t) => t.name == req.track).firstOrNull ??
          (standardTracks.contains(req.track) ? PlayTrack(req.track, const []) : throw _missingTrack(req.track));
      if (current.releases.any((r) => r.versionCodes.contains('$versionCode'))) {
        // Only on a second attempt: the first commit went through after all.
        committed = true;
        record?.update('committed', message: 'found on the track when the edit was reopened');
        info('✓ ${manifest.version} (version code $versionCode) is on the ${req.track} track.');
        return 0;
      }
      final used = {
        for (final t in tracks)
          for (final r in t.releases) ...r.versionCodes
      };
      if (used.contains('$versionCode')) {
        throw FrkException(
            'version code $versionCode is already on Google Play; bump the build number and release again.');
      }
      final planned = plannedTrackReleases(current, release);
      final kept = planned.skip(1).map((r) => PlayRelease.fromJson(r)).toList();
      final replaced = current.releases.where((r) => !kept.any((k) => identical(k.raw, r.raw))).toList();
      final plan = [
        for (final k in kept)
          'keeps:        ${k.name ?? '(unnamed)'} (${k.status}, version code ${k.versionCodes.join(', ')})',
        for (final r in replaced)
          'replaces:     ${r.name ?? '(unnamed)'} (${r.status}, version code ${r.versionCodes.join(', ')})',
      ];

      if (confirmed == null) {
        step('Uploading $tag to Google Play');
        show('app:          $package');
        show('bundle:       dist/$tag/${bundle['file']} (${bytes.length} bytes, sha256 $sha)');
        show('version code: $versionCode');
        show('track:        ${req.track}${isProductionTrack(req.track) ? ' (production: real users)' : ''}');
        show('release:      ${manifest.version}, ${req.status}${pct == null ? '' : ' to ${_pct(pct)} of users'}');
        if (notesByLanguage.isNotEmpty) {
          show('notes:        ${_notesSummary(notesByLanguage, fromStore: notes == null)}');
        }
        plan.forEach(show);
        if (req.changesNotSentForReview) {
          show('review:       changes are not sent for review; send them in Play Console');
        }
        if (req.cancelInReview) {
          show('review:       changes already in review are cancelled and resubmitted with these');
        }

        if (isProductionTrack(req.track)) {
          _confirmProduction(package, confirmProduction);
        } else if (!yes) {
          if (!stdin.hasTerminal) {
            throw FrkException('run with --yes to upload without being asked (or --dry-run first).');
          }
          final answer = prompt('Upload to the ${req.track} track? [y/N]', defaultValue: 'n');
          if (!{'y', 'yes'}.contains(answer.toLowerCase())) {
            info('Nothing was uploaded.');
            return 1;
          }
        }
        confirmed = plan;
        record = PublishRecord.start(dist, provider: 'google-play', command: 'upload', tag: tag, details: {
          'package': package,
          'track': req.track,
          'versionCode': versionCode,
          'sha256': sha,
          'release': req.status,
          'editId': edit,
        });
      } else if (!_sameLines(plan, confirmed)) {
        throw FrkException('the ${req.track} track changed while frk was uploading, so nothing was committed. '
            'Run the command again to see the new plan.');
      }

      try {
        record!.update('uploading');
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
        record.update('uploaded');
        await api.updateTrack(edit, req.track, planned);
        record.update('committing');
        try {
          await api.commitEdit(edit,
              changesNotSentForReview: req.changesNotSentForReview, cancelInReview: req.cancelInReview);
        } on ApiException catch (e) {
          // No answer: the commit may or may not have been applied. Look.
          if (e.statusCode != null) rethrow;
          record.update('checking', message: e.message);
          info('The connection dropped while committing; checking the ${req.track} track…');
          final now = [for (final r in await api.listReleases(req.track)) PlayReleaseSummary.fromJson(r)];
          if (!now.any((r) => r.versionCodes.contains('$versionCode'))) {
            record.update('interrupted', message: 'version code $versionCode is not on the track');
            throw FrkException('${e.message}\nThe ${req.track} track does not show version code $versionCode, so '
                'the commit did not go through. Run the same command again: it checks Google Play first and '
                'never uploads a version twice. Record: ${record.shown(cfg.root)}');
          }
        }
        committed = true;
        record.update('committed');
        info('✓ ${manifest.version} (version code $versionCode) is on the ${req.track} track as ${req.status}.');
        if (isProductionTrack(req.track) && !req.draft) {
          info('Google may review the release before users see it; Play Console shows its status.');
        }
        return 0;
      } on ApiException catch (e) {
        if (attempt > 1 || !isEditGone(e)) rethrow;
        record!.update('edit expired', message: e.message);
        info('The Play edit expired or was replaced (each upload or Play Console session opens its own); '
            'opening a new one and uploading again.');
        edit = null;
      }
    }
  } on Object catch (e) {
    if (record != null && !committed && !{'interrupted', 'failed'}.contains(record.status)) {
      // While checking an unanswered commit, the outcome is still unknown.
      record.update(record.status == 'checking' ? 'interrupted' : 'failed',
          message: e is FrkException ? e.message : '$e');
    }
    rethrow;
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

bool _sameLines(List<String> a, List<String> b) =>
    a.length == b.length && [for (var i = 0; i < a.length; i++) a[i] == b[i]].every((x) => x);

/// Whether [e] says the edit is gone: it expired, or another edit for this
/// account replaced it. Only Google's own words count, not frk's.
bool isEditGone(ApiException e) {
  if (!{400, 404, 409, 410, 412}.contains(e.statusCode)) return false;
  if ({'editDeleted', 'editExpired', 'editNotFound'}.contains(e.reason)) return true;
  final detail = e.message.split('\n').first;
  final colon = detail.indexOf(': HTTP ');
  final fromGoogle = colon < 0 ? detail : detail.substring(colon);
  return RegExp(r'\bedit\b[^\n]*\b(has been deleted|has expired|expired|no longer (?:valid|exists)|does not exist)',
          caseSensitive: false)
      .hasMatch(fromGoogle);
}

String _notesSummary(Map<String, String> notes, {required bool fromStore}) =>
    '${[for (final e in notes.entries) '${e.key} (${e.value.runes.length} characters)'].join(', ')}'
    '${fromStore ? ', from store/google/<language>/$releaseNotesFile' : ''}';

/// The release notes of the newest release (highest version code) on any
/// track, by language, and where they came from: what `pull` writes to
/// store/ as a starting point for the next upload.
({Map<String, String> notes, String? from}) newestReleaseNotes(List<PlayTrack> tracks) {
  PlayRelease? newest;
  String? track;
  for (final t in tracks) {
    for (final r in t.releases) {
      if (r.raw['releaseNotes'] is! List || (r.raw['releaseNotes'] as List).isEmpty) continue;
      if (newest == null || _highestCode(r) > _highestCode(newest)) {
        newest = r;
        track = t.name;
      }
    }
  }
  if (newest == null) return (notes: const {}, from: null);
  return (
    notes: {
      for (final n in newest.raw['releaseNotes'] as List)
        if (n is Map && n['language'] is String && n['text'] is String) n['language'] as String: n['text'] as String
    },
    from: '${newest.name ?? 'the release'} (version code ${newest.versionCodes.join(', ')}) on the $track track'
  );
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

String _percent(double fraction) => _pct(fraction * 100);

/// What a track change does, for the plan and the confirmation.
class TrackChange {
  TrackChange(this.track, this.releases, this.summary) : unchanged = null;

  /// The track already looks as asked (an earlier run got there): nothing to
  /// change, which makes re-running after an interrupted commit safe.
  TrackChange.unchanged(this.track, String why)
      : releases = const [],
        summary = const [],
        unchanged = why;

  final String track;
  final List<Map<String, Object?>> releases;
  final List<String> summary;
  final String? unchanged;
}

/// How [track]'s releases differ from [expected], compared by version codes,
/// status and rollout fraction: one line per difference, empty when equal.
List<String> trackDifferences(PlayTrack? track, List<Map<String, Object?>> expected) {
  final actual = track?.releases ?? const <PlayRelease>[];
  String key(Iterable<Object?> codes) => ([for (final c in codes) '$c']..sort()).join(',');
  final byCodes = {for (final r in actual) key(r.versionCodes): r};
  final diffs = <String>[];
  for (final e in expected) {
    final want = PlayRelease.fromJson(e);
    final got = byCodes.remove(key(want.versionCodes));
    if (got == null) {
      diffs.add('missing: ${_describe(want)}');
    } else if (got.status != want.status ||
        (want.userFraction != null && ((got.userFraction ?? -1) - want.userFraction!).abs() > 1e-6)) {
      diffs.add('expected ${_describe(want)}, Google Play shows ${_describe(got)}');
    }
  }
  for (final r in byCodes.values) {
    diffs.add('unexpected: ${_describe(r)}');
  }
  return diffs;
}

/// Changes [track]: opens an edit, reads the tracks, lets [plan] decide the
/// change, shows it, confirms it (production needs the application ID), and
/// commits it. The edit is discarded on refusal or any failure.
///
/// --dry-run opens no edit (a new edit would invalidate one open elsewhere):
/// it shows what is on [showTracks] now, and the real run shows the exact
/// change before asking.
Future<int> _changeTrack({
  required String title,
  required String track,
  required List<String> showTracks,
  required TrackChange Function(List<PlayTrack> tracks) plan,
  String? credentials,
  required bool dryRun,
  required bool yes,
  String? confirmProduction,
  bool cancelInReview = false,
  ApiClient? client,
}) async {
  final cfg = loadConfig();
  final android = cfg.android ?? (throw FrkException('android is not a target in release.yaml.'));
  final package = android.applicationId;
  final account = resolveServiceAccount(explicitPath: credentials, play: android.play);
  final http = client ?? ApiClient();
  final api = PlayApi(PlayAuth(account, http), package);
  String? edit;
  var committed = false;
  try {
    if (dryRun) {
      step('Dry run: would change the $track track of $package: $title');
      final tracks = await readTrackReleases(api, showTracks);
      for (final e in tracks.entries) {
        if (e.value == null) {
          info('  ${e.key}: no such track');
          continue;
        }
        info('  ${e.key} now:${e.value!.isEmpty ? ' no releases' : ''}');
        for (final r in e.value!) {
          info('    ${r.state}: ${r.name ?? '(unnamed)'} (version code ${r.versionCodes.join(', ')})');
        }
      }
      info('\nDry run: no edit was opened and nothing in Play Console changed. A real run shows the exact change '
          'before asking.');
      return 0;
    }
    // Refuse before opening an edit when there is no way to confirm.
    if (isProductionTrack(track)) {
      if (confirmProduction != null && confirmProduction != package) {
        throw FrkException('--confirm-production must be the application ID, $package.');
      }
      if (confirmProduction == null && !stdin.hasTerminal) {
        throw FrkException('production changes need confirming: add --confirm-production $package.');
      }
    } else if (!yes && !stdin.hasTerminal) {
      throw FrkException('run with --yes to change it without being asked (or --dry-run first).');
    }
    edit = await api.insertEdit();
    final tracks = [for (final t in await api.listTracks(edit)) PlayTrack.fromJson(t)];
    final change = plan(tracks);
    // The track as it was, to tell "unchanged" from "changed differently"
    // if the commit gets no answer.
    final before = tracks.where((t) => t.name == change.track).firstOrNull;
    if (change.unchanged != null) {
      info('${change.unchanged!.substring(0, 1).toUpperCase()}${change.unchanged!.substring(1)} Nothing to change.');
      return 0;
    }
    step('Changing the ${change.track} track of $package: $title');
    for (final line in change.summary) {
      info('  $line');
    }
    if (isProductionTrack(change.track)) {
      _confirmProduction(package, confirmProduction);
    } else if (!yes) {
      if (!stdin.hasTerminal) {
        throw FrkException('run with --yes to change it without being asked (or --dry-run first).');
      }
      final answer = prompt('Change the ${change.track} track? [y/N]', defaultValue: 'n');
      if (!{'y', 'yes'}.contains(answer.toLowerCase())) {
        info('Nothing changed.');
        return 1;
      }
    }
    await api.updateTrack(edit, change.track, change.releases);
    var dropped = false;
    try {
      await api.commitEdit(edit, cancelInReview: cancelInReview);
      committed = true;
    } on ApiException catch (e) {
      // No answer: the commit may or may not have applied. Look below.
      if (e.statusCode != null) rethrow;
      dropped = true;
      info('The connection dropped while committing (${e.message.split('\n').first}); checking the '
          '${change.track} track…');
    }
    // Read the track back through a new, short-lived edit: rollout fractions
    // and statuses are only visible in an edit. Opening one now costs nothing:
    // this run's own edit already replaced any other.
    final check = await api.insertEdit();
    final List<String> diffs;
    final bool unchanged;
    try {
      final now = [for (final t in await api.listTracks(check)) PlayTrack.fromJson(t)];
      final after = now.where((t) => t.name == change.track).firstOrNull;
      diffs = trackDifferences(after, change.releases);
      unchanged = trackDifferences(after, [for (final r in before?.releases ?? const <PlayRelease>[]) r.raw]).isEmpty;
    } finally {
      try {
        await api.deleteEdit(check);
      } on ApiException {
        // An uncommitted edit expires by itself.
      }
    }
    if (dropped && diffs.isNotEmpty) {
      if (unchanged) {
        throw FrkException('the commit did not go through: the ${change.track} track is unchanged. Running the '
            'same command again is safe: it reads the track first and changes only what is still needed.');
      }
      // Neither as it was nor as asked: frk can't tell what happened.
      warn('The connection dropped while committing, and the ${change.track} track now matches neither its earlier '
          'state nor what frk sent:');
      for (final d in diffs) {
        info('  $d');
      }
      info('Check the track in Play Console before changing it again.');
      return 1;
    }
    if (dropped) committed = true;
    if (diffs.isNotEmpty) {
      warn('The ${change.track} track was committed, but Google Play shows it differently from what frk sent:');
      for (final d in diffs) {
        info('  $d');
      }
      info('Check the track in Play Console before changing it again.');
      return 1;
    }
    info(
        '✓ The ${change.track} track is updated${dropped ? ' (confirmed on Google Play after the dropped connection)' : ''}.');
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

String _describe(PlayRelease r) => '${r.name ?? '(unnamed)'} (${r.status}'
    '${r.userFraction == null ? '' : ' at ${_percent(r.userFraction!)}'}, version code ${r.versionCodes.join(', ')})';

PlayTrack _track(List<PlayTrack> tracks, String name) =>
    tracks.where((t) => t.name == name).firstOrNull ??
    (throw FrkException("Google Play has no '$name' track for this app "
        "(tracks: ${tracks.map((t) => t.name).join(', ')})."));

int _highestCode(PlayRelease r) => r.versionCodes.map(int.tryParse).whereType<int>().fold(0, (a, b) => a > b ? a : b);

/// What `frk publish google rollout` does to a staged rollout.
enum RolloutAction { percent, halt, resume, complete }

/// The track's releases after [action] on its staged rollout.
TrackChange planRollout(List<PlayTrack> tracks, String trackName, RolloutAction action, {double? percent}) {
  final track = _track(tracks, trackName);
  final staged = track.releases.where((r) => r.status == 'inProgress' || r.status == 'halted').toList();
  if (staged.isEmpty) {
    throw FrkException("the $trackName track has no staged rollout (releases: "
        "${track.releases.isEmpty ? 'none' : track.releases.map(_describe).join('; ')}).");
  }
  final current = staged.single;
  final others = track.releases.where((r) => !identical(r, current)).toList();
  final Map<String, Object?> updated;
  final summary = <String>['now:   ${_describe(current)}'];
  switch (action) {
    case RolloutAction.percent:
      final fraction = percent! / 100;
      if (current.status == 'inProgress' &&
          current.userFraction != null &&
          (current.userFraction! - fraction).abs() < 1e-6) {
        return TrackChange.unchanged(trackName, 'the $trackName rollout is already at ${_percent(fraction)}.');
      }
      if (current.userFraction != null && fraction < current.userFraction!) {
        throw FrkException('a staged rollout cannot be reduced (it is at ${_percent(current.userFraction!)}); '
            'halt it instead.');
      }
      updated = {...current.raw, 'status': 'inProgress', 'userFraction': fraction};
      summary.add('after: ${current.status == 'halted' ? 'resumed and ' : ''}at ${_percent(fraction)} of users');
    case RolloutAction.halt:
      if (current.status == 'halted') {
        return TrackChange.unchanged(trackName, 'the $trackName rollout is already halted.');
      }
      // countryTargeting is allowed only on inProgress releases; dropping it
      // here would widen the rollout to every country when it is resumed.
      if (current.raw['countryTargeting'] != null) {
        throw FrkException('this rollout is limited to certain countries, and Google Play allows that only while it '
            'is in progress. Halt it in Play Console so the country list is kept; nothing was changed.');
      }
      updated = {...current.raw, 'status': 'halted'};
      summary.add('after: halted; users who have it keep it, nobody new gets it');
    case RolloutAction.resume:
      if (current.status != 'halted') {
        return TrackChange.unchanged(trackName,
            'the $trackName rollout is not halted: it is in progress at ${_percent(current.userFraction ?? 0)}.');
      }
      updated = {...current.raw, 'status': 'inProgress'};
      summary.add('after: resumed at ${_percent(current.userFraction ?? 0)} of users');
    case RolloutAction.complete:
      // userFraction and countryTargeting are allowed only while in progress.
      updated = {...current.raw, 'status': 'completed'}
        ..remove('userFraction')
        ..remove('countryTargeting');
      summary.add(current.raw['countryTargeting'] == null
          ? 'after: completed, for all users'
          : 'after: completed, for all users in every country the track reaches (the country limit is removed)');
  }
  // A completed release supersedes the old completed one; otherwise keep it.
  final keep = action == RolloutAction.complete ? <PlayRelease>[] : others.where((r) => r.status == 'completed');
  for (final r in others.where((r) => !keep.contains(r))) {
    summary.add('replaces: ${_describe(r)}');
  }
  return TrackChange(trackName, [updated, for (final r in keep) r.raw], summary);
}

/// The [to] track's releases after promoting [from]'s newest completed
/// release, as a full release, a staged rollout or a draft.
TrackChange planPromote(List<PlayTrack> tracks, String from, String to, {double? percent, bool draft = false}) {
  if (from == to) throw FrkException('--from and --to are the same track.');
  final source = _track(tracks, from);
  final completed = source.releases.where((r) => r.status == 'completed').toList()
    ..sort((a, b) => _highestCode(b) - _highestCode(a));
  if (completed.isEmpty) {
    throw FrkException('the $from track has no completed release to promote.');
  }
  final release = completed.first;
  // Standard tracks always exist (an empty one may not be listed); only a
  // custom track can be missing.
  final target = tracks.where((t) => t.name == to).firstOrNull ??
      (standardTracks.contains(to)
          ? PlayTrack(to, const [])
          : throw FrkException("Google Play has no '$to' track for this app. Create it in Play Console first; "
              'nothing was changed.'));
  final status = draft ? 'draft' : (percent != null ? 'inProgress' : 'completed');
  final copy = <String, Object?>{
    if (release.name != null) 'name': release.name,
    'versionCodes': release.versionCodes,
    'status': status,
    if (percent != null) 'userFraction': percent / 100,
    if (release.raw['releaseNotes'] != null) 'releaseNotes': release.raw['releaseNotes'],
  };
  // Already promoted as asked (an earlier run got there): nothing to do.
  final same = target.releases.where((r) =>
      ([...r.versionCodes]..sort()).join(',') == ([...release.versionCodes]..sort()).join(',') &&
      r.status == status &&
      (percent == null || ((r.userFraction ?? -1) - percent / 100).abs() < 1e-6));
  if (same.isNotEmpty) {
    return TrackChange.unchanged(to, 'the $to track already has ${_describe(same.first)}.');
  }
  // Any single code already on the target is refused: a staged release
  // would otherwise share it with the completed release that is kept.
  final onTarget = {for (final r in target.releases) ...r.versionCodes};
  final overlap = release.versionCodes.where(onTarget.contains).toList();
  if (overlap.isNotEmpty) {
    throw FrkException('version code ${overlap.join(', ')} is already on the $to track.');
  }
  final planned = plannedTrackReleases(target, copy);
  final summary = [
    'promotes: ${_describe(release)} from $from',
    'as:       $status${percent == null ? '' : ' to ${_percent(percent / 100)} of users'}',
    for (final r in planned.skip(1)) 'keeps:    ${_describe(PlayRelease.fromJson(r))}',
    for (final r in target.releases)
      if (!planned.skip(1).any((k) => identical(k, r.raw))) 'replaces: ${_describe(r)}',
  ];
  return TrackChange(to, planned, summary);
}

/// `frk publish google rollout <track>`: change a staged rollout.
Future<int> publishGoogleRollout(String track, RolloutAction action,
    {double? percent,
    String? credentials,
    required bool dryRun,
    required bool yes,
    String? confirmProduction,
    bool cancelInReview = false}) {
  if (action == RolloutAction.percent && (percent == null || percent <= 0 || percent >= 100)) {
    throw FrkException('--percent is above 0 and below 100; use --complete for everyone.');
  }
  return _changeTrack(
      title: switch (action) {
        RolloutAction.percent => 'rollout to ${_percent(percent! / 100)}',
        RolloutAction.halt => 'halt the rollout',
        RolloutAction.resume => 'resume the rollout',
        RolloutAction.complete => 'complete the rollout',
      },
      track: track,
      showTracks: [track],
      plan: (tracks) => planRollout(tracks, track, action, percent: percent),
      credentials: credentials,
      dryRun: dryRun,
      yes: yes,
      confirmProduction: confirmProduction,
      cancelInReview: cancelInReview);
}

/// `frk publish google promote --from <track> --to <track>`.
Future<int> publishGooglePromote(String from, String to,
    {double? percent,
    bool draft = false,
    String? credentials,
    required bool dryRun,
    required bool yes,
    String? confirmProduction,
    bool cancelInReview = false}) {
  if (percent != null && (percent <= 0 || percent >= 100)) {
    throw FrkException('--rollout is a percentage above 0 and below 100 (leave it out for everyone).');
  }
  if (percent != null && draft) throw FrkException('--draft and --rollout cannot be used together.');
  return _changeTrack(
      title: 'promote from $from',
      track: to,
      showTracks: [from, to],
      plan: (tracks) => planPromote(tracks, from, to, percent: percent, draft: draft),
      credentials: credentials,
      dryRun: dryRun,
      yes: yes,
      confirmProduction: confirmProduction,
      cancelInReview: cancelInReview);
}

/// Reads Google Play's details and listings through a temporary edit (kept
/// open for [then], discarded afterwards unless [then] commits it).
///
/// With [needsLocal], store/ is read and validated first: an edit cancels any
/// other edit open for the account, so a local mistake must stop frk before
/// one is opened.
Future<T> _withMetadata<T>(String? credentials, ApiClient? client,
    Future<T> Function(PlayApi api, String edit, PlayMetadata remote, AppConfig cfg, PlayMetadata? local) then,
    {bool needsLocal = false}) async {
  final cfg = loadConfig();
  final android = cfg.android ?? (throw FrkException('android is not a target in release.yaml.'));
  final local = needsLocal
      ? readLocalMetadata(cfg.root) ??
          (throw FrkException(
              'store/store.yaml does not exist. Start from Google Play with: frk publish google listing pull'))
      : null;
  final account = resolveServiceAccount(explicitPath: credentials, play: android.play);
  final http = client ?? ApiClient();
  final api = PlayApi(PlayAuth(account, http), android.applicationId);
  String? edit;
  try {
    info('Google Play listings can only be read inside an edit, so frk opens a temporary one and discards it. '
        'That cancels any other edit open for this service account, such as an upload running elsewhere.');
    edit = await api.insertEdit();
    final remote = PlayMetadata(await api.getDetails(edit), await api.listListings(edit));
    return await then(api, edit, remote, cfg, local);
  } finally {
    if (edit != null) {
      try {
        await api.deleteEdit(edit);
      } on ApiException {
        // Committed already, or it expires by itself.
      }
    }
    if (client == null) http.close();
  }
}

/// `frk publish google listing pull`: Google Play's listings into store/.
/// Writes only local files; a local file that differs is kept unless --force.
Future<int> publishGoogleListingPull({String? credentials, required bool dryRun, required bool force}) =>
    _withMetadata(credentials, null, (api, edit, remote, cfg, _) async {
      // Read the snapshot before writing anything, so a damaged one stops the
      // pull with nothing changed. --force rebuilds it.
      Map<String, String>? previous;
      try {
        previous = readSnapshot(cfg.root);
      } on FrkException {
        if (!force) rethrow;
        warn('store/$snapshotPath is damaged; --force writes it again from what store/ and Google Play now agree on.');
      }
      // store/ as it is now, to know which values a kept file still holds.
      PlayMetadata? before;
      try {
        before = readLocalMetadata(cfg.root);
      } on FrkException {
        before = null;
      }
      final notes = newestReleaseNotes([for (final t in await api.listTracks(edit)) PlayTrack.fromJson(t)]);
      final files = metadataFiles(remote, releaseNotes: notes.notes);
      final conflicts = <String>[];
      final writes = <String>[];
      for (final e in files.entries) {
        final f = File(p.join(cfg.root, e.key));
        if (!f.existsSync()) {
          writes.add(e.key);
        } else if (f.readAsStringSync() != e.value) {
          // store.yaml is only written when missing: it may hold more than Google's half.
          if (e.key != 'store/store.yaml') (force ? writes : conflicts).add(e.key);
        }
      }
      step('${dryRun ? 'Dry run: ' : ''}Google Play listing → store/ (${remote.listings.length} languages)');
      for (final w in writes) {
        info('  ${dryRun ? 'would write' : 'write'} $w');
      }
      if (conflicts.isNotEmpty) {
        warn('These local files differ from Google Play and were kept:\n  ${conflicts.join('\n  ')}\n'
            'Compare with `frk publish google listing diff`, or overwrite them with --force.');
      }
      if (writes.isEmpty && conflicts.isEmpty) info('  store/ already matches Google Play.');
      if (notes.from != null) {
        info('  Release notes come from ${notes.from}; upload sends store/google/<language>/$releaseNotesFile.');
      }
      final unsupported = unsupportedFields(remote);
      if (unsupported.isNotEmpty) {
        info('  Not managed by frk, so kept in Google Play as they are: ${unsupported.join(', ')}.');
      }
      info('  Images and screenshots are not managed by frk yet (#22).');
      if (!dryRun) {
        for (final w in writes) {
          final f = File(p.join(cfg.root, w))..parent.createSync(recursive: true);
          f.writeAsStringSync(files[w]!);
        }
        // What Google Play had, for the values store/ now matches; a kept
        // file's fields keep their earlier baseline (see advanceSnapshot).
        File(p.join(storeRoot(cfg.root), snapshotPath))
          ..parent.createSync(recursive: true)
          ..writeAsStringSync(snapshotFile(advanceSnapshot(previous, _afterPull(remote, before, writes), remote)));
      }
      return conflicts.isEmpty ? 0 : 1;
    });

/// store/'s values after a pull: Google Play's for every file written, and
/// [before]'s for every other file (kept, or already identical).
PlayMetadata _afterPull(PlayMetadata remote, PlayMetadata? before, List<String> written) {
  bool wrote(String file) => written.contains(file);
  final details = wrote('store/google/details.yaml') ? {...remote.details} : {...?before?.details};
  final listings = <String, Map<String, String>>{};
  for (final lang in {...remote.listings.keys, ...?before?.listings.keys}) {
    final r = remote.listings[lang] ?? const <String, String>{};
    final b = before?.listings[lang] ?? const <String, String>{};
    final listing = 'store/google/$lang/listing.yaml';
    final full = 'store/google/$lang/$fullDescriptionFile';
    final fromListing = wrote(listing) ? r : b;
    final fromFull = wrote(full) ? r : b;
    listings[lang] = {
      for (final k in listingKeys.keys)
        if (fromListing[k] != null) k: fromListing[k]!,
      if (fromFull['fullDescription'] != null) 'fullDescription': fromFull['fullDescription']!,
    };
  }
  return PlayMetadata(details, listings);
}

/// `frk publish google listing diff`: store/ against Google Play. Read-only.
Future<int> publishGoogleListingDiff({String? credentials, required bool json}) =>
    _withMetadata(credentials, null, needsLocal: true, (api, edit, remote, cfg, local) async {
      final changes = diffMetadata(local!, remote, snapshot: readSnapshot(cfg.root));
      if (json) {
        printJson({
          'schema': 1,
          'changes': [
            for (final c in changes)
              {'scope': c.scope, 'field': c.field, 'kind': c.kind, 'local': c.local, 'remote': c.remote}
          ],
        });
      } else {
        step('store/ compared with Google Play');
        final pending = changes.where((c) => c.applies).length;
        for (final c in changes) {
          info('  ${c.describe()}');
        }
        info(pending == 0
            ? '  No changes to apply.'
            : '\n$pending change(s); apply them with: frk publish google listing apply');
        if (changes.any((c) => c.kind == 'stale' || c.kind == 'conflict')) {
          info('Values marked ! changed in Google Play since the last pull. apply leaves them alone (and refuses a '
              'conflict) unless --force; pull again to take Google Play\'s version.');
        }
      }
      return 0;
    });

/// `frk publish google listing apply`: sends store/'s changes to Google Play
/// in one edit. Store listings are public, so this is confirmed like a
/// production change.
Future<int> publishGoogleListingApply(
    {String? credentials, required bool dryRun, String? confirmProduction, bool force = false, ApiClient? client}) {
  if (!dryRun) {
    // Refuse before opening an edit when there is no way to confirm.
    final package = loadConfig().android?.applicationId;
    if (package != null && confirmProduction != null && confirmProduction != package) {
      throw FrkException('--confirm-production must be the application ID, $package.');
    }
    if (package != null && confirmProduction == null && !stdin.hasTerminal) {
      throw FrkException('listing changes are public, so they need confirming: add --confirm-production $package.');
    }
  }
  return _withMetadata(credentials, client, needsLocal: true, (api, edit, remote, cfg, local) async {
    final all = diffMetadata(local!, remote, snapshot: readSnapshot(cfg.root));
    final conflicts = all.where((c) => c.kind == 'conflict').toList();
    final stale = all.where((c) => c.kind == 'stale').toList();
    final changes = all.where((c) => c.applies || (force && (c.kind == 'stale' || c.kind == 'conflict'))).toList();
    step('${dryRun ? 'Dry run: ' : ''}store/ → Google Play listing for ${cfg.android!.applicationId}');
    if (conflicts.isNotEmpty && !force) {
      for (final c in conflicts) {
        info('  ${c.describe()}');
      }
      throw FrkException('these values changed both in store/ and in Google Play since the last pull, so frk '
          "won't choose between them. Pull again and redo the local edit, or pass --force to send store/'s "
          'version.');
    }
    if (!force) {
      for (final c in stale) {
        info('  ${c.describe()}');
      }
    }
    if (changes.isEmpty) {
      info('  Nothing to change.');
      return 0;
    }
    for (final c in changes) {
      info('  ${c.describe()}');
    }
    final newLocales = {
      for (final c in changes)
        if (c.scope != 'details' && !remote.listings.containsKey(c.scope)) c.scope
    };
    for (final l in newLocales) {
      if (local.listings[l]?['title'] == null) {
        throw FrkException('$l is a new language for Google Play, so store/google/$l/listing.yaml needs a title.');
      }
    }
    if (dryRun) {
      info('\nDry run: nothing in Play Console changed.');
      return 0;
    }
    _confirmProduction(cfg.android!.applicationId, confirmProduction);
    final details = {
      for (final c in changes)
        if (c.scope == 'details') c.field: c.local!
    };
    if (details.isNotEmpty) await api.patchDetails(edit, details);
    final byLocale = <String, Map<String, String>>{};
    for (final c in changes.where((c) => c.scope != 'details')) {
      (byLocale[c.scope] ??= {})[c.field] = c.local!;
    }
    for (final e in byLocale.entries) {
      await api.writeListing(edit, e.key, e.value, create: newLocales.contains(e.key));
    }
    await api.commitEdit(edit);
    // Google Play now has these values: record them, so the next diff doesn't
    // mistake frk's own change for one made in Play Console.
    final listings = {
      for (final e in remote.listings.entries) e.key: {...e.value}
    };
    for (final e in byLocale.entries) {
      (listings[e.key] ??= {}).addAll(e.value);
    }
    File(p.join(storeRoot(cfg.root), snapshotPath))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(snapshotFile(
          advanceSnapshot(readSnapshot(cfg.root), local, PlayMetadata({...remote.details, ...details}, listings))));
    info('✓ ${changes.length} change(s) applied to the Google Play listing.');
    return 0;
  });
}

/// One line of `frk publish google check`.
class PlayCheckItem {
  PlayCheckItem(this.kind, this.id, this.status, this.message, {this.source, this.task});

  /// `input` (something frk needs locally) or `console` (a Play Console task).
  final String kind;
  final String id;

  /// input: ok | blocking | note. console: done | not_applicable | outstanding | stale.
  final String status;
  final String message;

  /// For a recorded console task: attested or validated (see
  /// [playAnswerSources]).
  final String? source;
  final PlayManualTask? task;

  Map<String, Object?> toJson() => {
        'kind': kind,
        'id': id,
        'status': status,
        'message': message,
        if (source != null) 'source': source,
        if (task != null) ...task!.toJson(),
      };
}

/// Whether [text] parses as an https: address with a real host name (a
/// dot, no spaces), a valid port if any, and no user name or password.
bool isPublicHttpsUrl(String text) {
  if (text.trim() != text || text.contains(RegExp(r'\s'))) return false;
  final uri = Uri.tryParse(text);
  if (uri == null || uri.scheme != 'https' || uri.userInfo.isNotEmpty) return false;
  final host = uri.host;
  if (host.isEmpty || !host.contains('.') || host.startsWith('.') || host.endsWith('.')) return false;
  if (!RegExp(r'^[a-z0-9.-]+$').hasMatch(host)) return false;
  // Uri keeps a port it can't read as 0; an explicit :0 is no use either.
  return !uri.hasPort || (uri.port > 0 && uri.port < 65536);
}

/// A recorded answer from store/google/answers.yaml.
typedef PlayAnswer = ({String status, int matrix, String source, String? value});

/// Reads store/google/answers.yaml: task id → the developer's record.
///
/// Strict on purpose: a missing task is outstanding, and anything that isn't
/// exactly `done` or `not_applicable` (an explicit `false`, `yes`, an empty
/// value) is refused rather than guessed at.
Map<String, PlayAnswer> _readAnswers(String path, List<String> warnings) {
  final file = File(path);
  if (!file.existsSync()) return {};
  final Object? doc;
  try {
    doc = loadYaml(file.readAsStringSync());
  } on YamlException catch (e) {
    throw FrkException('$path: ${e.message}');
  }
  if (doc == null) return {};
  if (doc is! YamlMap) throw FrkException('$path must be a mapping with schema_version: 1.');
  final version = doc['schema_version'];
  if (version is int && version > 1) {
    throw FrkException('$path has schema_version $version, written by a newer frk. Update frk (this one reads '
        "version 1), so the record isn't misread.");
  }
  if (version != 1) throw FrkException('$path must be a mapping with schema_version: 1.');
  final tasks = doc['tasks'];
  if (tasks == null) return {};
  if (tasks is! YamlMap) throw FrkException('$path: tasks must be a mapping.');
  final known = {for (final t in playManualTasks) t.id: t};
  final out = <String, PlayAnswer>{};
  for (final e in tasks.entries) {
    final id = '${e.key}';
    final v = e.value;
    final task = known[id];
    if (task == null) {
      warnings.add("$path: '$id' is not a task in capability matrix $playMatrixVersion; it is ignored.");
      continue;
    }
    if (v is! YamlMap || v['status'] is! String || v['matrix'] is! int) {
      throw FrkException('$path: tasks.$id needs status (done or not_applicable) and matrix (a number). '
              '${v is bool || (v is YamlMap && v['status'] is bool) ? 'true/false is not a status: frk never reads an answer into it.' : ''}'
          .trim());
    }
    for (final k in v.keys) {
      if (!{'status', 'matrix', 'value', 'note'}.contains('$k')) {
        throw FrkException("$path: tasks.$id: unknown setting '$k'. Allowed: status, matrix, value, note.");
      }
    }
    final status = v['status'] as String;
    if (status != 'done' && status != 'not_applicable') {
      throw FrkException("$path: tasks.$id status must be done or not_applicable, not '$status'.");
    }
    final value = v['value'];
    var source = 'attested';
    if (value != null) {
      if (task.value == null) throw FrkException('$path: tasks.$id takes no value; frk could not check it.');
      if (value is! String || !isPublicHttpsUrl(value)) {
        throw FrkException(
            '$path: tasks.$id value must be an https:// address (got ${value is String ? value : value.runtimeType}).');
      }
      source = 'validated';
    }
    out[id] = (status: status, matrix: v['matrix'] as int, source: source, value: value as String?);
  }
  return out;
}

/// `frk publish google check`: what is still needed before releasing to
/// Google Play. Offline: it reads only local files and contacts nothing.
/// Console-only tasks are listed with the developer's own record of them
/// from store/google/answers.yaml; frk never answers a declaration.
int publishGoogleCheck({String? credentials, required bool json}) {
  final cfg = loadConfig();
  final android = cfg.android ?? (throw FrkException('android is not a target in release.yaml.'));
  final items = <PlayCheckItem>[];
  final warnings = <String>[];

  try {
    final account = resolveServiceAccount(explicitPath: credentials, play: android.play);
    items.add(PlayCheckItem('input', 'credentials', 'ok', '${account.clientEmail} (${account.source})'));
  } on FrkException catch (e) {
    items.add(PlayCheckItem('input', 'credentials', 'blocking', e.message));
  }

  final git = Git(cfg.root);
  final last = git.isRepo ? highestReleaseTag(git.tags()) : null;
  if (last == null) {
    items.add(PlayCheckItem('input', 'release', 'blocking', 'no release yet: run frk release vX.Y.Z'));
  } else {
    final dist = p.join(cfg.root, 'dist', 'v$last');
    try {
      final manifest = Manifest.read(dist);
      final aab = manifest?.artifacts.where((a) => '${a['file']}'.endsWith('.aab')).firstOrNull;
      final bundle = aab == null ? null : File(p.join(dist, '${aab['file']}'));
      items.add(manifest == null
          ? PlayCheckItem('input', 'release', 'blocking',
              'v$last is tagged but dist/v$last/ has no release record; restore it, or release a new version')
          : aab == null
              ? PlayCheckItem('input', 'release', 'blocking',
                  'dist/v$last/ holds no app bundle; add aab to android.release_artifacts and release again')
              : !bundle!.existsSync()
                  ? PlayCheckItem('input', 'release', 'blocking',
                      'dist/v$last/${aab['file']} is in the release record but missing; restore it, or release again')
                  : sha256Of(bundle.path) != aab['sha256']
                      ? PlayCheckItem('input', 'release', 'blocking',
                          'dist/v$last/${aab['file']} does not match its release record (SHA-256); run frk verify')
                      : PlayCheckItem('input', 'release', 'ok', 'dist/v$last/${aab['file']} (SHA-256 matches)'));
    } on FrkException catch (e) {
      items.add(PlayCheckItem('input', 'release', 'blocking', e.message));
    }
  }

  try {
    final local = readLocalMetadata(cfg.root);
    items.add(local == null
        ? PlayCheckItem('input', 'listing', 'note',
            'store/ is not set up; the listing is managed in Play Console (frk publish google listing pull)')
        : PlayCheckItem('input', 'listing', 'ok', 'store/ is valid (${local.listings.length} languages)'));
  } on FrkException catch (e) {
    items.add(PlayCheckItem('input', 'listing', 'blocking', e.message));
  }

  final answersPath = p.join(cfg.root, 'store', 'google', 'answers.yaml');
  final answers = _readAnswers(answersPath, warnings);
  for (final task in playManualTasks) {
    final a = answers[task.id];
    final status = a == null
        ? 'outstanding'
        : a.matrix < playMatrixVersion
            ? 'stale'
            : a.status;
    final by = a == null ? '' : (a.source == 'validated' ? ' (your record; value checked by frk)' : ' (your record)');
    final message = switch (status) {
      'outstanding' => '${task.title}: in Play Console, ${task.consolePath}'
          '${task.condition == null ? '' : ' (only if ${task.condition})'}',
      'stale' => '${task.title}: recorded against matrix ${a!.matrix}; check it again in Play Console '
          '(${task.consolePath})',
      'not_applicable' => '${task.title}: not applicable$by',
      _ => '${task.title}: done$by',
    };
    items.add(PlayCheckItem('console', task.id, status, message, source: a?.source, task: task));
  }

  final blocking = items.where((i) => i.status == 'blocking').length;
  final outstanding = items.where((i) => i.status == 'outstanding' || i.status == 'stale').length;
  if (json) {
    printJson({
      'schema': 1,
      'provider': 'google-play',
      'package': android.applicationId,
      'matrix_version': playMatrixVersion,
      'matrix_checked': playMatrixChecked,
      'blocking': blocking,
      'outstanding': outstanding,
      'items': [for (final i in items) i.toJson()],
      'warnings': warnings,
    });
  } else {
    step('Google Play readiness for ${android.applicationId} (offline; capability matrix $playMatrixVersion)');
    info('Inputs frk needs:');
    for (final i in items.where((i) => i.kind == 'input')) {
      info('  ${switch (i.status) { 'ok' => '✓', 'note' => '·', _ => '✗' }} ${i.id}: ${i.message}');
    }
    info('\nPlay Console tasks the API cannot do (frk never answers these):');
    for (final i in items.where((i) => i.kind == 'console')) {
      info('  ${switch (i.status) { 'done' || 'not_applicable' => '✓', _ => '○' }} ${i.message}');
    }
    for (final w in warnings) {
      warn(w);
    }
    info('\n$blocking blocking, $outstanding Play Console task(s) outstanding. Record a task you have done in '
        'store/google/answers.yaml (see doc/play-capabilities.md). These are your records: no Play Console task '
        "can be confirmed through Google's API today.");
  }
  return blocking == 0 && outstanding == 0 ? 0 : 1;
}

/// `frk publish apple auth validate`: signs an App Store Connect token and
/// reads the app with it. Read-only.
Future<int> publishAppleAuthValidate({String? team, required bool json, ApiClient? client}) async {
  final cfg = loadConfig();
  // ios and macos may name different apps (and teams): check each one.
  final targets = [
    for (final t in [Target.ios, Target.macos])
      if (cfg.appStore[t] != null) (target: t, settings: cfg.appStore[t]!),
  ];
  final jobs = targets.isEmpty ? [(target: null, settings: const AppStoreConfig())] : targets;
  final http = client ?? ApiClient();
  try {
    if (!json) {
      step('Checking App Store Connect access');
      info('Read-only: frk signs a 20-minute token in memory and lists apps. Nothing in App Store Connect changes.');
    }
    final results = <Map<String, Object?>>[];
    var ok = true;
    for (final job in jobs) {
      final bundleId = job.settings.bundleId;
      final key = resolveAscKey(team: team ?? job.settings.team);
      final checks = await validateAscAccess(key, bundleId, http);
      ok = ok && checks.every((c) => c.ok);
      results.add({
        if (job.target != null) 'target': job.target!.name,
        if (bundleId != null) 'bundle_id': bundleId,
        'checks': [for (final c in checks) c.toJson()],
      });
      if (!json) {
        if (jobs.length > 1) info('${job.target!.name}${bundleId == null ? '' : ' ($bundleId)'}:');
        for (final c in checks) {
          info('  ${c.ok ? '✓' : '✗'} ${c.name}: ${c.message}');
        }
      }
    }
    if (json) {
      printJson({'schema': 1, 'provider': 'app-store-connect', 'ok': ok, 'apps': results});
    } else {
      info(ok
          ? "\nThe key works. Whether it may submit for review depends on its role (App Manager or Admin), which "
              "the API doesn't report."
          : '\nApp Store Connect access is not working yet; see the message above.');
    }
    return ok ? 0 : 1;
  } finally {
    if (client == null) http.close();
  }
}
