// Opt-in: checks a real App Store Connect key, read-only. Skipped unless
// FRK_LIVE_ASC=1. Never run on CI. The key comes from the usual places
// (APP_STORE_CONNECT_* or the frk store's teams/<FRK_LIVE_ASC_TEAM>/apple/),
// and FRK_LIVE_ASC_BUNDLE_ID names an app the key can see.
//
//   FRK_LIVE_ASC=1 FRK_LIVE_ASC_TEAM=acme FRK_LIVE_ASC_BUNDLE_ID=com.example.app \
//     dart test test/live/app_store_live_test.dart
import 'dart:io';

import 'package:flutter_release_kit/src/publish/api_client.dart';
import 'package:flutter_release_kit/src/publish/app_store.dart';
import 'package:test/test.dart';

void main() {
  final env = Platform.environment;
  final enabled = env['FRK_LIVE_ASC'] == '1';
  test('a real App Store Connect key signs in and reads the app', () async {
    final team = env['FRK_LIVE_ASC_TEAM'];
    final bundleId = env['FRK_LIVE_ASC_BUNDLE_ID'];
    final key = resolveAscKey(team: (team ?? '').isEmpty ? null : team);
    final client = ApiClient();
    addTearDown(client.close);
    final checks = await validateAscAccess(key, (bundleId ?? '').isEmpty ? null : bundleId, client);
    for (final c in checks) {
      expect(c.ok, isTrue, reason: '${c.name}: ${c.message}');
    }
  }, skip: enabled ? null : 'set FRK_LIVE_ASC=1 to run against App Store Connect');
}
