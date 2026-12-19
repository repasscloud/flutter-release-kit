import '../config.dart';
import '../output.dart';
import '../publish/api_client.dart';
import '../publish/google_play.dart';
import '../shell.dart';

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

