// `frk publish apple auth validate` against a local fake of the App Store
// Connect API.
@TestOn('mac-os || linux')
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_release_kit/src/publish/api_client.dart';
import 'package:flutter_release_kit/src/publish/app_store.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../support/harness.dart';

const _keyId = 'ABC123DEFG';
const _issuer = '69a6de70-03db-47e3-e053-5b8c7c11a4d1';
const _bundle = 'com.example.demo';

void main() {
  final hasOpenssl = Process.runSync('which', ['openssl']).exitCode == 0;
  group('frk publish apple auth validate', skip: hasOpenssl ? null : 'openssl not installed', () => _tests());
  group('App Store Connect tokens', skip: hasOpenssl ? null : 'openssl not installed', () => _unitTests());
}

void _tests() {
  late Sandbox s;
  late HttpServer server;
  late List<HttpHeaders> headers;
  late List<String> requests;
  late String home;
  late (int, Object?) appsRoute;
  late Map<String, (int, Object?)> cursorRoutes;
  late Map<String, String> appsHeaders;
  late String privateKey;
  late String publicKey;

  setUpAll(() {
    final dir = Directory.systemTemp.createTempSync('frk-asc');
    Process.runSync('openssl', ['genpkey', '-algorithm', 'EC', '-pkeyopt', 'ec_paramgen_curve:P-256', '-out', 'k.pem'],
        workingDirectory: dir.path);
    privateKey = File(p.join(dir.path, 'k.pem')).readAsStringSync();
    publicKey = '${Process.runSync('openssl', ['pkey', '-in', 'k.pem', '-pubout'], workingDirectory: dir.path).stdout}';
    dir.deleteSync(recursive: true);
  });

  setUp(() async {
    s = Sandbox()
      ..webApp(
          releaseYaml: 'app: demo\ntargets: [web, ios]\nios:\n  app_store:\n    team: acme\n    bundle_id: $_bundle\n');
    home = p.join(s.root, 'home');
    final keyFile = File(p.join(home, '.appstoreconnect', 'private_keys', 'AuthKey_$_keyId.p8'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(privateKey);
    Process.runSync('chmod', ['600', keyFile.path]);
    s.write('../frk/teams/acme/apple/asc.yaml', 'key_id: $_keyId\nissuer_id: $_issuer\n');

    requests = [];
    headers = [];
    cursorRoutes = {};
    appsHeaders = {};
    appsRoute = (
      200,
      {
        'data': [
          {
            'type': 'apps',
            'id': '6450000001',
            'attributes': {'bundleId': _bundle, 'name': 'Demo'}
          }
        ]
      }
    );
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      requests.add('${req.method} ${req.uri.path}?${Uri.decodeQueryComponent(req.uri.query)}');
      headers.add(req.headers);
      final cursor = req.uri.queryParameters['cursor'];
      final route = req.uri.path != '/v1/apps'
          ? (404, null)
          : cursor == null
              ? appsRoute
              : cursorRoutes[cursor] ?? (404, null);
      req.response.statusCode = route.$1;
      appsHeaders.forEach(req.response.headers.set);
      if (route.$2 != null) {
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(route.$2));
      }
      await req.response.close();
    });
    addTearDown(() => server.close(force: true));
  });

  Future<ProcessResult> validate([List<String> args = const [], Map<String, String> env = const {}]) async {
    final process = await s.startFrk([
      'publish',
      'apple',
      'auth',
      'validate',
      ...args
    ], env: {
      'HOME': home,
      'FRK_ASC_API_URL': 'http://127.0.0.1:${server.port}/',
      // The developer's own exports must not leak in.
      'APP_STORE_CONNECT_KEY_ID': '',
      'APP_STORE_CONNECT_ISSUER_ID': '',
      'APP_STORE_CONNECT_KEY_PATH': '',
      ...env,
    });
    final out = process.stdout.transform(utf8.decoder).join();
    final err = process.stderr.transform(utf8.decoder).join();
    return ProcessResult(process.pid, await process.exitCode, await out, await err);
  }

  String output(ProcessResult r) => 'stdout:\n${r.stdout}\nstderr:\n${r.stderr}';

  test('signs an ES256 token Apple would accept and reads the app; changes nothing', () async {
    final r = await validate();
    expect(r.exitCode, 0, reason: output(r));
    expect('${r.stdout}', contains('can read Demo ($_bundle, Apple ID 6450000001)'));
    expect(requests, ['GET /v1/apps?filter[bundleId]=$_bundle&fields[apps]=bundleId,name&limit=200']);

    final auth = headers.single.value('authorization')!;
    expect(auth, startsWith('Bearer '));
    final jwt = auth.substring(7);
    final parts = jwt.split('.');
    Map<String, Object?> part(int i) =>
        jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(parts[i])))) as Map<String, Object?>;
    expect(part(0), {'kid': _keyId, 'typ': 'JWT', 'alg': 'ES256'});
    final claims = part(1);
    expect(claims['iss'], _issuer);
    expect(claims['aud'], 'appstoreconnect-v1');
    expect((claims['exp'] as int) - (claims['iat'] as int), 1200, reason: "Apple's 20-minute maximum");

    // The signature verifies with the key's public half.
    final dir = Directory.systemTemp.createTempSync('frk-asc-v');
    addTearDown(() => dir.deleteSync(recursive: true));
    File(p.join(dir.path, 'pub.pem')).writeAsStringSync(publicKey);
    File(p.join(dir.path, 'in')).writeAsStringSync('${parts[0]}.${parts[1]}');
    final raw = base64Url.decode(base64Url.normalize(parts[2]));
    expect(raw.length, 64, reason: 'JOSE r||s, not DER');
    File(p.join(dir.path, 'sig')).writeAsBytesSync(_der(raw));
    final v = Process.runSync('openssl', ['dgst', '-sha256', '-verify', 'pub.pem', '-signature', 'sig', 'in'],
        workingDirectory: dir.path);
    expect(v.exitCode, 0, reason: '${v.stdout}${v.stderr}');

    expect('${r.stdout}${r.stderr}', isNot(contains(jwt)), reason: 'the token is never printed');
    expect('${r.stdout}${r.stderr}', isNot(contains('PRIVATE KEY')));
  });

  test('APP_STORE_CONNECT_* take precedence and --json reports each check', () async {
    final other = File(p.join(s.root, 'elsewhere.p8'))..writeAsStringSync(privateKey);
    Process.runSync('chmod', ['600', other.path]);
    final r = await validate([
      '--json'
    ], {
      'APP_STORE_CONNECT_KEY_ID': 'ZZZ999YYYX',
      'APP_STORE_CONNECT_ISSUER_ID': _issuer,
      'APP_STORE_CONNECT_KEY_PATH': other.path,
    });
    expect(r.exitCode, 0, reason: output(r));
    final doc = jsonDecode('${r.stdout}') as Map<String, Object?>;
    expect(doc['ok'], isTrue);
    expect(doc['provider'], 'app-store-connect');
    final checks = ((doc['apps'] as List).single as Map)['checks'] as List;
    expect(checks.map((c) => (c as Map)['check']), ['credentials', 'sign-in', 'app access']);
    expect('${(checks[0] as Map)['message']}', contains('ZZZ999YYYX (APP_STORE_CONNECT_*'));
  });

  test('ios and macos apps are each checked, and an exact bundle ID is required', () async {
    s.write(
        'release.yaml',
        'app: demo\ntargets: [web, ios, macos]\nios:\n  app_store:\n    team: acme\n    bundle_id: $_bundle\n'
            'macos:\n  app_store:\n    team: acme\n    bundle_id: $_bundle.mac\n');
    final r = await validate(['--json']);
    expect(r.exitCode, 1, reason: 'only the iOS app exists on the fake server');
    final apps = (jsonDecode('${r.stdout}') as Map)['apps'] as List;
    expect(apps.map((a) => (a as Map)['target']), ['ios', 'macos']);
    expect(((apps[1] as Map)['checks'] as List).last, containsPair('ok', false));
    expect(requests, hasLength(2));
  });

  test('a key that is not a P-256 EC key is refused before contacting Apple', () async {
    final dir = Directory.systemTemp.createTempSync('frk-rsa');
    addTearDown(() => dir.deleteSync(recursive: true));
    final rsa = Process.runSync('openssl', ['genpkey', '-algorithm', 'RSA', '-pkeyopt', 'rsa_keygen_bits:2048']);
    final key = File(p.join(home, '.appstoreconnect', 'private_keys', 'AuthKey_$_keyId.p8'))
      ..writeAsStringSync('${rsa.stdout}');
    Process.runSync('chmod', ['600', key.path]);
    final r = await validate();
    expect('${r.stderr}', contains('not an App Store Connect key'), reason: output(r));
    expect(requests, isEmpty);
  });

  test('an app the key cannot see fails with what to do', () async {
    appsRoute = (200, {'data': []});
    final r = await validate();
    expect(r.exitCode, 1);
    expect('${r.stdout}', contains('no app with bundle ID $_bundle'), reason: output(r));
  });

  test('a refused token explains the usual causes without echoing the response', () async {
    appsRoute = (
      401,
      {
        'errors': [
          {
            'status': '401',
            'code': 'NOT_AUTHORIZED',
            'detail': 'token eyJhbGciOiJFUzI1NiJ9.eyJpc3MiOiJ4In0.c2lnbmF0dXJlLWJ5dGVz rejected'
          }
        ]
      }
    );
    final r = await validate();
    expect(r.exitCode, 1);
    expect('${r.stdout}', contains('issuer ID may be wrong'), reason: output(r));
    expect('${r.stdout}${r.stderr}', isNot(contains('eyJhbGciOiJFUzI1NiJ9')));
  });

  Map<String, Object?> app(String id, String bundle) => {
        'type': 'apps',
        'id': id,
        'attributes': {'bundleId': bundle, 'name': 'App $id'}
      };

  test('follows the next-page link until it finds the exact bundle ID', () async {
    final base = 'http://127.0.0.1:${server.port}';
    appsRoute = (
      200,
      {
        'data': [app('1', '$_bundle.widget')],
        'links': {'next': '$base/v1/apps?cursor=p2&limit=200'}
      }
    );
    cursorRoutes = {
      'p2': (
        200,
        {
          'data': [app('6450000001', _bundle)],
        }
      )
    };
    final r = await validate();
    expect(r.exitCode, 0, reason: output(r));
    expect('${r.stdout}', contains('can read App 6450000001'));
    expect(requests, hasLength(2));
    expect(requests.last, contains('cursor=p2'));
    expect(headers.map((h) => h.value('authorization')).toSet(), hasLength(1),
        reason: 'one token, reused while it is fresh');
  });

  test('never sends the token to a next-page link on another host', () async {
    appsRoute = (
      200,
      {
        'data': [app('1', '$_bundle.widget')],
        'links': {'next': 'https://evil.example/v1/apps?cursor=p2'}
      }
    );
    final r = await validate();
    expect(r.exitCode, 1);
    expect('${r.stdout}', contains('next-page link to another address'), reason: output(r));
    expect(requests, hasLength(1));
  });

  test('rate limiting is retried, then explained', () async {
    appsRoute = (
      429,
      {
        'errors': [
          {'status': '429', 'code': 'RATE_LIMIT_EXCEEDED', 'detail': 'slow down'}
        ]
      }
    );
    appsHeaders = {'retry-after': '0'};
    final r = await validate();
    expect(r.exitCode, 1);
    expect(requests.length, greaterThan(1), reason: 'retried before giving up');
    expect('${r.stdout}', contains('frk already waited and retried'), reason: output(r));
  });

  test('setup problems are reported before contacting Apple', () async {
    // Half the environment variables.
    var r = await validate([], {'APP_STORE_CONNECT_KEY_ID': _keyId});
    expect('${r.stderr}', contains('set both APP_STORE_CONNECT_KEY_ID and APP_STORE_CONNECT_ISSUER_ID'));

    // A Team ID where the issuer ID belongs.
    s.write('../frk/teams/acme/apple/asc.yaml', 'key_id: $_keyId\nissuer_id: ABCDE12345\n');
    r = await validate();
    expect('${r.stderr}', contains('not the Apple Developer Team ID'));

    // A key readable by others.
    s.write('../frk/teams/acme/apple/asc.yaml', 'key_id: $_keyId\nissuer_id: $_issuer\n');
    final key = p.join(home, '.appstoreconnect', 'private_keys', 'AuthKey_$_keyId.p8');
    Process.runSync('chmod', ['644', key]);
    r = await validate();
    expect('${r.stderr}', contains('chmod 600'));

    // A missing key.
    File(key).deleteSync();
    r = await validate();
    expect('${r.stderr}', contains('Apple lets you download it once'));

    // No team and no environment.
    s.write('release.yaml', 'app: demo\ntargets: [web, ios]\n');
    r = await validate();
    expect('${r.stderr}', contains('no App Store Connect key'));

    expect(requests, isEmpty);
  });

  test('release.yaml rejects a malformed app_store section', () {
    s.write('release.yaml', 'app: demo\ntargets: [web, ios]\nios:\n  app_store:\n    bundle_id: not a bundle\n');
    var r = s.frk(['publish', 'apple', 'auth', 'validate']);
    expect('${r.stderr}', contains('is not a bundle ID'));
    s.write('release.yaml', 'app: demo\ntargets: [web, ios]\nios:\n  app_store:\n    key: x\n');
    r = s.frk(['publish', 'apple', 'auth', 'validate']);
    expect('${r.stderr}', contains("unknown"));
  });
}

