// `frk publish google auth validate` against a local fake of Google's token
// endpoint and the Android Publisher API.
@TestOn('mac-os || linux')
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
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

  /// Routes that answer by code, checked before [routes]: status, body (null
  /// for none) and extra headers, or null to drop the connection unanswered.
  late Map<String, (int, Object?, Map<String, String>)? Function(HttpRequest req, List<int> body)> handlers;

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
    handlers = {};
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
      final raw = await req.fold<List<int>>([], (all, chunk) => all..addAll(chunk));
      final body = req.uri.path.startsWith('/upload')
          ? 'bytes=${raw.length} sha256=${sha256.convert(raw)}'
          : utf8.decode(raw, allowMalformed: true);
      final key = '${req.method} ${req.uri.path}';
      final range = req.headers.value('content-range');
      requests.add('$key auth=${req.headers.value('authorization') ?? '-'} query=${req.uri.query}'
          '${range == null ? '' : ' range=$range'} body=$body');
      final handler = handlers[key];
      final (int, Object?, Map<String, String>)? route;
      if (handler != null) {
        route = handler(req, raw);
        if (route == null) {
          // A dropped connection: no status line at all.
          final socket = await req.response.detachSocket(writeHeaders: false);
          socket.destroy();
          return;
        }
      } else {
        final r = routes[key] ??
            (
              404,
              {
                'error': {'code': 404, 'message': 'no route $key'}
              }
            );
        route = (r.$1, r.$2, const {});
      }
      req.response.statusCode = route.$1;
      route.$3.forEach(req.response.headers.set);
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
    expect(token,
        startsWith('POST /token auth=- query= body=grant_type=urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Ajwt-bearer'));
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

  group('frk publish google upload', () {
    const tag = 'v1.0.0';
    const aabName = 'demo-1.0.0+7-android.aab';
    late String aabSha;
    late String edits;
    late List<int> received;
    Map<String, Object?>? uploadResult;

    /// What the next upload pieces get: an HTTP status, or 0 to drop the
    /// connection.
    late List<int> chunkFailures;

    /// A signed app bundle for $_package in dist/v1.0.0/, with SHA256SUMS and a
    /// manifest, so it passes `frk verify`.
    void makeRelease() {
      final work = Directory(p.join(s.root, 'aab'))..createSync();
      final manifest = File(p.join(work.path, 'base', 'manifest', 'AndroidManifest.xml'))
        ..parent.createSync(recursive: true);
      manifest.writeAsBytesSync([0x0a, 0x12, 7, ...'package'.codeUnits, 0x1a, _package.length, ..._package.codeUnits]);
      File(p.join(work.path, 'base', 'dex', 'classes.dex'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('dex');
      final aab = p.join(work.path, aabName);
      var r = Process.runSync('zip', ['-qr', aab, 'base'], workingDirectory: work.path);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      final env = {'KS_PASSWORD': 'test-store-password'};
      final ks = p.join(work.path, 'upload.p12');
      r = Process.runSync(
          'keytool',
          [
            '-genkeypair',
            '-keystore',
            ks,
            '-storetype',
            'PKCS12',
            '-alias',
            'upload',
            '-keyalg',
            'RSA',
            '-keysize',
            '2048',
            '-validity',
            '3650',
            '-dname',
            'CN=frk test upload',
            '-storepass:env',
            'KS_PASSWORD',
            '-keypass:env',
            'KS_PASSWORD'
          ],
          environment: env);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      r = Process.runSync('jarsigner', ['-keystore', ks, '-storepass:env', 'KS_PASSWORD', aab, 'upload'],
          environment: env);
      expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');

      final dist = Directory(p.join(s.repo, 'dist', tag))..createSync(recursive: true);
      final dest = File(aab).copySync(p.join(dist.path, aabName));
      final bytes = dest.readAsBytesSync();
      aabSha = sha256.convert(bytes).toString();
      File(p.join(dist.path, 'SHA256SUMS')).writeAsStringSync('$aabSha  $aabName\n');
      File(p.join(dist.path, 'release-manifest.json')).writeAsStringSync(jsonEncode({
        'schemaVersion': 1,
        'app': 'demo',
        'version': '1.0.0',
        'build': 7,
        'tag': tag,
        'artifacts': [
          {'file': aabName, 'target': 'android', 'size': bytes.length, 'sha256': aabSha, 'applicationId': _package}
        ],
      }));
    }

    setUp(() {
      makeRelease();
      edits = '/androidpublisher/v3/applications/$_package/edits';
      routes['GET $edits/edit-1/tracks'] = (
        200,
        {
          'tracks': [
            {
              'track': 'production',
              'releases': [
                {
                  'name': '0.9.0',
                  'versionCodes': ['6'],
                  'status': 'completed'
                }
              ]
            },
            {
              'track': 'internal',
              'releases': [
                {
                  'name': '0.9.0',
                  'versionCodes': ['6'],
                  'status': 'completed'
                }
              ]
            },
          ]
        }
      );
      // Google's resumable upload: a session, then pieces until all arrived.
      received = [];
      uploadResult = null;
      chunkFailures = [];
      handlers['POST /upload$edits/edit-1/bundles'] = (req, body) {
        if (req.uri.queryParameters['uploadType'] != 'resumable') return (400, {'error': 'resumable only'}, const {});
        expect(
            req.headers.value('x-upload-content-length'), '${File(p.join(s.repo, 'dist', tag, aabName)).lengthSync()}');
        received = [];
        return (200, null, {'location': '${base()}/upload/session/s1'});
      };
      handlers['PUT /upload/session/s1'] = (req, body) {
        final m = RegExp(r'^bytes (\*|(\d+)-(\d+))/(\d+)$').firstMatch(req.headers.value('content-range')!)!;
        final total = int.parse(m[4]!);
        if (m[1] != '*') {
          if (chunkFailures.isNotEmpty) {
            final fail = chunkFailures.removeAt(0);
            if (fail == 0) return null;
            return (
              fail,
              {
                'error': {'code': fail, 'message': 'backend error'}
              },
              const {}
            );
          }
          expect(int.parse(m[2]!), received.length, reason: 'pieces follow what arrived');
          received.addAll(body);
        }
        if (received.length < total) {
          return (308, null, received.isEmpty ? const {} : {'range': 'bytes=0-${received.length - 1}'});
        }
        return (200, uploadResult ?? {'versionCode': 7, 'sha256': sha256.convert(received).toString()}, const {});
      };
      final releases = '/androidpublisher/v3/applications/$_package/tracks';
      for (final t in ['internal', 'alpha', 'beta']) {
        routes['GET $releases/$t/releases'] = (200, {});
      }
      routes['PUT $edits/edit-1/tracks/internal'] = (200, {});
      routes['PUT $edits/edit-1/tracks/production'] = (200, {});
      routes['POST $edits/edit-1:commit'] = (200, {'id': 'edit-1'});
    });

    List<String> paths() => [for (final r in requests.skip(1)) r.split(' auth=').first];

    Map<String, Object?> trackUpdate(String track) =>
        jsonDecode(requests.singleWhere((r) => r.startsWith('PUT $edits/edit-1/tracks/$track')).split(' body=').last)
            as Map<String, Object?>;

    test('--dry-run verifies and shows the plan without opening an edit', () async {
      final releases = '/androidpublisher/v3/applications/$_package/tracks';
      for (final t in ['internal', 'alpha', 'beta', 'production']) {
        routes['GET $releases/$t/releases'] = (200, {});
      }
      routes['GET $releases/internal/releases'] = (
        200,
        {
          'releases': [
            {
              'releaseName': '0.9.0',
              'activeArtifacts': [
                {'versionCode': 6}
              ],
              'releaseLifecycleState': 'RELEASE_LIFECYCLE_STATE_PUBLISHED'
            }
          ]
        }
      );
      var r = await run(['publish', 'google', 'upload', tag, '--dry-run']);
      expect(r.exitCode, 0, reason: output(r));
      expect('${r.stdout}', contains('v1.0.0 verified.'));
      expect('${r.stdout}', contains('version code: 7'));
      expect('${r.stdout}', contains('now on track: 0.9.0 (published, version code 6)'));
      expect('${r.stdout}', contains('no edit was opened'));
      expect(requests.where((q) => q.contains('/edits')), isEmpty);
      expectNoSecrets(r);

      // A version code already on any track is caught in the dry run too.
      routes['GET $releases/beta/releases'] = (
        200,
        {
          'releases': [
            {
              'activeArtifacts': [
                {'versionCode': 7}
              ],
              'releaseLifecycleState': 'RELEASE_LIFECYCLE_STATE_PUBLISHED'
            }
          ]
        }
      );
      r = await run(['publish', 'google', 'upload', tag, '--dry-run']);
      expect('${r.stderr}', contains('version code 7 is already on Google Play'), reason: output(r));
    });

    test('uploads the verified bundle to internal, updates the track and commits', () async {
      final r = await run(['publish', 'google', 'upload', tag, '--yes']);
      expect(r.exitCode, 0, reason: output(r));
      final releases = '/androidpublisher/v3/applications/$_package/tracks';
      expect(paths(), [
        for (final t in ['internal', 'alpha', 'beta', 'production']) 'GET $releases/$t/releases',
        'POST $edits',
        'GET $edits/edit-1/tracks',
        'POST /upload$edits/edit-1/bundles',
        'PUT /upload/session/s1',
        'PUT $edits/edit-1/tracks/internal',
        'POST $edits/edit-1:commit',
      ]);
      final upload = requests.singleWhere((r) => r.startsWith('PUT /upload/session'));
      expect(upload, contains('sha256=$aabSha'));
      expect(sha256.convert(received).toString(), aabSha);
      expect(trackUpdate('internal')['releases'], [
        {
          'name': '1.0.0',
          'versionCodes': ['7'],
          'status': 'completed'
        }
      ]);
      expect('${r.stdout}', contains('is on the internal track as completed'));
      expectNoSecrets(r);
    });

    test('a staged rollout keeps the completed release users already have, and adds release notes', () async {
      final notes = File(p.join(s.root, 'notes.txt'))..writeAsStringSync('Faster start-up.\n');
      final r = await run([
        'publish',
        'google',
        'upload',
        tag,
        '--track',
        'production',
        '--rollout',
        '10',
        '--release-notes',
        notes.path,
        '--confirm-production',
        _package,
      ]);
      expect(r.exitCode, 0, reason: output(r));
      expect(trackUpdate('production')['releases'], [
        {
          'name': '1.0.0',
          'versionCodes': ['7'],
          'status': 'inProgress',
          'userFraction': 0.1,
          'releaseNotes': [
            {'language': 'en-US', 'text': 'Faster start-up.'}
          ]
        },
        {
          'name': '0.9.0',
          'versionCodes': ['6'],
          'status': 'completed'
        },
      ]);
    });

    test('without --release-notes, the notes in store/ go with the upload in every language', () async {
      s.write('store/store.yaml', 'schema_version: 1\n');
      s.write('store/google/en-US/release_notes.txt', 'Faster start-up.\n');
      s.write('store/google/de-DE/release_notes.txt', 'Schnellerer Start.\n');
      var r = await run(['publish', 'google', 'upload', tag, '--yes']);
      expect(r.exitCode, 0, reason: output(r));
      expect('${r.stdout}', contains('de-DE (18 characters), en-US (16 characters), from store/google'));
      expect(
          (trackUpdate('internal')['releases'] as List).single,
          containsPair('releaseNotes', [
            {'language': 'de-DE', 'text': 'Schnellerer Start.'},
            {'language': 'en-US', 'text': 'Faster start-up.'},
          ]));

      requests.clear();
      s.write('store/google/en-US/release_notes.txt', '${'x' * 501}\n');
      r = await run(['publish', 'google', 'upload', tag, '--yes']);
      expect(r.exitCode, isNot(0));
      expect('${r.stderr}', contains('501 characters, Google Play allows 500'), reason: output(r));
      expect(requests, isEmpty, reason: 'refused before contacting Play');
    });

    test('production needs --confirm-production with the application ID; --yes is not enough', () async {
      var r = await run(['publish', 'google', 'upload', tag, '--track', 'production', '--yes']);
      expect(r.exitCode, isNot(0));
      expect('${r.stderr}', contains('--confirm-production $_package'));
      r = await run(['publish', 'google', 'upload', tag, '--track', 'production', '--confirm-production', 'com.other']);
      expect(r.exitCode, isNot(0));
      expect(requests.where((r) => r.contains('/edits')), isEmpty, reason: 'refused before opening an edit');
    });

    test('a form-factor production track needs production confirmation too', () async {
      final r = await run(['publish', 'google', 'upload', tag, '--track', 'wear:production', '--yes']);
      expect(r.exitCode, isNot(0));
      expect('${r.stderr}', contains('--confirm-production $_package'), reason: output(r));
      expect(requests.where((q) => q.contains('/edits')), isEmpty);
    });

    test('an empty standard track that Play does not list is still uploaded to', () async {
      routes['PUT $edits/edit-1/tracks/beta'] = (200, {});
      final r = await run(['publish', 'google', 'upload', tag, '--track', 'beta', '--yes']);
      expect(r.exitCode, 0, reason: output(r));
      expect(trackUpdate('beta')['releases'], [
        {
          'name': '1.0.0',
          'versionCodes': ['7'],
          'status': 'completed'
        }
      ]);
    });

    test('a track Play does not have is refused before uploading', () async {
      final r = await run(['publish', 'google', 'upload', tag, '--track', 'qa-team', '--yes']);
      expect(r.exitCode, isNot(0));
      expect('${r.stderr}', contains("no 'qa-team' track"), reason: output(r));
      expect(requests.where((q) => q.contains('/edits')), isEmpty, reason: 'refused before opening an edit');
    });

    test('a release that fails frk verify is never sent', () async {
      File(p.join(s.repo, 'dist', tag, aabName)).writeAsStringSync('tampered');
      final r = await run(['publish', 'google', 'upload', tag, '--yes']);
      expect(r.exitCode, isNot(0));
      expect('${r.stderr}', contains('did not pass frk verify'));
      expect(requests, isEmpty);
    });

    test('a version code already on Play is refused before uploading', () async {
      routes['GET $edits/edit-1/tracks'] = (
        200,
        {
          'tracks': [
            {
              'track': 'beta',
              'releases': [
                {
                  'name': '1.0.0',
                  'versionCodes': ['7'],
                  'status': 'completed'
                }
              ]
            }
          ]
        }
      );
      final r = await run(['publish', 'google', 'upload', tag, '--yes']);
      expect(r.exitCode, isNot(0));
      expect('${r.stderr}', contains('version code 7 is already on Google Play'));
      expect(paths().last, 'DELETE $edits/edit-1');
    });

    test('a bundle Google received differently is not committed and the edit is discarded', () async {
      uploadResult = {'versionCode': 7, 'sha256': '0' * 64};
      final r = await run(['publish', 'google', 'upload', tag, '--yes']);
      expect(r.exitCode, isNot(0));
      expect('${r.stderr}', contains('Google Play received a bundle with SHA-256'));
      expect(requests.where((r) => r.contains(':commit') || r.startsWith('PUT $edits')), isEmpty);
      expect(paths().last, 'DELETE $edits/edit-1');
    });

    test('commits without cancelling changes in review, unless --cancel-in-review', () async {
      var r = await run(['publish', 'google', 'upload', tag, '--yes']);
      expect(r.exitCode, 0, reason: output(r));
      expect(
          requests.singleWhere((q) => q.contains(':commit')), contains('changesInReviewBehavior=ERROR_IF_IN_REVIEW'));

      requests.clear();
      routes['POST $edits/edit-1:commit'] = (
        400,
        {
          'error': {'code': 400, 'status': 'FAILED_PRECONDITION', 'message': 'CHANGES_ALREADY_IN_REVIEW'}
        }
      );
      r = await run(['publish', 'google', 'upload', tag, '--yes']);
      expect(r.exitCode, isNot(0));
      expect('${r.stderr}', contains('--cancel-in-review'), reason: output(r));

      requests.clear();
      routes['POST $edits/edit-1:commit'] = (200, {'id': 'edit-1'});
      r = await run(['publish', 'google', 'upload', tag, '--yes', '--cancel-in-review']);
      expect(r.exitCode, 0, reason: output(r));
      expect(requests.singleWhere((q) => q.contains(':commit')),
          contains('changesInReviewBehavior=CANCEL_IN_REVIEW_AND_SUBMIT'));
    });

    test('a failed commit discards the edit and does not claim success', () async {
      routes['POST $edits/edit-1:commit'] = (
        400,
        {
          'error': {'code': 400, 'message': 'Changes cannot be sent for review automatically.'}
        }
      );
      final r = await run(['publish', 'google', 'upload', tag, '--yes']);
      expect(r.exitCode, isNot(0));
      expect('${r.stderr}', contains('Changes cannot be sent for review automatically'));
      expect('${r.stdout}', isNot(contains('is on the internal track')));
      expect(paths().last, 'DELETE $edits/edit-1');
    });

    /// The recovery records in dist/v1.0.0/publish/, oldest first.
    List<Map<String, Object?>> records() {
      final dir = Directory(p.join(s.repo, 'dist', tag, 'publish'));
      if (!dir.existsSync()) return [];
      String key(File f) => f.path.replaceFirst('Z.json', 'Z-1.json');
      final files = dir.listSync().whereType<File>().toList()..sort((a, b) => key(a).compareTo(key(b)));
      return [for (final f in files) jsonDecode(f.readAsStringSync()) as Map<String, Object?>];
    }

    List<String> steps(Map<String, Object?> record) =>
        [for (final s in record['steps'] as List) (s as Map)['status'] as String];

    void onTrack(String track, int versionCode) {
      routes['GET /androidpublisher/v3/applications/$_package/tracks/$track/releases'] = (
        200,
        {
          'releases': [
            {
              'releaseName': '1.0.0',
              'activeArtifacts': [
                {'versionCode': versionCode}
              ],
              'releaseLifecycleState': 'RELEASE_LIFECYCLE_STATE_PUBLISHED'
            }
          ]
        }
      );
    }

    test('sends the bundle in pieces and keeps a record without secrets or paths', () async {
      final r = await run(['publish', 'google', 'upload', tag, '--yes'], {'FRK_PLAY_UPLOAD_CHUNK_BYTES': '700'});
      expect(r.exitCode, 0, reason: output(r));
      final pieces = requests.where((q) => q.startsWith('PUT /upload/session/s1')).toList();
      expect(pieces.length, greaterThan(1));
      expect(pieces.first, contains('range=bytes 0-699/'));
      expect(sha256.convert(received).toString(), aabSha);

      final record = records().single;
      expect(record, containsPair('provider', 'google-play'));
      expect(record, containsPair('track', 'internal'));
      expect(record, containsPair('versionCode', 7));
      expect(record, containsPair('sha256', aabSha));
      expect(record, containsPair('status', 'committed'));
      expect(steps(record), ['uploading', 'uploaded', 'committing', 'committed']);
      final text = jsonEncode(record);
      expect(text, isNot(contains('ya29')));
      expect(text, isNot(contains(s.root)), reason: 'no absolute paths');
      expect(text, isNot(contains('127.0.0.1')), reason: 'no host names');

      // The record does not upset frk verify.
      final v = s.frk(['verify', tag]);
      expect(v.exitCode, 0, reason: '${v.stdout}${v.stderr}');
    });

    test('a failed piece is not resent blindly: frk asks what arrived and carries on', () async {
      chunkFailures = [503, 0];
      final r = await run(['publish', 'google', 'upload', tag, '--yes'], {'FRK_PLAY_UPLOAD_CHUNK_BYTES': '700'});
      expect(r.exitCode, 0, reason: output(r));
      final statusChecks = requests.where((q) => q.contains('range=bytes */')).toList();
      expect(statusChecks, hasLength(2), reason: 'one check after the 503, one after the dropped connection');
      expect(sha256.convert(received).toString(), aabSha);
    });

    test('a refused upload session is not used, and nothing is committed', () async {
      handlers['POST /upload$edits/edit-1/bundles'] =
          (req, body) => (200, null, {'location': 'https://evil.example/s'});
      final r = await run(['publish', 'google', 'upload', tag, '--yes']);
      expect(r.exitCode, isNot(0));
      expect('${r.stderr}', contains('upload session on another address'), reason: output(r));
      expect(requests.where((q) => q.contains(':commit')), isEmpty);
      expect(records().single, containsPair('status', 'failed'));
    });

    test('an expired edit is reopened once and the upload carries on without asking again', () async {
      var calls = 0;
      handlers['PUT $edits/edit-1/tracks/internal'] = (req, body) => ++calls == 1
          ? (
              400,
              {
                'error': {'code': 400, 'status': 'FAILED_PRECONDITION', 'message': 'This Edit has been deleted.'}
              },
              const {}
            )
          : (200, <String, Object?>{}, const {});
      final r = await run(['publish', 'google', 'upload', tag, '--yes']);
      expect(r.exitCode, 0, reason: output(r));
      expect('${r.stdout}', contains('opening a new one and uploading again'));
      expect(requests.where((q) => q.startsWith('POST $edits ')), hasLength(2));
      expect(requests.where((q) => q.contains(':commit')), hasLength(1));
      expect(steps(records().single), containsAllInOrder(['edit expired', 'edit opened', 'committed']));
    });

    test('a dropped commit is checked on the track: done if the version is there', () async {
      handlers['POST $edits/edit-1:commit'] = (req, body) {
        onTrack('internal', 7);
        return null;
      };
      final r = await run(['publish', 'google', 'upload', tag, '--yes']);
      expect(r.exitCode, 0, reason: output(r));
      expect('${r.stdout}', contains('checking the internal track'));
      expect('${r.stdout}', contains('is on the internal track'));
      expect(steps(records().single), ['uploading', 'uploaded', 'committing', 'checking', 'committed']);
    });

    test('a dropped commit that did not apply is reported, and a re-run is safe', () async {
      handlers['POST $edits/edit-1:commit'] = (req, body) => null;
      var r = await run(['publish', 'google', 'upload', tag, '--yes']);
      expect(r.exitCode, isNot(0));
      expect('${r.stderr}', contains('Run the same command again'), reason: output(r));
      expect(records().single, containsPair('status', 'interrupted'));

      // Google applied it after all: the re-run sees it and sends nothing.
      onTrack('internal', 7);
      requests.clear();
      r = await run(['publish', 'google', 'upload', tag, '--yes']);
      expect(r.exitCode, 0, reason: output(r));
      expect('${r.stdout}', contains('did reach Google Play'));
      expect('${r.stdout}', contains('already on the internal track (published); nothing to upload'));
      expect(requests.where((q) => q.contains('/edits') || q.contains('/upload')), isEmpty);
      expect(records().single, containsPair('status', 'committed'));
    });

    test('a dry run reports a recovered upload but leaves its record alone', () async {
      // Regression: --dry-run marked the earlier record committed.
      handlers['POST $edits/edit-1:commit'] = (req, body) => null;
      await run(['publish', 'google', 'upload', tag, '--yes']);
      final file = Directory(p.join(s.repo, 'dist', tag, 'publish')).listSync().whereType<File>().single;
      final before = file.readAsStringSync();
      onTrack('internal', 7);
      final r = await run(['publish', 'google', 'upload', tag, '--dry-run']);
      expect(r.exitCode, 0, reason: output(r));
      expect('${r.stdout}', contains('did reach Google Play'));
      expect(file.readAsStringSync(), before, reason: 'a dry run writes nothing');
    });

    test('a re-run after an interrupted commit that never applied uploads again', () async {
      handlers['POST $edits/edit-1:commit'] = (req, body) => null;
      await run(['publish', 'google', 'upload', tag, '--yes']);
      handlers.remove('POST $edits/edit-1:commit');
      final r = await run(['publish', 'google', 'upload', tag, '--yes']);
      expect(r.exitCode, 0, reason: output(r));
      expect('${r.stdout}', contains('stopped while interrupted'));
      expect(records().map((x) => x['status']), ['interrupted', 'committed']);
    });

    test('bad options are refused before contacting Play', () async {
      for (final args in [
        ['--rollout', '100'],
        ['--rollout', '5', '--draft'],
        ['--track', 'bad track'],
      ]) {
        final r = await run(['publish', 'google', 'upload', tag, '--yes', ...args]);
        expect(r.exitCode, isNot(0), reason: '$args');
      }
      final long = File(p.join(s.root, 'long.txt'))..writeAsStringSync('x' * 501);
      final r = await run(['publish', 'google', 'upload', tag, '--yes', '--release-notes', long.path]);
      expect('${r.stderr}', contains('500 characters'));
      expect(requests, isEmpty);
    });
  });

  group('frk publish google promote and rollout', () {
    late String edits;
    late List<Object?> tracks;
    late Map<String, List<Object?>> pending;

    /// Commits the pending track updates into [tracks].
    void applyPending() {
      for (final e in pending.entries) {
        tracks.removeWhere((t) => (t as Map)['track'] == e.key);
        tracks.add({'track': e.key, 'releases': e.value});
      }
      pending = {};
    }

    setUp(() {
      edits = '/androidpublisher/v3/applications/$_package/edits';
      tracks = [
        {
          'track': 'internal',
          'releases': [
            {
              'name': '1.1.0',
              'versionCodes': ['11'],
              'status': 'completed',
              'releaseNotes': [
                {'language': 'en-US', 'text': 'New.'}
              ]
            }
          ]
        },
        {
          'track': 'production',
          'releases': [
            {
              'name': '1.0.1',
              'versionCodes': ['10'],
              'status': 'inProgress',
              'userFraction': 0.2
            },
            {
              'name': '1.0.0',
              'versionCodes': ['9'],
              'status': 'completed'
            },
          ]
        },
      ];
      routes['GET $edits/edit-1/tracks'] = (200, {'tracks': tracks});
      // Track updates wait in the edit until it is committed, as on Play.
      pending = {};
      for (final t in ['internal', 'beta', 'production']) {
        handlers['PUT $edits/edit-1/tracks/$t'] = (req, body) {
          pending[t] = (jsonDecode(utf8.decode(body)) as Map)['releases'] as List;
          return (200, <String, Object?>{}, const {});
        };
      }
      handlers['POST $edits/edit-1:commit'] = (req, body) {
        applyPending();
        return (200, {'id': 'edit-1'}, const {});
      };
    });

    List<Object?> releasesSent(String track) =>
        (jsonDecode(requests.singleWhere((r) => r.startsWith('PUT $edits/edit-1/tracks/$track')).split(' body=').last)
            as Map)['releases'] as List;

    bool committed() => requests.any((r) => r.contains(':commit'));

    test('promote copies the newest completed release, with its notes, and commits', () async {
      final r = await run(['publish', 'google', 'promote', '--from', 'internal', '--to', 'beta', '--yes']);
      expect(r.exitCode, 0, reason: output(r));
      expect(releasesSent('beta'), [
        {
          'name': '1.1.0',
          'versionCodes': ['11'],
          'status': 'completed',
          'releaseNotes': [
            {'language': 'en-US', 'text': 'New.'}
          ]
        }
      ]);
      expect(committed(), isTrue);
    });

    test('promote to production as a staged rollout keeps the completed release and needs confirming', () async {
      var r = await run(
          ['publish', 'google', 'promote', '--from', 'internal', '--to', 'production', '--rollout', '5', '--yes']);
      expect(r.exitCode, isNot(0));
      expect('${r.stderr}', contains('--confirm-production'));
      expect(committed(), isFalse);
      r = await run([
        'publish',
        'google',
        'promote',
        '--from',
        'internal',
        '--to',
        'production',
        '--rollout',
        '5',
        '--confirm-production',
        _package,
      ]);
      expect(r.exitCode, 0, reason: output(r));
      final sent = releasesSent('production');
      expect(sent, hasLength(2));
      expect((sent[0] as Map)['status'], 'inProgress');
      expect((sent[0] as Map)['userFraction'], 0.05);
      expect((sent[1] as Map)['name'], '1.0.0');
      expect('${r.stdout}', contains('replaces: 1.0.1 (inProgress at 20%, version code 10)'));
    });

    test('promote and rollout --dry-run open no edit', () async {
      final releases = '/androidpublisher/v3/applications/$_package/tracks';
      for (final t in ['internal', 'alpha', 'beta', 'production']) {
        routes['GET $releases/$t/releases'] = (200, {});
      }
      var r = await run(['publish', 'google', 'promote', '--from', 'internal', '--to', 'beta', '--dry-run']);
      expect(r.exitCode, 0, reason: output(r));
      expect('${r.stdout}', contains('internal now: no releases'));
      r = await run(['publish', 'google', 'rollout', '--complete', '--dry-run']);
      expect(r.exitCode, 0, reason: output(r));
      expect('${r.stdout}', contains('production now'));
      expect(requests.where((q) => q.contains('/edits')), isEmpty);
    });

    test('a production change that cannot be confirmed is refused before opening an edit', () async {
      for (final args in [
        ['rollout', '--halt', '--yes'],
        ['rollout', 'wear:production', '--halt', '--yes'],
        ['promote', '--from', 'internal', '--to', 'automotive:production', '--yes'],
      ]) {
        final r = await run(['publish', 'google', ...args]);
        expect(r.exitCode, isNot(0), reason: '$args');
        expect('${r.stderr}', contains('--confirm-production'), reason: '$args');
      }
      expect(requests.where((q) => q.contains('/edits')), isEmpty);
    });

    test('promote refuses a release sharing any single version code with the target', () async {
      final internal = ((tracks[0] as Map)['releases'] as List)[0] as Map;
      internal['versionCodes'] = ['11', '9'];
      final r = await run([
        'publish',
        'google',
        'promote',
        '--from',
        'internal',
        '--to',
        'production',
        '--rollout',
        '10',
        '--confirm-production',
        _package
      ]);
      expect(r.exitCode, isNot(0));
      expect('${r.stderr}', contains('version code 9 is already on the production track'), reason: output(r));
      expect(committed(), isFalse);
    });

    test('promote to a track Play does not have is refused without committing', () async {
      final r = await run(['publish', 'google', 'promote', '--from', 'internal', '--to', 'qa-team', '--yes']);
      expect(r.exitCode, isNot(0));
      expect('${r.stderr}', contains("no 'qa-team' track"), reason: output(r));
      expect(committed(), isFalse);
    });

    test('rollout raises, halts, resumes and completes the staged release', () async {
      final confirm = ['--confirm-production', _package];
      var r = await run(['publish', 'google', 'rollout', '--percent', '50', ...confirm]);
      expect(r.exitCode, 0, reason: output(r));
      expect(releasesSent('production'), [
        {
          'name': '1.0.1',
          'versionCodes': ['10'],
          'status': 'inProgress',
          'userFraction': 0.5
        },
        {
          'name': '1.0.0',
          'versionCodes': ['9'],
          'status': 'completed'
        },
      ]);

      requests.clear();
      r = await run(['publish', 'google', 'rollout', 'production', '--halt', ...confirm]);
      expect(r.exitCode, 0, reason: output(r));
      expect((releasesSent('production')[0] as Map)['status'], 'halted');

      requests.clear();
      r = await run(['publish', 'google', 'rollout', '--complete', ...confirm]);
      expect(r.exitCode, 0, reason: output(r));
      expect(releasesSent('production'), [
        {
          'name': '1.0.1',
          'versionCodes': ['10'],
          'status': 'completed'
        }
      ]);
      expect('${r.stdout}', contains('replaces: 1.0.0 (completed, version code 9)'));
    });

    test('a country-limited rollout: complete drops the limit, halt is refused', () async {
      final confirm = ['--confirm-production', _package];
      final staged = ((tracks[1] as Map)['releases'] as List)[0] as Map;
      staged['countryTargeting'] = {
        'countries': ['AU', 'NZ'],
        'includeRestOfWorld': false
      };
      final original = jsonDecode(jsonEncode(tracks)) as List<Object?>;
      var r = await run(['publish', 'google', 'rollout', '--halt', ...confirm]);
      expect(r.exitCode, isNot(0));
      expect('${r.stderr}', contains('limited to certain countries'), reason: output(r));
      expect(committed(), isFalse);

      requests.clear();
      r = await run(['publish', 'google', 'rollout', '--complete', ...confirm]);
      expect(r.exitCode, 0, reason: output(r));
      expect(releasesSent('production'), [
        {
          'name': '1.0.1',
          'versionCodes': ['10'],
          'status': 'completed'
        }
      ]);
      expect('${r.stdout}', contains('the country limit is removed'));

      // Back to the country-limited staged rollout (the completion committed).
      tracks
        ..clear()
        ..addAll(original);
      requests.clear();
      r = await run(['publish', 'google', 'rollout', '--percent', '50', ...confirm]);
      expect(r.exitCode, 0, reason: output(r));
      expect((releasesSent('production')[0] as Map)['countryTargeting'], isNotNull,
          reason: 'still in progress, so the limit is kept');
    });

    test('rollout refuses to reduce, to resume what is not halted, and a track with no staged release', () async {
      final confirm = ['--confirm-production', _package];
      var r = await run(['publish', 'google', 'rollout', '--percent', '10', ...confirm]);
      expect('${r.stderr}', contains('cannot be reduced'), reason: output(r));
      r = await run(['publish', 'google', 'rollout', '--resume', ...confirm]);
      expect(r.exitCode, 0, reason: 'nothing to resume is nothing to change');
      expect('${r.stdout}', contains('is not halted: it is in progress at 20%. Nothing to change.'));
      r = await run(['publish', 'google', 'rollout', 'internal', '--complete', '--yes']);
      expect('${r.stderr}', contains('no staged rollout'));
      r = await run(['publish', 'google', 'rollout', '--halt', '--complete', '--yes']);
      expect(r.exitCode, 2, reason: 'usage error');
      expect(committed(), isFalse);
    });
  });

  group('frk publish google promote and rollout: confirming the commit', () {
    late String edits;
    late List<Object?> tracks;
    late Map<String, List<Object?>> pending;
    final confirm = ['--confirm-production', _package];

    setUp(() {
      edits = '/androidpublisher/v3/applications/$_package/edits';
      tracks = [
        {
          'track': 'internal',
          'releases': [
            {
              'name': '1.1.0',
              'versionCodes': ['11'],
              'status': 'completed'
            }
          ]
        },
        {
          'track': 'production',
          'releases': [
            {
              'name': '1.0.1',
              'versionCodes': ['10'],
              'status': 'inProgress',
              'userFraction': 0.2
            },
            {
              'name': '1.0.0',
              'versionCodes': ['9'],
              'status': 'completed'
            },
          ]
        },
      ];
      routes['GET $edits/edit-1/tracks'] = (200, {'tracks': tracks});
      pending = {};
      for (final t in ['beta', 'production']) {
        handlers['PUT $edits/edit-1/tracks/$t'] = (req, body) {
          pending[t] = (jsonDecode(utf8.decode(body)) as Map)['releases'] as List;
          return (200, <String, Object?>{}, const {});
        };
      }
    });

    void apply() {
      for (final e in pending.entries) {
        tracks.removeWhere((t) => (t as Map)['track'] == e.key);
        tracks.add({'track': e.key, 'releases': e.value});
      }
      pending = {};
    }

    int commits() => requests.where((r) => r.contains(':commit')).length;

    test('after committing, the track is read back and confirmed', () async {
      handlers['POST $edits/edit-1:commit'] = (req, body) {
        apply();
        return (200, {'id': 'edit-1'}, const {});
      };
      final r = await run(['publish', 'google', 'rollout', '--percent', '50', ...confirm]);
      expect(r.exitCode, 0, reason: output(r));
      expect('${r.stdout}', contains('The production track is updated.'));
      expect(requests.where((q) => q.startsWith('POST $edits ')), hasLength(2), reason: 'a second edit to read back');
      expect(requests.where((q) => q.startsWith('DELETE $edits/edit-1')), hasLength(1),
          reason: 'only the read-back edit is discarded');
    });

    test('a track that does not match what was sent is reported, not changed again', () async {
      // Google keeps the old fraction (for example, a limit frk can't see).
      handlers['POST $edits/edit-1:commit'] = (req, body) {
        pending = {};
        return (200, {'id': 'edit-1'}, const {});
      };
      final r = await run(['publish', 'google', 'rollout', '--percent', '50', ...confirm]);
      expect(r.exitCode, 1, reason: output(r));
      expect('${r.stderr}${r.stdout}', contains('Google Play shows it differently'));
      expect('${r.stdout}', contains('expected 1.0.1 (inProgress at 50%'));
      expect(commits(), 1, reason: 'reported, not retried');
    });

    test('a dropped commit that applied is confirmed on the track', () async {
      handlers['POST $edits/edit-1:commit'] = (req, body) {
        apply();
        return null;
      };
      final r = await run(['publish', 'google', 'rollout', '--halt', ...confirm]);
      expect(r.exitCode, 0, reason: output(r));
      expect('${r.stdout}', contains('connection dropped while committing'));
      expect('${r.stdout}', contains('confirmed on Google Play after the dropped connection'));
    });

    test('a dropped promote that did not apply says so, and the re-run completes it', () async {
      handlers['POST $edits/edit-1:commit'] = (req, body) {
        pending = {};
        return null;
      };
      var r = await run(['publish', 'google', 'promote', '--from', 'internal', '--to', 'beta', '--yes']);
      expect(r.exitCode, isNot(0));
      expect('${r.stderr}', contains('the commit did not go through'), reason: output(r));

      handlers['POST $edits/edit-1:commit'] = (req, body) {
        apply();
        return (200, {'id': 'edit-1'}, const {});
      };
      r = await run(['publish', 'google', 'promote', '--from', 'internal', '--to', 'beta', '--yes']);
      expect(r.exitCode, 0, reason: output(r));

      // And once more: already there, so nothing is committed.
      requests.clear();
      r = await run(['publish', 'google', 'promote', '--from', 'internal', '--to', 'beta', '--yes']);
      expect(r.exitCode, 0, reason: output(r));
      expect('${r.stdout}', contains('The beta track already has 1.1.0'));
      expect(commits(), 0);
    });

    test('a dropped commit that left the track in a third state is reported as uncertain', () async {
      // Regression: this was reported as "did not go through: unchanged".
      handlers['POST $edits/edit-1:commit'] = (req, body) {
        final production = (tracks[1] as Map)['releases'] as List;
        (production[0] as Map)['userFraction'] = 0.3;
        pending = {};
        return null;
      };
      final r = await run(['publish', 'google', 'rollout', '--percent', '50', ...confirm]);
      expect(r.exitCode, 1, reason: output(r));
      final all = '${r.stdout}${r.stderr}';
      expect(all, contains('matches neither its earlier state nor what frk sent'));
      expect(all, contains('Google Play shows 1.0.1 (inProgress at 30%'));
      expect(all, isNot(contains('unchanged')));
      expect(all, contains('Check the track in Play Console'));
    });

    test('halting a halted rollout, or setting the same percentage, changes nothing', () async {
      final production = (tracks[1] as Map)['releases'] as List;
      (production[0] as Map)['status'] = 'halted';
      var r = await run(['publish', 'google', 'rollout', '--halt', ...confirm]);
      expect(r.exitCode, 0, reason: output(r));
      expect('${r.stdout}', contains('already halted. Nothing to change.'));
      (production[0] as Map)['status'] = 'inProgress';
      r = await run(['publish', 'google', 'rollout', '--percent', '20', ...confirm]);
      expect(r.exitCode, 0, reason: output(r));
      expect('${r.stdout}', contains('already at 20%'));
      expect(commits(), 0);
    });
  });

  group('frk publish google listing', () {
    late String edits;
    const full = 'Line one.\n\n  Indented "quoted" line with a \\ backslash.';

    setUp(() {
      edits = '/androidpublisher/v3/applications/$_package/edits';
      routes['GET $edits/edit-1/details'] = (
        200,
        {'defaultLanguage': 'en-US', 'contactEmail': 'support@example.com', 'kind': 'androidpublisher#appDetails'}
      );
      routes['GET $edits/edit-1/listings'] = (
        200,
        {
          'listings': [
            {'language': 'en-US', 'title': 'Demo', 'shortDescription': 'A demo app', 'fullDescription': full},
            {'language': 'fr-FR', 'title': 'Démo', 'shortDescription': 'Une démo'},
          ]
        }
      );
      routes['PATCH $edits/edit-1/details'] = (200, {});
      routes['PATCH $edits/edit-1/listings/en-US'] = (200, {});
      routes['PUT $edits/edit-1/listings/de-DE'] = (200, {});
      routes['POST $edits/edit-1:commit'] = (200, {'id': 'edit-1'});
    });

    String store(String rel) => File(p.join(s.repo, 'store', rel)).readAsStringSync();
    bool wrote() => requests.any((r) => r.startsWith('PATCH ') || r.startsWith('PUT ') || r.contains(':commit'));

    test('pull imports the listing exactly, then diff shows no changes, and nothing remote is written', () async {
      var r = await run(['publish', 'google', 'listing', 'pull']);
      expect(r.exitCode, 0, reason: output(r));
      expect(store('store.yaml'), contains('schema_version: 1'));
      expect(store('google/details.yaml'), 'default_language: "en-US"\ncontact_email: "support@example.com"\n');
      expect(store('google/en-US/listing.yaml'), 'title: "Demo"\nshort_description: "A demo app"\n');
      expect(store('google/en-US/full_description.txt'), '$full\n');
      expect(store('google/fr-FR/listing.yaml'), 'title: "Démo"\nshort_description: "Une démo"\n');
      expect(File(p.join(s.repo, 'store/google/fr-FR/full_description.txt')).existsSync(), isFalse);

      r = await run(['publish', 'google', 'listing', 'diff', '--json']);
      expect(r.exitCode, 0, reason: output(r));
      expect((jsonDecode('${r.stdout}') as Map)['changes'], isEmpty);
      expect(wrote(), isFalse);
    });

    test('a description saved with CRLF line endings matches Play and fits the limit', () async {
      expect((await run(['publish', 'google', 'listing', 'pull'])).exitCode, 0);
      final f = File(p.join(s.repo, 'store/google/en-US/full_description.txt'));
      f.writeAsStringSync(f.readAsStringSync().replaceAll('\n', '\r\n'));
      var r = await run(['publish', 'google', 'listing', 'diff', '--json']);
      expect(r.exitCode, 0, reason: output(r));
      expect((jsonDecode('${r.stdout}') as Map)['changes'], isEmpty);

      f.writeAsStringSync('${'x' * 4000}\r\n');
      r = await run(['publish', 'google', 'listing', 'diff']);
      expect('${r.stderr}', isNot(contains('4001')), reason: output(r));
    });

    test('pull keeps local edits unless --force', () async {
      expect((await run(['publish', 'google', 'listing', 'pull'])).exitCode, 0);
      File(p.join(s.repo, 'store/google/en-US/listing.yaml')).writeAsStringSync('title: "Mine"\n');
      var r = await run(['publish', 'google', 'listing', 'pull']);
      expect(r.exitCode, 1);
      expect('${r.stderr}', contains('store/google/en-US/listing.yaml'));
      expect(store('google/en-US/listing.yaml'), 'title: "Mine"\n');
      r = await run(['publish', 'google', 'listing', 'pull', '--force']);
      expect(r.exitCode, 0, reason: output(r));
      expect(store('google/en-US/listing.yaml'), contains('"Demo"'));
    });

    test('diff and apply send only what changed, keep what store/ does not manage, and add a language', () async {
      expect((await run(['publish', 'google', 'listing', 'pull'])).exitCode, 0);
      File(p.join(s.repo, 'store/google/en-US/listing.yaml')).writeAsStringSync('title: "Demo Pro"\n');
      File(p.join(s.repo, 'store/google/details.yaml')).writeAsStringSync('contact_email: "help@example.com"\n');
      Directory(p.join(s.repo, 'store/google/fr-FR')).deleteSync(recursive: true);
      File(p.join(s.repo, 'store/google/de-DE/listing.yaml'))
        ..parent.createSync()
        ..writeAsStringSync('title: "Demo"\nshort_description: "Eine Demo"\n');

      var r = await run(['publish', 'google', 'listing', 'diff']);
      expect(r.exitCode, 0, reason: output(r));
      final out = '${r.stdout}';
      expect(out, contains('~ details contact_email: "support@example.com" → "help@example.com"'));
      expect(out, contains('~ en-US title: "Demo" → "Demo Pro"'));
      expect(out, contains('+ de-DE short_description: "Eine Demo"'));
      expect(out, contains('= fr-FR: this language is only in Google Play (kept)'));
      expect(out, isNot(contains('short_description: "A demo app"')), reason: 'unmanaged fields are not changes');

      r = await run(['publish', 'google', 'listing', 'apply', '--dry-run']);
      expect(r.exitCode, 0, reason: output(r));
      expect(wrote(), isFalse);

      final before = requests.length;
      r = await run(['publish', 'google', 'listing', 'apply']);
      expect(r.exitCode, isNot(0));
      expect('${r.stderr}', contains('--confirm-production'));
      expect(requests.length, before, reason: 'refused before any request, so no edit is opened');

      r = await run(['publish', 'google', 'listing', 'apply', '--confirm-production', _package]);
      expect(r.exitCode, 0, reason: output(r));
      Map body(String prefix) =>
          jsonDecode(requests.singleWhere((q) => q.startsWith(prefix)).split(' body=').last) as Map;
      expect(body('PATCH $edits/edit-1/details'), {'contactEmail': 'help@example.com'});
      expect(body('PATCH $edits/edit-1/listings/en-US'), {'language': 'en-US', 'title': 'Demo Pro'});
      expect(body('PUT $edits/edit-1/listings/de-DE'),
          {'language': 'de-DE', 'title': 'Demo', 'shortDescription': 'Eine Demo'});
      expect(requests.where((q) => q.contains('fr-FR')), isEmpty, reason: 'a language missing locally is kept');
      expect(requests.where((q) => q.contains(':commit')), hasLength(1));
    });

    test('after clearing a website, setting it again is an ordinary change, not a conflict', () async {
      // Regression: apply saved the hash of "" as the baseline, so when Play
      // then left the field out, restoring a value looked like a conflict.
      final details = routes['GET $edits/edit-1/details']!.$2 as Map;
      details['contactWebsite'] = 'https://old.example.com';
      expect((await run(['publish', 'google', 'listing', 'pull'])).exitCode, 0);
      s.write('store/google/details.yaml', 'contact_email: "${details['contactEmail']}"\ncontact_website: ""\n');
      var r = await run(['publish', 'google', 'listing', 'apply', '--confirm-production', _package]);
      expect(r.exitCode, 0, reason: output(r));
      details.remove('contactWebsite'); // Google Play leaves a cleared field out

      s.write('store/google/details.yaml',
          'contact_email: "${details['contactEmail']}"\ncontact_website: "https://new.example.com"\n');
      requests.clear();
      r = await run(['publish', 'google', 'listing', 'apply', '--confirm-production', _package]);
      expect(r.exitCode, 0, reason: output(r));
      expect('${r.stdout}', isNot(contains('changed both here and in Google Play')));
      final sent = requests.singleWhere((q) => q.startsWith('PATCH $edits/edit-1/details')).split(' body=').last;
      expect(jsonDecode(sent), {'contactWebsite': 'https://new.example.com'});
    });

    test('an empty website or phone removes it; an empty email or language is refused', () async {
      (routes['GET $edits/edit-1/details']!.$2 as Map)['contactWebsite'] = 'https://old.example.com';
      s.write('store/store.yaml', 'schema_version: 1\n');
      s.write('store/google/details.yaml', 'contact_website: ""\ncontact_phone: ""\n');
      final r = await run(['publish', 'google', 'listing', 'apply', '--confirm-production', _package]);
      expect(r.exitCode, 0, reason: output(r));
      final sent = requests.singleWhere((q) => q.startsWith('PATCH $edits/edit-1/details')).split(' body=').last;
      expect(jsonDecode(sent), {'contactWebsite': ''}, reason: 'no phone on Play, so "" is no change');

      for (final bad in ['contact_email: ""', 'default_language: ""']) {
        requests.clear();
        s.write('store/google/details.yaml', '$bad\n');
        final r = await run(['publish', 'google', 'listing', 'diff']);
        expect(r.exitCode, isNot(0), reason: bad);
        expect(requests, isEmpty, reason: bad);
      }
    });

    test('values over Google limits are refused before any request', () async {
      s.write('store/store.yaml', 'schema_version: 1\n');
      s.write('store/google/en-US/listing.yaml', 'title: "${'x' * 31}"\n');
      for (final args in [
        ['apply', '--confirm-production', _package],
        ['diff'],
      ]) {
        final r = await run(['publish', 'google', 'listing', ...args]);
        expect(r.exitCode, isNot(0), reason: '$args');
        expect('${r.stderr}', contains('en-US title: 31 characters, Google Play allows 30'), reason: '$args');
      }
      expect(requests, isEmpty, reason: 'no edit is opened, so none elsewhere is cancelled');
    });

    test('diff and apply without store/ are refused before opening an edit', () async {
      for (final args in [
        ['apply', '--confirm-production', _package],
        ['diff'],
      ]) {
        final r = await run(['publish', 'google', 'listing', ...args]);
        expect('${r.stderr}', contains('store/store.yaml does not exist'), reason: '$args');
      }
      expect(requests, isEmpty);
    });

    test('pull writes the newest release notes per language and a snapshot; diff then shows nothing', () async {
      routes['GET $edits/edit-1/tracks'] = (
        200,
        {
          'tracks': [
            {
              'track': 'production',
              'releases': [
                {
                  'name': '1.0.0',
                  'versionCodes': ['6'],
                  'status': 'completed',
                  'releaseNotes': [
                    {'language': 'en-US', 'text': 'Old notes.'}
                  ]
                }
              ]
            },
            {
              'track': 'internal',
              'releases': [
                {
                  'name': '1.1.0',
                  'versionCodes': ['8'],
                  'status': 'completed',
                  'releaseNotes': [
                    {'language': 'en-US', 'text': 'Faster start-up.'},
                    {'language': 'fr-FR', 'text': 'Démarrage plus rapide.'}
                  ]
                }
              ]
            },
          ]
        }
      );
      var r = await run(['publish', 'google', 'listing', 'pull']);
      expect(r.exitCode, 0, reason: output(r));
      expect(store('google/en-US/release_notes.txt'), 'Faster start-up.\n');
      expect(store('google/fr-FR/release_notes.txt'), 'Démarrage plus rapide.\n');
      expect('${r.stdout}', contains('Release notes come from 1.1.0 (version code 8) on the internal track'));
      final snapshot = jsonDecode(store('google/.last-pull.json')) as Map;
      expect((snapshot['values'] as Map).keys, containsAll(['details/contactEmail', 'en-US/title', 'fr-FR/title']));
      expect(store('google/.last-pull.json'), isNot(contains('Demo')), reason: 'hashes, not the text again');

      r = await run(['publish', 'google', 'listing', 'diff', '--json']);
      expect((jsonDecode('${r.stdout}') as Map)['changes'], isEmpty, reason: 'release notes are not listing changes');
      expect(wrote(), isFalse);
    });

    test('a value changed in Play Console since the pull is kept, not undone', () async {
      expect((await run(['publish', 'google', 'listing', 'pull'])).exitCode, 0);
      final listings = (routes['GET $edits/edit-1/listings']!.$2 as Map)['listings'] as List;
      (listings[0] as Map)['title'] = 'Demo (edited in Play Console)';

      var r = await run(['publish', 'google', 'listing', 'diff']);
      expect('${r.stdout}', contains('! en-US title: changed in Google Play since the last pull (kept)'),
          reason: output(r));
      expect('${r.stdout}', contains('No changes to apply'));

      r = await run(['publish', 'google', 'listing', 'apply', '--confirm-production', _package]);
      expect(r.exitCode, 0, reason: output(r));
      expect(wrote(), isFalse, reason: 'store/ still holds the pulled value, so nothing is sent');
    });

    test('a value edited both here and in Play Console is refused unless --force', () async {
      expect((await run(['publish', 'google', 'listing', 'pull'])).exitCode, 0);
      final listings = (routes['GET $edits/edit-1/listings']!.$2 as Map)['listings'] as List;
      (listings[0] as Map)['title'] = 'Theirs';
      File(p.join(s.repo, 'store/google/en-US/listing.yaml')).writeAsStringSync('title: "Mine"\n');

      var r = await run(['publish', 'google', 'listing', 'apply', '--confirm-production', _package]);
      expect(r.exitCode, isNot(0));
      expect('${r.stdout}', contains('changed both here and in Google Play'), reason: output(r));
      expect('${r.stderr}', contains('--force'));
      expect(wrote(), isFalse);

      r = await run(['publish', 'google', 'listing', 'apply', '--confirm-production', _package, '--force']);
      expect(r.exitCode, 0, reason: output(r));
      final sent = requests.singleWhere((q) => q.startsWith('PATCH $edits/edit-1/listings/en-US')).split(' body=').last;
      expect(jsonDecode(sent), {'language': 'en-US', 'title': 'Mine'});

      // Google Play now has "Mine": the snapshot says so, so diff is quiet.
      (listings[0] as Map)['title'] = 'Mine';
      r = await run(['publish', 'google', 'listing', 'diff', '--json']);
      expect((jsonDecode('${r.stdout}') as Map)['changes'], isEmpty, reason: output(r));
    });

    test('a skipped Play Console change stays protected on the next apply too', () async {
      // Regression: the first apply moved the skipped title's baseline to the
      // new remote value, so the second apply sent the old title back.
      expect((await run(['publish', 'google', 'listing', 'pull'])).exitCode, 0);
      final listings = (routes['GET $edits/edit-1/listings']!.$2 as Map)['listings'] as List;
      (listings[0] as Map)['title'] = 'Console title';
      File(p.join(s.repo, 'store/google/en-US/listing.yaml'))
          .writeAsStringSync('title: "Demo"\nshort_description: "A better demo"\n');

      var r = await run(['publish', 'google', 'listing', 'apply', '--confirm-production', _package]);
      expect(r.exitCode, 0, reason: output(r));
      final sent = requests.singleWhere((q) => q.startsWith('PATCH $edits/edit-1/listings/en-US')).split(' body=').last;
      expect(jsonDecode(sent), {'language': 'en-US', 'shortDescription': 'A better demo'});
      (listings[0] as Map)['shortDescription'] = 'A better demo';

      requests.clear();
      r = await run(['publish', 'google', 'listing', 'apply', '--confirm-production', _package]);
      expect(r.exitCode, 0, reason: output(r));
      expect('${r.stdout}', contains('! en-US title: changed in Google Play since the last pull (kept)'));
      expect(wrote(), isFalse, reason: 'the old title is never sent back');
    });

    test('a damaged snapshot stops pull with nothing changed, and pull --force rebuilds it', () async {
      // Regression: pull --force (the advice) failed on the damaged file too,
      // after it had already overwritten the listing files.
      expect((await run(['publish', 'google', 'listing', 'pull'])).exitCode, 0);
      final snapshot = File(p.join(s.repo, 'store/google/.last-pull.json'))..writeAsStringSync('{not json');
      File(p.join(s.repo, 'store/google/en-US/listing.yaml')).writeAsStringSync('title: "Mine"\n');

      var r = await run(['publish', 'google', 'listing', 'pull']);
      expect(r.exitCode, isNot(0));
      expect('${r.stderr}', contains('pull --force'), reason: output(r));
      expect(store('google/en-US/listing.yaml'), 'title: "Mine"\n', reason: 'nothing written');

      r = await run(['publish', 'google', 'listing', 'pull', '--force']);
      expect(r.exitCode, 0, reason: output(r));
      expect(store('google/en-US/listing.yaml'), contains('"Demo"'));
      expect((jsonDecode(snapshot.readAsStringSync()) as Map)['values'], contains('en-US/title'));
      r = await run(['publish', 'google', 'listing', 'diff', '--json']);
      expect(r.exitCode, 0, reason: output(r));
      expect((jsonDecode('${r.stdout}') as Map)['changes'], isEmpty);
    });

    test('a pull that keeps a local file keeps its baseline, so the conflict is still caught', () async {
      expect((await run(['publish', 'google', 'listing', 'pull'])).exitCode, 0);
      File(p.join(s.repo, 'store/google/en-US/listing.yaml')).writeAsStringSync('title: "Mine"\n');
      final listings = (routes['GET $edits/edit-1/listings']!.$2 as Map)['listings'] as List;
      (listings[0] as Map)['title'] = 'Theirs';
      var r = await run(['publish', 'google', 'listing', 'pull']);
      expect(r.exitCode, 1, reason: 'the local file is kept');

      r = await run(['publish', 'google', 'listing', 'apply', '--confirm-production', _package]);
      expect(r.exitCode, isNot(0), reason: output(r));
      expect('${r.stdout}', contains('changed both here and in Google Play'));
      expect(wrote(), isFalse);
    });

    test('fields frk does not manage are reported and kept; a language missing locally is untouched', () async {
      final listings = (routes['GET $edits/edit-1/listings']!.$2 as Map)['listings'] as List;
      (listings[0] as Map)['promoText'] = 'Now with more demo';
      var r = await run(['publish', 'google', 'listing', 'pull']);
      expect(r.exitCode, 0, reason: output(r));
      expect('${r.stdout}', contains('Not managed by frk, so kept in Google Play as they are: en-US promoText'));
      expect(store('google/en-US/listing.yaml'), isNot(contains('promo')));

      Directory(p.join(s.repo, 'store/google/fr-FR')).deleteSync(recursive: true);
      File(p.join(s.repo, 'store/google/en-US/listing.yaml')).writeAsStringSync('title: "Demo 2"\n');
      r = await run(['publish', 'google', 'listing', 'diff']);
      expect('${r.stdout}', contains('= en-US promoText: not managed by frk (kept)'), reason: output(r));
      expect('${r.stdout}', contains('= fr-FR: this language is only in Google Play (kept)'));
      r = await run(['publish', 'google', 'listing', 'apply', '--confirm-production', _package]);
      expect(r.exitCode, 0, reason: output(r));
      final sent = requests.singleWhere((q) => q.startsWith('PATCH $edits/edit-1/listings/en-US')).split(' body=').last;
      expect(jsonDecode(sent), {'language': 'en-US', 'title': 'Demo 2'});
      expect(requests.where((q) => q.contains('fr-FR')), isEmpty);
    });

    test('a new language without a title is refused', () async {
      s.write('store/store.yaml', 'schema_version: 1\n');
      s.write('store/google/de-DE/listing.yaml', 'short_description: "Eine Demo"\n');
      final r = await run(['publish', 'google', 'listing', 'apply', '--confirm-production', _package]);
      expect('${r.stderr}', contains('needs a title'), reason: output(r));
      expect(wrote(), isFalse);
    });
  });

  group('frk publish google check', () {
    Map<String, Object?> check([List<String> extra = const []]) {
      final r = s.frk(['publish', 'google', 'check', '--json', ...extra]);
      return {'exit': r.exitCode, ...jsonDecode('${r.stdout}') as Map<String, Object?>, 'stderr': '${r.stderr}'};
    }

    Map<String, Object?> item(Map<String, Object?> doc, String id) =>
        (doc['items'] as List).cast<Map<String, Object?>>().singleWhere((i) => i['id'] == id);

    test('offline: lists inputs and every console-only task as outstanding, and contacts nothing', () {
      final doc = check();
      expect(doc['exit'], 1);
      expect(item(doc, 'credentials')['status'], 'ok');
      expect(item(doc, 'release')['status'], 'blocking');
      expect('${item(doc, 'release')['message']}', contains('no release record'),
          reason: 'the sandbox has a v1.0.0 tag but no dist/');
      expect(item(doc, 'listing')['status'], 'note');
      expect(item(doc, 'content_rating')['status'], 'outstanding');
      expect(doc['outstanding'], 13);
      expect(requests, isEmpty, reason: 'check never contacts Google');
    });

    test('records count as done or not applicable; older matrix versions are stale; unknown answers rejected', () {
      s.write('store/google/answers.yaml', '''
schema_version: 1
tasks:
  content_rating: {status: done, matrix: 1}
  news_app: {status: not_applicable, matrix: 1}
  ads: {status: done, matrix: 0}
  retired_task: {status: done, matrix: 1}
''');
      var doc = check();
      expect(item(doc, 'content_rating')['status'], 'done');
      expect(item(doc, 'news_app')['status'], 'not_applicable');
      expect(item(doc, 'ads')['status'], 'stale');
      expect(item(doc, 'privacy_policy')['status'], 'outstanding', reason: 'missing means outstanding, never assumed');
      expect(doc['outstanding'], 11);
      expect((doc['warnings'] as List).single, contains('retired_task'));

      s.write('store/google/answers.yaml', 'schema_version: 1\ntasks:\n  ads: {status: yes, matrix: 1}\n');
      final r = s.frk(['publish', 'google', 'check']);
      expect(r.exitCode, isNot(0));
      expect('${r.stderr}', contains('status must be done or not_applicable'));
    });

    test('an explicit false, an empty or a misspelt answer is refused, never read as not applicable', () {
      for (final bad in [
        '  ads: false',
        '  ads: {status: false, matrix: 1}',
        '  ads: {status: no, matrix: 1}',
        '  ads: {status: done}',
        '  ads: {status: done, matrix: 1, answered: yes}',
      ]) {
        s.write('store/google/answers.yaml', 'schema_version: 1\ntasks:\n$bad\n');
        final r = s.frk(['publish', 'google', 'check']);
        expect(r.exitCode, isNot(0), reason: bad);
        expect('${r.stderr}', contains('tasks.ads'), reason: bad);
      }
      s.write('store/google/answers.yaml', 'schema_version: 1\ntasks:\n  ads: {status: false, matrix: 1}\n');
      expect('${s.frk(['publish', 'google', 'check']).stderr}', contains('true/false is not a status'));
    });

    test('an answers file from a newer frk is refused rather than misread', () {
      s.write('store/google/answers.yaml', 'schema_version: 2\ntasks: {}\n');
      final r = s.frk(['publish', 'google', 'check']);
      expect(r.exitCode, isNot(0));
      expect('${r.stderr}', contains('written by a newer frk'));
    });

    test('a recorded privacy policy URL is checked locally and marked validated; others are attested', () {
      s.write('store/google/answers.yaml', '''
schema_version: 1
tasks:
  privacy_policy: {status: done, matrix: 1, value: "https://example.com/privacy"}
  ads: {status: done, matrix: 1, note: "no ads"}
''');
      final doc = check();
      expect(item(doc, 'privacy_policy'), containsPair('source', 'validated'));
      expect('${item(doc, 'privacy_policy')['message']}', contains('value checked by frk'));
      expect(item(doc, 'ads'), containsPair('source', 'attested'));
      expect(item(doc, 'content_rating').containsKey('source'), isFalse, reason: 'nothing recorded');

      for (final bad in [
        '  privacy_policy: {status: done, matrix: 1, value: "http://example.com"}',
        '  ads: {status: done, matrix: 1, value: "https://example.com"}',
        // Regression: these passed a pattern check, but have no host or a bad port.
        '  privacy_policy: {status: done, matrix: 1, value: "https://?redirect=example.com"}',
        '  privacy_policy: {status: done, matrix: 1, value: "https://example.com:abc/privacy"}',
        '  privacy_policy: {status: done, matrix: 1, value: "https://user@example.com/privacy"}',
        '  privacy_policy: {status: done, matrix: 1, value: "https://example/privacy"}',
      ]) {
        s.write('store/google/answers.yaml', 'schema_version: 1\ntasks:\n$bad\n');
        expect(s.frk(['publish', 'google', 'check']).exitCode, isNot(0), reason: bad);
      }
    });

    test('each task says what the API supports, its scope and when it applies', () {
      final doc = check();
      expect(doc['matrix_checked'], isNotNull);
      final dataSafety = item(doc, 'data_safety');
      expect(dataSafety['api_access'], 'write-only');
      expect(dataSafety['api_reference'],
          'https://developers.google.com/android-publisher/api-ref/rest/v3/applications/dataSafety');
      expect(item(doc, 'pricing_distribution')['api_access'], 'read-only');
      expect(item(doc, 'ads')['api_access'], 'none');
      expect(item(doc, 'ads').containsKey('api_method'), isFalse, reason: 'no method is ever invented');
      expect(item(doc, 'permissions')['scope'], contains('each release'));

      // A conditional task still counts until recorded, and says when it applies.
      final news = item(doc, 'news_app');
      expect(news['status'], 'outstanding');
      expect('${news['message']}', contains('(only if the app publishes news'));
      expect(news['applies_when'], isNotNull);
    });

    test('the release input needs the recorded bundle present and unchanged', () {
      final bytes = utf8.encode('bundle bytes');
      s.write(
          'dist/v1.0.0/release-manifest.json',
          jsonEncode({
            'schemaVersion': 1,
            'artifacts': [
              {'file': 'demo.aab', 'sha256': '${sha256.convert(bytes)}'}
            ],
          }));
      var doc = check();
      expect('${item(doc, 'release')['message']}', contains('in the release record but missing'));
      expect(item(doc, 'release')['status'], 'blocking');

      File(p.join(s.repo, 'dist/v1.0.0/demo.aab')).writeAsBytesSync([...bytes, 1]);
      doc = check();
      expect('${item(doc, 'release')['message']}', contains('does not match its release record'));

      File(p.join(s.repo, 'dist/v1.0.0/demo.aab')).writeAsBytesSync(bytes);
      doc = check();
      expect(item(doc, 'release')['status'], 'ok', reason: '${item(doc, 'release')}');
    });

    test('blocking inputs: no credentials, an invalid store/', () {
      s.write('release.yaml', 'app: demo\ntargets: [android]\nandroid:\n  application_id: $_package\n');
      s.write('store/store.yaml', 'schema_version: 1\n');
      s.write('store/google/en-US/listing.yaml', 'title: "${'x' * 40}"\n');
      final doc = check();
      expect(item(doc, 'credentials')['status'], 'blocking');
      expect(item(doc, 'listing')['status'], 'blocking');
      expect('${item(doc, 'listing')['message']}', contains('40 characters'));
    });
  });
}
