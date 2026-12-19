// `frk publish google auth validate` against a local fake of Google's token
// endpoint and the Android Publisher API.
@TestOn('mac-os || linux')
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../support/harness.dart';

const _package = 'com.example.demo';

void main() {
  final hasOpenssl = Process.runSync('which', ['openssl']).exitCode == 0;
  group('frk publish google auth validate', skip: hasOpenssl ? null : 'openssl not installed', () => _tests());
}

void _tests() {
  late Sandbox s;
  late HttpServer server;
  late List<String> requests;
  late String privateKey;

  /// Status and body per route; tests change these.
  late Map<String, (int, Object?)> routes;

  String base() => 'http://127.0.0.1:${server.port}';

  setUpAll(() {
    final dir = Directory.systemTemp.createTempSync('frk-sa');
    final r = Process.runSync('openssl', ['genpkey', '-algorithm', 'RSA', '-pkeyopt', 'rsa_keygen_bits:2048'],
        workingDirectory: dir.path);
    expect(r.exitCode, 0, reason: '${r.stderr}');
    privateKey = '${r.stdout}';
    dir.deleteSync(recursive: true);
  });

  setUp(() async {
    s = Sandbox()
      ..webApp(
          releaseYaml:
              'app: demo\ntargets: [android]\nandroid:\n  application_id: $_package\n  play:\n    team: acme\n');
    requests = [];
    routes = {
      'POST /token': (200, {'access_token': 'ya29.fake-access-token', 'expires_in': 3600}),
      'GET /androidpublisher/v3/applications/$_package/tracks/production/releases': (
        200,
        {
          'releases': [
            {
              'releaseName': '1.0.0',
              'track': 'production',
              'activeArtifacts': [
                {'versionCode': 6}
              ],
              'releaseLifecycleState': 'RELEASE_LIFECYCLE_STATE_PUBLISHED'
            }
          ]
        }
      ),
      'POST /androidpublisher/v3/applications/$_package/edits': (200, {'id': 'edit-1'}),
      'GET /androidpublisher/v3/applications/$_package/edits/edit-1/tracks': (
        200,
        {
          'tracks': [
            {'track': 'internal'},
            {'track': 'production'}
          ]
        }
      ),
      'DELETE /androidpublisher/v3/applications/$_package/edits/edit-1': (204, null),
    };
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final body = await utf8.decodeStream(req);
      final key = '${req.method} ${req.uri.path}';
      requests.add('$key auth=${req.headers.value('authorization') ?? '-'} body=$body');
      final route = routes[key] ??
          (
            404,
            {
              'error': {'code': 404, 'message': 'no route $key'}
            }
          );
      req.response.statusCode = route.$1;
      if (route.$2 != null) {
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(route.$2));
      }
      await req.response.close();
    });
    addTearDown(() => server.close(force: true));

    final key = File(p.join(s.frkHome, 'teams', 'acme', 'google', 'sa.json'))..parent.createSync(recursive: true);
    key.writeAsStringSync(jsonEncode({
      'type': 'service_account',
      'client_email': 'frk-publisher@acme.iam.gserviceaccount.com',
      'private_key': privateKey,
      'token_uri': '${base()}/token',
    }));
    for (final d in [s.frkHome, p.join(s.frkHome, 'teams'), p.join(s.frkHome, 'teams', 'acme'), key.parent.path]) {
      Process.runSync('chmod', ['700', d]);
    }
    Process.runSync('chmod', ['600', key.path]);
  });

  Future<ProcessResult> run(List<String> args, [Map<String, String> env = const {}]) async {
    final process = await s.startFrk(args, env: {'FRK_PLAY_API_URL': base(), ...env});
    final out = process.stdout.transform(utf8.decoder).join();
    final err = process.stderr.transform(utf8.decoder).join();
    return ProcessResult(process.pid, await process.exitCode, await out, await err);
  }

  Future<ProcessResult> validate([List<String> extra = const [], Map<String, String> env = const {}]) =>
      run(['publish', 'google', 'auth', 'validate', ...extra], env);

  void expectNoSecrets(ProcessResult r) {
    final all = '${r.stdout}${r.stderr}';
    expect(all, isNot(contains('ya29.fake-access-token')));
    expect(all, isNot(contains('PRIVATE KEY')));
    expect(all, isNot(contains('eyJ')));
  }

  test('signs in with a JWT and reads the production releases without opening an edit', () async {
    final r = await validate();
    expect(r.exitCode, 0, reason: output(r));
    expect('${r.stdout}', contains('signed in to Google as frk-publisher@acme.iam.gserviceaccount.com'));
    expect('${r.stdout}', contains('can read $_package (production: 1 release)'));
    expectNoSecrets(r);

    final token = requests.first;
    expect(
        token, startsWith('POST /token auth=- body=grant_type=urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Ajwt-bearer'));
    final assertion = RegExp(r'assertion=([^&]+)').firstMatch(token)![1]!;
    final claims = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(assertion.split('.')[1])))) as Map;
    expect(claims['iss'], 'frk-publisher@acme.iam.gserviceaccount.com');
    expect(claims['scope'], 'https://www.googleapis.com/auth/androidpublisher');
    expect(claims['aud'], '${base()}/token');
    expect((claims['exp'] as int) - (claims['iat'] as int), 3600);

    expect(requests.skip(1).map((r) => r.split(' auth=').first), [
      'GET /androidpublisher/v3/applications/$_package/tracks/production/releases',
    ]);
    expect(requests.where((r) => r.contains('/edits')), isEmpty, reason: 'an edit would invalidate one open elsewhere');
    expect(requests.skip(1), everyElement(contains('auth=Bearer ya29.fake-access-token')));
    expect(requests.where((r) => r.contains(':commit')), isEmpty);
  });

  test('--json prints the checks', () async {
    final r = await validate(['--json']);
    expect(r.exitCode, 0, reason: output(r));
    final doc = jsonDecode('${r.stdout}') as Map;
    expect(doc['ok'], isTrue);
    expect([for (final c in doc['checks'] as List) (c as Map)['check']], ['credentials', 'sign-in', 'app access']);
    expectNoSecrets(r);
  });

  test('a 403 explains Play Console permissions, which IAM roles do not grant', () async {
    routes['GET /androidpublisher/v3/applications/$_package/tracks/production/releases'] = (
      403,
      {
        'error': {'code': 403, 'status': 'PERMISSION_DENIED', 'message': 'The caller does not have permission'}
      }
    );
    final r = await validate();
    expect(r.exitCode, 1, reason: output(r));
    expect('${r.stdout}', contains('invite frk-publisher@acme.iam.gserviceaccount.com'));
    expect('${r.stdout}', contains('Google Cloud IAM roles do not grant Play Console access'));
    expectNoSecrets(r);
  });

  test('a disabled API names the page that enables it', () async {
    routes['GET /androidpublisher/v3/applications/$_package/tracks/production/releases'] = (
      403,
      {
        'error': {
          'code': 403,
          'status': 'PERMISSION_DENIED',
          'message': 'Google Play Android Developer API has not been used in project 1 before or it is disabled.'
        }
      }
    );
    final r = await validate();
    expect('${r.stdout}', contains('apis/library/androidpublisher.googleapis.com'), reason: output(r));
  });

  test('an unknown package says the first upload is made in Play Console', () async {
    routes['GET /androidpublisher/v3/applications/$_package/tracks/production/releases'] = (
      404,
      {
        'error': {'code': 404, 'status': 'NOT_FOUND', 'message': 'Package not found: $_package.'}
      }
    );
    final r = await validate();
    expect(r.exitCode, 1);
    expect('${r.stdout}', contains('first upload of a new app must be made in Play Console'), reason: output(r));
  });

  test('a refused key mentions revocation and the clock, and stops before the Play API', () async {
    routes['POST /token'] = (400, {'error': 'invalid_grant', 'error_description': 'Invalid JWT Signature.'});
    final r = await validate();
    expect(r.exitCode, 1, reason: output(r));
    expect('${r.stdout}', contains('invalid_grant'));
    expect('${r.stdout}', contains('clock'));
    expect(requests, hasLength(1));
  });

  test('FRK_PLAY_SERVICE_ACCOUNT and --credentials are used before the store, and loose keys are refused', () async {
    final other = File(p.join(s.root, 'ci-key.json'))
      ..writeAsStringSync(File(p.join(s.frkHome, 'teams', 'acme', 'google', 'sa.json')).readAsStringSync());
    Process.runSync('chmod', ['644', other.path]);
    var r = await validate([], {'FRK_PLAY_SERVICE_ACCOUNT': other.path});
    expect(r.exitCode, 1);
    expect('${r.stderr}', contains('can be read by other users'));
    Process.runSync('chmod', ['600', other.path]);
    r = await validate([], {'FRK_PLAY_SERVICE_ACCOUNT': other.path});
    expect('${r.stdout}', contains('FRK_PLAY_SERVICE_ACCOUNT: ${other.path}'), reason: output(r));
    r = await validate(['--credentials', other.path]);
    expect('${r.stdout}', contains('--credentials: ${other.path}'), reason: output(r));
  });

  test('without android.play it says how to set it up', () async {
    s.write('release.yaml', 'app: demo\ntargets: [android]\nandroid:\n  application_id: $_package\n');
    final r = await validate();
    expect(r.exitCode, 1);
    expect('${r.stderr}', contains('frk keys import google --team'));
  });

  test('a plain-http API address that is not loopback is refused', () async {
    final r = await validate([], {'FRK_PLAY_API_URL': 'http://example.com/'});
    expect(r.exitCode, 1);
    expect('${r.stderr}', contains('must be an https: address'));
  });

  group('frk publish google tracks', () {
    String releasesPath(String track) => 'GET /androidpublisher/v3/applications/$_package/tracks/$track/releases';

    setUp(() {
      routes[releasesPath('internal')] = (
        200,
        {
          'releases': [
            {
              'releaseName': '1.5.0-rc1',
              'activeArtifacts': [
                {'versionCode': 150}
              ],
              'releaseLifecycleState': 'RELEASE_LIFECYCLE_STATE_PUBLISHED'
            }
          ]
        }
      );
      routes[releasesPath('alpha')] = (200, {});
      routes[releasesPath('beta')] = (200, {'releases': []});
      routes[releasesPath('production')] = (
        200,
        {
          'releases': [
            {
              'releaseName': '1.4.0',
              'activeArtifacts': [
                {'versionCode': 140}
              ],
              'releaseLifecycleState': 'RELEASE_LIFECYCLE_STATE_IN_REVIEW'
            },
            {
              'releaseName': '1.3.2',
              'activeArtifacts': [
                {'versionCode': 132}
              ],
              'releaseLifecycleState': 'RELEASE_LIFECYCLE_STATE_PUBLISHED'
            },
          ]
        }
      );
      routes[releasesPath('qa-team')] = (200, {'releases': []});
    });

    test('lists the standard tracks in order without opening an edit', () async {
      final r = await run(['publish', 'google', 'tracks']);
      expect(r.exitCode, 0, reason: output(r));
      final out = '${r.stdout}';
      expect(out, contains('internal:\n    published: 1.5.0-rc1 (version code 150)'));
      expect(out,
          contains('production:\n    in review: 1.4.0 (version code 140)\n    published: 1.3.2 (version code 132)'));
      expect(out, contains('alpha: no releases'));
      expect(out.indexOf('internal'), lessThan(out.indexOf('production:')));
      expect(requests.where((q) => q.contains('/edits')), isEmpty);
      expectNoSecrets(r);
    });

    test('--track adds a custom track; an unknown one is reported, --json', () async {
      routes.remove(releasesPath('qa-team'));
      final r = await run(['publish', 'google', 'tracks', '--track', 'qa-team', '--json']);
      expect(r.exitCode, 0, reason: output(r));
      final tracks = (jsonDecode('${r.stdout}') as Map)['tracks'] as List;
      expect([for (final t in tracks) (t as Map)['track']], ['internal', 'alpha', 'beta', 'production', 'qa-team']);
      expect(tracks.last, {'track': 'qa-team', 'exists': false, 'releases': []});
      expect(((tracks.first as Map)['releases'] as List).single, {
        'name': '1.5.0-rc1',
        'state': 'published',
        'version_codes': ['150']
      });
    });

    test('an unknown app is an error, not a list of missing tracks', () async {
      for (final t in ['internal', 'alpha', 'beta', 'production']) {
        routes[releasesPath(t)] = (
          404,
          {
            'error': {'code': 404, 'status': 'NOT_FOUND', 'message': 'Package not found: $_package.'}
          }
        );
      }
      final r = await run(['publish', 'google', 'tracks', '--json']);
      expect(r.exitCode, isNot(0));
      expect('${r.stderr}', contains('first upload of a new app must be made in Play Console'), reason: output(r));
    });

    test('a permission error is explained', () async {
      routes[releasesPath('internal')] = (
        403,
        {
          'error': {'code': 403, 'message': 'The caller does not have permission'}
        }
      );
      final r = await run(['publish', 'google', 'tracks']);
      expect(r.exitCode, isNot(0));
      expect('${r.stderr}', contains('Users and permissions'), reason: output(r));
    });
  });
}