/// Token caching and hints, without a server.
void _unitTests() {
  late Directory dir;
  late AscKey key;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('frk-asc-unit');
    final f = File(p.join(dir.path, 'AuthKey_$_keyId.p8'));
    Process.runSync('openssl', ['genpkey', '-algorithm', 'EC', '-pkeyopt', 'ec_paramgen_curve:P-256', '-out', f.path]);
    Process.runSync('chmod', ['600', f.path]);
    key = AscKey.load(keyId: _keyId, issuerId: _issuer, keyPath: f.path, source: 'test');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('bearer reuses a token until a minute before it expires', () {
    final t0 = DateTime.utc(2026, 12, 21, 9);
    final first = key.bearer(t0);
    expect(key.bearer(t0.add(const Duration(minutes: 18, seconds: 59))), first);
    final second = key.bearer(t0.add(const Duration(minutes: 19)));
    expect(second, isNot(first), reason: 'refreshed with a minute to spare');
    final claims = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(second.split('.')[1])))) as Map;
    expect(claims['iat'], t0.add(const Duration(minutes: 19)).millisecondsSinceEpoch ~/ 1000);
    expect(key.bearer(t0.add(const Duration(minutes: 30))), second, reason: 'cached from its own sign time');
  });

  test('a network failure gets its own advice', () {
    expect(
        ascHint(ApiException('reading apps failed: no answer in time')), contains("couldn't reach App Store Connect"));
  });
}

/// JOSE r||s to the DER form openssl verifies.
List<int> _der(List<int> raw) {
  List<int> integer(List<int> b) {
    var i = 0;
    while (i < b.length - 1 && b[i] == 0) {
      i++;
    }
    final v = b.sublist(i);
    final body = v[0] & 0x80 != 0 ? [0, ...v] : v;
    return [0x02, body.length, ...body];
  }

  final seq = [...integer(raw.sublist(0, 32)), ...integer(raw.sublist(32))];
  return [0x30, seq.length, ...seq];
}
