import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_release_kit/src/publish/api_client.dart';
import 'package:flutter_release_kit/src/commands/publish.dart' show isEditGone;
import 'package:flutter_release_kit/src/publish/google_play.dart';
import 'package:flutter_release_kit/src/publish/publish_record.dart';
import 'package:flutter_release_kit/src/publish/jwt.dart';
import 'package:flutter_release_kit/src/publish/redact.dart';
import 'package:flutter_release_kit/src/shell.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  group('redact', () {
    test('removes bearer tokens, JWTs, Google tokens, private keys and secret fields', () {
      // Built here rather than written out, so secret scanners don't flag a fake.
      String part(String s) => base64Url.encode(utf8.encode(s)).replaceAll('=', '');
      final jwt = '${part('{"alg":"RS256"}')}.${part('{"iss":"x"}')}.${part('signature-value')}';
      final text = [
        'Authorization: Bearer abc.def-123',
        'token $jwt here',
        'ya29.a0AfH6SMBx-secret',
        '-----BEGIN PRIVATE KEY-----\nMIIEvQ\n-----END PRIVATE KEY-----',
        '{"private_key": "-----BEGIN PRIVATE KEY-----\\nMIIE\\n-----END PRIVATE KEY-----\\n", "client_email": "a@b"}',
        '{"access_token":"tok\\"en","expires_in":3599}',
        'grant_type=x&assertion=$jwt&y=1',
      ].join('\n');
      final out = redact(text);
      for (final secret in ['abc.def-123', jwt, 'ya29.a0', 'MIIEvQ', 'MIIE', 'tok\\"en']) {
        expect(out, isNot(contains(secret)), reason: secret);
      }
      expect(out, contains('"client_email": "a@b"'));
      expect(out, contains('"expires_in":3599'));
      expect(out, contains('Bearer <redacted>'));
    });

    test('redacts secret fields and private keys that are cut short', () {
      expect(redact('{"refresh_token":"opaque-secret'), isNot(contains('opaque-secret')));
      expect(redact('x -----BEGIN PRIVATE KEY-----\nMIIEvQIBADAN'), 'x <redacted private key>');
    });

    test('leaves ordinary text alone', () {
      const text = 'HTTP 403 PERMISSION_DENIED: The caller does not have permission (com.example.app)';
      expect(redact(text), text);
    });
  });

  group('ApiClient', () {
    late List<Duration> sleeps;
    ApiClient client(MockClientHandler handler, {int maxAttempts = 4}) {
      sleeps = [];
      return ApiClient(client: MockClient(handler), maxAttempts: maxAttempts, sleep: (d) async => sleeps.add(d));
    }

    test('retries 503 with backoff, then returns the 2xx response, and sends a generic User-Agent', () async {
      var calls = 0;
      String? agent;
      final c = client((req) async {
        agent = req.headers['User-Agent'];
        return ++calls < 3 ? http.Response('busy', 503) : http.Response('{"ok":true}', 200);
      });
      final r = await c.send('GET', Uri.parse('https://example.invalid/x'), what: 'listing tracks');
      expect(r.json, {'ok': true});
      expect(calls, 3);
      expect(sleeps, hasLength(2));
      expect(agent, startsWith('flutter_release_kit/'));
    });

    test('honours Retry-After given as an HTTP date', () async {
      var calls = 0;
      final c = client((req) async {
        calls++;
        return calls == 1
            ? http.Response('', 503,
                headers: {'retry-after': HttpDate.format(DateTime.now().toUtc().add(const Duration(seconds: 30)))})
            : http.Response('{}', 200);
      });
      await c.send('GET', Uri.parse('https://example.invalid/x'), what: 'reading');
      expect(sleeps.single.inMilliseconds, inInclusiveRange(27000, 30000));
    });

    test('honours Retry-After, capped at 60 seconds', () async {
      var calls = 0;
      final c = client((req) async =>
          ++calls == 1 ? http.Response('', 429, headers: {'retry-after': '120'}) : http.Response('', 204));
      await c.send('GET', Uri.parse('https://example.invalid/x'), what: 'x');
      expect(sleeps, [const Duration(seconds: 60)]);
    });

    test('does not retry a non-idempotent request after a 5xx, but does after 429', () async {
      var calls = 0;
      var c = client((req) async {
        calls++;
        return http.Response('', 503);
      });
      await expectLater(
          c.send('POST', Uri.parse('https://example.invalid/commit'), what: 'committing', idempotent: false),
          throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', 503)));
      expect(calls, 1);

      calls = 0;
      c = client((req) async => ++calls == 1 ? http.Response('', 429) : http.Response('', 200));
      await c.send('POST', Uri.parse('https://example.invalid/commit'), what: 'committing', idempotent: false);
      expect(calls, 2);
    });

    test('retries a network failure of a repeatable request, then gives up with a clear message', () async {
      var calls = 0;
      final c = client((req) async {
        calls++;
        throw const SocketException('Connection refused');
      }, maxAttempts: 3);
      await expectLater(
          c.send('GET', Uri.parse('https://example.invalid/x'), what: 'reading'),
          throwsA(isA<ApiException>()
              .having((e) => e.message, 'message', contains('reading failed: Connection refused (after 3 attempts)'))));
      expect(calls, 3);
    });

    test('never repeats a non-idempotent request after a network failure: it may have been applied', () async {
      var calls = 0;
      final c = client((req) async {
        calls++;
        throw http.ClientException('Connection closed before full header was received');
      }, maxAttempts: 3);
      await expectLater(
          c.send('POST', Uri.parse('https://example.invalid/commit'), what: 'committing', idempotent: false),
          throwsA(isA<ApiException>().having((e) => e.message, 'message', contains('may or may not have reached'))));
      expect(calls, 1);
    });

    test('an error reason that is not a plain code is dropped, and the message is redacted', () async {
      final c = client((req) async => http.Response('{"error":"Bearer abc123","error_description":"x"}', 401));
      await expectLater(
          c.send('POST', Uri.parse('https://example.invalid/token'), what: 'signing in'),
          throwsA(isA<ApiException>()
              .having((e) => e.message, 'message', isNot(contains('abc123')))
              .having((e) => e.reason, 'reason', isNull)));
    });

    test('a truncated or non-JSON error body is never quoted', () async {
      for (final body in ['{"refresh_token":"opaque-secret', '<html>token=opaque-secret</html>']) {
        final c =
            client((req) async => http.Response(body, 400, headers: {'content-type': 'text/html; charset=utf-8'}));
        await expectLater(
            c.send('POST', Uri.parse('https://example.invalid/token'), what: 'signing in'),
            throwsA(isA<ApiException>().having((e) => e.message, 'message', isNot(contains('opaque-secret'))).having(
                (e) => e.message, 'message', contains('HTTP 400: text/html, ${body.length} bytes, not shown'))));
      }
    });

    test('a malformed JSON body is reported without quoting it', () async {
      final c = client((req) async => http.Response('{"access_token":"ya29.secret-token",}', 200));
      final r = await c.send('POST', Uri.parse('https://example.invalid/token'), what: 'signing in');
      expect(() => r.json, throwsA(isA<ApiException>().having((e) => e.message, 'message', isNot(contains('ya29')))));
      expect(
          () => r.json, throwsA(isA<ApiException>().having((e) => e.message, 'message', contains('not valid JSON'))));
    });

    test('reports Google-style and Apple-style errors with their reason, redacted', () async {
      var c = client((req) async => http.Response(
          jsonEncode({
            'error': {'code': 403, 'status': 'PERMISSION_DENIED', 'message': 'No access to com.example (Bearer abc123)'}
          }),
          403));
      await expectLater(
          c.send('GET', Uri.parse('https://example.invalid/x'), what: 'reading the app'),
          throwsA(isA<ApiException>().having((e) => e.reason, 'reason', 'PERMISSION_DENIED').having(
              (e) => e.message,
              'message',
              'reading the app failed: HTTP 403 PERMISSION_DENIED: No access to com.example (Bearer <redacted>)')));

      c = client((req) async => http.Response(
          jsonEncode({
            'errors': [
              {'status': '401', 'code': 'NOT_AUTHORIZED', 'title': 'Authentication credentials are missing or invalid.'}
            ]
          }),
          401));
      await expectLater(
          c.send('GET', Uri.parse('https://example.invalid/x'), what: 'listing apps'),
          throwsA(isA<ApiException>().having((e) => e.message, 'message',
              contains('HTTP 401 NOT_AUTHORIZED: Authentication credentials are missing'))));
    });
  });

  group('isEditGone', () {
    test("trusts Google's words, not frk's own description of the call", () {
      expect(
          isEditGone(ApiException(
              'updating the internal track failed: HTTP 400 FAILED_PRECONDITION: This Edit has been deleted.',
              statusCode: 400)),
          isTrue);
      expect(isEditGone(ApiException('x failed: HTTP 404: edit has expired', statusCode: 404)), isTrue);
      expect(isEditGone(ApiException('x failed: HTTP 400', statusCode: 400, reason: 'editExpired')), isTrue);
      // "committing the Play edit" is frk's wording; a 404 alone proves nothing.
      expect(isEditGone(ApiException('committing the Play edit failed: HTTP 404: Package not found.', statusCode: 404)),
          isFalse);
      expect(isEditGone(ApiException('x failed: HTTP 500: This Edit has been deleted.', statusCode: 500)), isFalse);
      expect(isEditGone(ApiException('x failed: no answer in time')), isFalse);
    });
  });

  group('PublishRecord', () {
    late Directory dist;
    setUp(() => dist = Directory.systemTemp.createTempSync('frk-record'));
    tearDown(() => dist.deleteSync(recursive: true));

    test('records each step, redacts messages, and finds the newest matching record', () {
      final t = DateTime.utc(2026, 12, 21, 2, 3, 4);
      final a = PublishRecord.start(dist.path,
          provider: 'google-play', command: 'upload', tag: 'v1.0.0', details: {'track': 'internal'}, now: t);
      final b = PublishRecord.start(dist.path,
          provider: 'google-play', command: 'upload', tag: 'v1.0.0', details: {'track': 'internal'}, now: t);
      expect(p.basename(a.file.path), 'google-play-upload-20261221T020304Z.json');
      expect(p.basename(b.file.path), 'google-play-upload-20261221T020304Z-2.json');
      b.update('failed', message: 'Bearer ya29.a0AfH6SMBsecretsecretsecret leaked');
      expect(b.file.readAsStringSync(), isNot(contains('ya29.a0AfH6SMBsecret')));
      final latest =
          PublishRecord.latest(dist.path, provider: 'google-play', command: 'upload', match: {'track': 'internal'});
      expect(latest!.file.path, b.file.path, reason: 'the second record of the same second is newer');
      expect(PublishRecord.latest(dist.path, provider: 'google-play', command: 'upload', match: {'track': 'beta'}),
          isNull);
      expect(Directory(p.join(dist.path, 'publish')).listSync().where((f) => f.path.endsWith('.tmp')), isEmpty);
    });
  });

  group('JWT signing', () {
    test('refuses keys that are not PKCS#8, and never repeats the key in the message', () {
      expect(
          () => SigningKey.fromPem('-----BEGIN RSA PRIVATE KEY-----\nSECRETBYTES\n-----END RSA PRIVATE KEY-----',
              name: 'key.pem'),
          throwsA(isA<FrkException>().having((e) => e.message, 'message', contains('openssl pkcs8 -topk8'))));
      expect(
          () => SigningKey.fromPem('-----BEGIN PRIVATE KEY-----\nU0VDUkVUQllURVM=\n-----END PRIVATE KEY-----',
              name: 'key.pem'),
          throwsA(isA<FrkException>().having((e) => e.message, 'message', isNot(contains('U0VDUkVU')))));
    });

    final hasOpenssl = _hasTool('openssl', ['version']);
    group('verified by openssl', skip: hasOpenssl ? null : 'openssl not installed', () {
      late Directory dir;
      setUp(() {
        dir = Directory.systemTemp.createTempSync('frk-jwt');
        addTearDown(() => dir.deleteSync(recursive: true));
      });

      String run(List<String> args) {
        final r = Process.runSync('openssl', args, workingDirectory: dir.path);
        expect(r.exitCode, 0, reason: '${r.stderr}');
        return '${r.stdout}';
      }

      /// Verifies [jwt]'s signature with openssl against [publicPem].
      void verify(String jwt, String publicPem, {required bool ec}) {
        final parts = jwt.split('.');
        File(p.join(dir.path, 'input')).writeAsStringSync('${parts[0]}.${parts[1]}');
        var sig = base64Url.decode(base64Url.normalize(parts[2]));
        if (ec) sig = _ecDer(sig);
        File(p.join(dir.path, 'sig')).writeAsBytesSync(sig);
        File(p.join(dir.path, 'pub.pem')).writeAsStringSync(publicPem);
        expect(run(['dgst', '-sha256', '-verify', 'pub.pem', '-signature', 'sig', 'input']), contains('Verified OK'));
      }

      test('RS256 with a Google-style RSA key', () {
        run(['genpkey', '-algorithm', 'RSA', '-pkeyopt', 'rsa_keygen_bits:2048', '-out', 'rsa.pem']);
        final pem = File(p.join(dir.path, 'rsa.pem')).readAsStringSync();
        final key = SigningKey.fromPem(pem, name: 'rsa.pem');
        expect(key.algorithm, 'RS256');
        final jwt = key.jwt({'typ': 'JWT'}, {'iss': 'frk@example.iam.gserviceaccount.com', 'iat': 1});
        final header = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(jwt.split('.').first))));
        expect(header, {'typ': 'JWT', 'alg': 'RS256'});
        verify(jwt, run(['pkey', '-in', 'rsa.pem', '-pubout']), ec: false);
      });

      test('ES256 with an App Store Connect-style P-256 key', () {
        run(['genpkey', '-algorithm', 'EC', '-pkeyopt', 'ec_paramgen_curve:P-256', '-out', 'ec.pem']);
        final pem = File(p.join(dir.path, 'ec.pem')).readAsStringSync();
        final key = SigningKey.fromPem(pem, name: 'ec.pem');
        expect(key.algorithm, 'ES256');
        final jwt = key.jwt({'kid': 'ABC123', 'typ': 'JWT'}, {'iss': 'issuer', 'aud': 'appstoreconnect-v1'});
        expect(base64Url.decode(base64Url.normalize(jwt.split('.')[2])), hasLength(64));
        verify(jwt, run(['pkey', '-in', 'ec.pem', '-pubout']), ec: true);
      });

      test('PlayAuth reuses the access token until a minute before it expires, then signs in again', () async {
        run(['genpkey', '-algorithm', 'RSA', '-pkeyopt', 'rsa_keygen_bits:2048', '-out', 'rsa.pem']);
        final keyFile = File(p.join(dir.path, 'sa.json'))
          ..writeAsStringSync(jsonEncode({
            'type': 'service_account',
            'client_email': 'frk@example.iam.gserviceaccount.com',
            'private_key': File(p.join(dir.path, 'rsa.pem')).readAsStringSync(),
            'token_uri': 'https://oauth2.example.test/token',
          }));
        if (!Platform.isWindows) Process.runSync('chmod', ['600', keyFile.path]);
        final account = ServiceAccount.load(keyFile.path, source: 'test');

        final assertions = <Map<String, Object?>>[];
        final client = ApiClient(
            client: MockClient((req) async {
              final assertion = Uri.splitQueryString(req.body)['assertion']!;
              assertions.add(jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(assertion.split('.')[1]))))
                  as Map<String, Object?>);
              return http.Response(jsonEncode({'access_token': 'token-${assertions.length}', 'expires_in': 600}), 200,
                  headers: {'content-type': 'application/json'});
            }),
            sleep: (_) async {});
        var now = DateTime.utc(2026, 12, 21, 9);
        final auth = PlayAuth(account, client, clock: () => now);

        expect(await auth.token(), 'token-1');
        now = now.add(const Duration(minutes: 8, seconds: 59));
        expect(await auth.token(), 'token-1', reason: 'still more than a minute left of expires_in (600 s)');
        now = now.add(const Duration(seconds: 1));
        expect(await auth.token(), 'token-2', reason: 'a minute before expiry it signs in again');
        expect(assertions, hasLength(2));
        expect(assertions.last['iat'], now.millisecondsSinceEpoch ~/ 1000, reason: 'a fresh assertion, not a replay');
        expect(assertions.last['aud'], 'https://oauth2.example.test/token');
      });
    });
  });
}

/// r‖s (32 bytes each) to the DER ECDSA signature openssl expects.
Uint8List _ecDer(List<int> raw) {
  List<int> integer(List<int> bytes) {
    var b = bytes.skipWhile((x) => x == 0).toList();
    if (b.isEmpty) b = [0];
    if (b.first & 0x80 != 0) b = [0, ...b];
    return [0x02, b.length, ...b];
  }

  final body = [...integer(raw.sublist(0, 32)), ...integer(raw.sublist(32))];
  return Uint8List.fromList([0x30, body.length, ...body]);
}

/// Whether [tool] runs; false when it is missing (no `which`, so it works on
/// Windows too).
bool _hasTool(String tool, List<String> args) {
  try {
    return Process.runSync(tool, args).exitCode == 0;
  } on ProcessException {
    return false;
  }
}
