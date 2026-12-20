// Opt-in: checks a real Google Play service account, read-only (no edit is
// opened). Skipped unless FRK_LIVE_PLAY=1. Never run on CI.
//
//   FRK_LIVE_PLAY=1 FRK_PLAY_SERVICE_ACCOUNT=~/key.json FRK_LIVE_PLAY_PACKAGE=com.example.app \
//     dart test test/live/google_play_live_test.dart
import 'dart:io';

import 'package:flutter_release_kit/src/publish/api_client.dart';
import 'package:flutter_release_kit/src/publish/google_play.dart';
import 'package:test/test.dart';

void main() {
  final env = Platform.environment;
  final enabled = env['FRK_LIVE_PLAY'] == '1';
  final skip = enabled ? null : 'set FRK_LIVE_PLAY=1 to run against Google Play';

  late ApiClient client;
  late ServiceAccount account;
  late String package;
  setUp(() {
    package = env['FRK_LIVE_PLAY_PACKAGE'] ?? '';
    if (package.isEmpty) fail('set FRK_LIVE_PLAY_PACKAGE to the application ID');
    account = resolveServiceAccount();
    client = ApiClient();
    addTearDown(client.close);
  });

  test('the service account signs in and can read the app', () async {
    final checks = await validatePlayAccess(account, package, client);
    for (final c in checks) {
      expect(c.ok, isTrue, reason: '${c.name}: ${c.message}');
    }
  }, skip: skip);

  test('every standard track can be read without an edit', () async {
    final api = PlayApi(PlayAuth(account, client), package);
    final tracks = await readTrackReleases(api, standardTracks);
    expect(tracks.keys, standardTracks);
    expect(tracks.values, everyElement(isNotNull));
  }, skip: skip);
}
