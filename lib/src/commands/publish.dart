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
