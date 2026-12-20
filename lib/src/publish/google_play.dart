import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../config.dart';
import '../secrets.dart';
import '../shell.dart';
import '../store.dart';
import 'api_client.dart';
import 'jwt.dart';

/// The OAuth scope for the Google Play Developer API.
const androidPublisherScope = 'https://www.googleapis.com/auth/androidpublisher';

/// The Android Publisher API. `FRK_PLAY_API_URL` replaces it in tests; only
/// `https:` or a loopback `http:` address is accepted.
Uri playApiBase() => _checkedBase(Platform.environment['FRK_PLAY_API_URL'], 'https://androidpublisher.googleapis.com/');

Uri _checkedBase(String? override, String fallback) {
  final url = Uri.parse(override == null || override.isEmpty ? fallback : override);
  _requireSecure(url, 'FRK_PLAY_API_URL');
  return url.path.endsWith('/') ? url : url.replace(path: '${url.path}/');
}

void _requireSecure(Uri url, String what) {
  final loopback = url.host == 'localhost' || url.host == '127.0.0.1' || url.host == '::1';
  if (url.scheme != 'https' && !(url.scheme == 'http' && loopback)) {
    throw FrkException('$what must be an https: address (got ${url.scheme}://${url.host}).');
  }
}

/// A Google service-account key: where it came from, and the parts frk uses.
/// The private key stays in memory and is never printed.
class ServiceAccount {
  ServiceAccount._(this.path, this.source, this.clientEmail, this.tokenUri, this._key);

  final String path;

  /// How it was found: `--credentials`, `FRK_PLAY_SERVICE_ACCOUNT` or `frk store`.
  final String source;
  final String clientEmail;
  final Uri tokenUri;
  final SigningKey _key;

  /// Reads and checks the key at [path].
  static ServiceAccount load(String path, {required String source}) {
    final file = File(path);
    if (!file.existsSync()) throw FrkException('the service-account key $path does not exist ($source).');
    if (!isPrivate(path)) {
      throw FrkException(
          '$path can be read by other users (mode ${octal(permissionBits(path)!)}). Run: chmod 600 $path');
    }
    final Object? doc;
    try {
      doc = jsonDecode(file.readAsStringSync());
    } on FormatException {
      throw FrkException('$path is not valid JSON.');
    }
    if (doc is! Map || doc['type'] != 'service_account') {
      throw FrkException('$path is not a Google service-account key (expected "type": "service_account"). '
          'Create one in Google Cloud: IAM & Admin → Service accounts → Keys → Add key → JSON.');
    }
    final email = doc['client_email'];
    final pem = doc['private_key'];
    if (email is! String || email.isEmpty || pem is! String) {
      throw FrkException('$path is missing client_email or private_key.');
    }
    final tokenUri = Uri.parse((doc['token_uri'] as String?) ?? 'https://oauth2.googleapis.com/token');
    _requireSecure(tokenUri, 'token_uri in $path');
    return ServiceAccount._(path, source, email, tokenUri, SigningKey.fromPem(pem, name: path));
  }

  /// The signed JWT assertion for the token request (RFC 7523).
  String assertion(DateTime now) {
    final iat = now.toUtc().millisecondsSinceEpoch ~/ 1000;
    return _key.jwt({
      'typ': 'JWT'
    }, {
      'iss': clientEmail,
      'scope': androidPublisherScope,
      'aud': tokenUri.toString(),
      'iat': iat,
      'exp': iat + 3600,
    });
  }
}

/// Finds the service-account key: [explicitPath] (`--credentials`), then
/// `FRK_PLAY_SERVICE_ACCOUNT`, then `teams/<team>/google/` in the frk store
/// from `android.play` in release.yaml.
ServiceAccount resolveServiceAccount({String? explicitPath, PlayConfig? play}) {
  if (explicitPath != null) return ServiceAccount.load(expandHome(explicitPath), source: '--credentials');
  final env = Platform.environment['FRK_PLAY_SERVICE_ACCOUNT'];
  if (env != null && env.isNotEmpty) return ServiceAccount.load(expandHome(env), source: 'FRK_PLAY_SERVICE_ACCOUNT');
  if (play == null) {
    throw FrkException('no Google Play credentials. Add to release.yaml:\n'
        '  android:\n    play:\n      team: <name>     # frk keys import google --team <name> <key.json>\n'
        'or pass --credentials <key.json>, or set FRK_PLAY_SERVICE_ACCOUNT on CI.');
  }
  final dir = FrkStore.teamGoogleDir(play.team);
  if (play.serviceAccount != null) {
    return ServiceAccount.load(p.join(dir, play.serviceAccount!), source: 'frk store');
  }
  final keys = Directory(dir).existsSync()
      ? (Directory(dir).listSync().whereType<File>().where((f) => f.path.endsWith('.json')).map((f) => f.path).toList()
        ..sort())
      : <String>[];
  if (keys.isEmpty) {
    throw FrkException('no service-account key in $dir. Import one with: '
        'frk keys import google --team ${play.team} <key.json>');
  }
  if (keys.length > 1) {
    throw FrkException('$dir holds several keys (${keys.map(p.basename).join(', ')}). '
        'Pick one with android.play.service_account in release.yaml.');
  }
  return ServiceAccount.load(keys.single, source: 'frk store');
}

/// An access token for the Google Play Developer API, fetched with a
/// service-account JWT and refreshed a minute before it expires. Kept in
/// memory only.
class PlayAuth {
  PlayAuth(this.account, this.client, {DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final ServiceAccount account;
  final ApiClient client;
  final DateTime Function() _clock;
  String? _token;
  DateTime? _expires;

  Future<String> token() async {
    final now = _clock();
    if (_token != null && _expires != null && now.isBefore(_expires!.subtract(const Duration(minutes: 1)))) {
      return _token!;
    }
    final ApiResponse r;
    try {
      r = await client.send('POST', account.tokenUri,
          what: 'signing in to Google as ${account.clientEmail}',
          headers: {'Content-Type': 'application/x-www-form-urlencoded'},
          body: 'grant_type=${Uri.encodeQueryComponent('urn:ietf:params:oauth:grant-type:jwt-bearer')}'
              '&assertion=${account.assertion(now)}');
    } on ApiException catch (e) {
      throw ApiException('${e.message}\n${_tokenHint(e)}', statusCode: e.statusCode, reason: e.reason);
    }
    final doc = r.json;
    final token = doc['access_token'];
    if (token is! String || token.isEmpty) throw ApiException('Google returned no access token.');
    _token = token;
    _expires = now.add(Duration(seconds: (doc['expires_in'] as num?)?.toInt() ?? 3600));
    return token;
  }

  String _tokenHint(ApiException e) => switch (e.reason) {
        'invalid_grant' => 'The key was revoked or deleted, or this computer\'s clock is wrong. '
            'Check the key in Google Cloud (IAM & Admin → Service accounts) and the system time.',
        'invalid_client' ||
        'unauthorized_client' =>
          'The service account is disabled or the key does not belong to it.',
        _ => 'Check the network, the key file and the system time.',
      };
}

/// The piece size for resumable bundle uploads: 8 MiB (a multiple of the
/// 256 KiB Google requires). `FRK_PLAY_UPLOAD_CHUNK_BYTES` changes it in tests.
int playUploadChunkSize() {
  final override = int.tryParse(Platform.environment['FRK_PLAY_UPLOAD_CHUNK_BYTES'] ?? '');
  return override != null && override > 0 ? override : 8 * 1024 * 1024;
}

/// A thin Android Publisher API client for one app.
class PlayApi {
  PlayApi(this.auth, this.packageName, {Uri? base}) : base = base ?? playApiBase();

  final PlayAuth auth;
  final String packageName;
  final Uri base;

  Uri _url(String path) => base.resolve('androidpublisher/v3/applications/${Uri.encodeComponent(packageName)}/$path');

  Uri _uploadUrl(String path) =>
      base.resolve('upload/androidpublisher/v3/applications/${Uri.encodeComponent(packageName)}/$path');

  Future<Map<String, Object?>> _call(String method, String path,
      {required String what, Object? body, bool idempotent = true}) async {
    final token = await auth.token();
    try {
      final r = await auth.client.send(method, _url(path),
          what: what, headers: {'Authorization': 'Bearer $token'}, body: body, idempotent: idempotent);
      return r.json;
    } on ApiException catch (e) {
      throw ApiException('${e.message}\n${playHint(e, packageName, auth.account.clientEmail)}',
          statusCode: e.statusCode, reason: e.reason);
    }
  }

  /// A track's current releases, read without an edit (so an edit open
  /// elsewhere is not invalidated): name, lifecycle state and version codes.
  Future<List<Map<String, Object?>>> listReleases(String track) async {
    final doc = await _call('GET', 'tracks/${Uri.encodeComponent(track)}/releases',
        what: 'reading the $track releases of $packageName');
    return [for (final r in (doc['releases'] as List?) ?? const []) (r as Map).cast<String, Object?>()];
  }

  /// Opens an edit (a private draft; nothing changes until it is committed).
  /// It invalidates any other edit open for this account.
  Future<String> insertEdit() async {
    final doc =
        await _call('POST', 'edits', what: 'opening a Play edit for $packageName', body: const {}, idempotent: false);
    final id = doc['id'];
    if (id is! String) throw ApiException('Google Play returned no edit id.');
    return id;
  }

  /// The tracks in [editId]: name and releases.
  Future<List<Map<String, Object?>>> listTracks(String editId) async {
    final doc =
        await _call('GET', 'edits/${Uri.encodeComponent(editId)}/tracks', what: 'listing the tracks of $packageName');
    return [for (final t in (doc['tracks'] as List?) ?? const []) (t as Map).cast<String, Object?>()];
  }

  /// Uploads an Android App Bundle into [editId] with Google's resumable
  /// protocol, in [chunkSize] pieces. A piece that fails is not blindly sent
  /// again: frk asks Google how much arrived and carries on from there, up to
  /// [maxRecoveries] times. Returns the bundle's version code and the SHA-256
  /// Google computed.
  ///
  /// The upload session URL Google returns must be on the API's own host, so
  /// the token is never sent anywhere else.
  Future<({int versionCode, String? sha256})> uploadBundle(String editId, List<int> bytes,
      {int? chunkSize, int maxRecoveries = 5, void Function(int sent, int total)? progress}) async {
    final size = chunkSize ?? playUploadChunkSize();
    final total = bytes.length;
    Future<Map<String, String>> auth() async => {'Authorization': 'Bearer ${await this.auth.token()}'};
    try {
      final start = await this.auth.client.send(
            'POST',
            _uploadUrl('edits/${Uri.encodeComponent(editId)}/bundles')
                .replace(queryParameters: {'uploadType': 'resumable'}),
            what: 'starting the app bundle upload',
            headers: {
              ...await auth(),
              'X-Upload-Content-Type': 'application/octet-stream',
              'X-Upload-Content-Length': '$total',
            },
            body: const <int>[],
            idempotent: false,
          );
      final location = start.headers['location'];
      final session = location == null ? null : Uri.tryParse(location);
      if (session == null) throw ApiException('Google Play did not return an upload session for the bundle.');
      if (session.scheme != base.scheme || session.host != _uploadHost || session.port != base.port) {
        throw ApiException('Google Play returned an upload session on another address; frk did not use it.');
      }

      Map<String, Object?>? finish(ApiResponse r) => r.statusCode == 308 ? null : r.json;
      int received(ApiResponse r) {
        // "Range: bytes=0-N" is what Google has; no header means nothing yet.
        final m = RegExp(r'bytes=0-(\d+)').firstMatch(r.headers['range'] ?? '');
        return m == null ? 0 : int.parse(m[1]!) + 1;
      }

      var offset = 0;
      var recoveries = 0;
      Map<String, Object?>? done;
      while (done == null) {
        final end = offset + size < total ? offset + size : total;
        try {
          final r = await this.auth.client.send(
                'PUT',
                session,
                what: 'uploading the app bundle',
                headers: {
                  ...await auth(),
                  'Content-Type': 'application/octet-stream',
                  'Content-Range': total == 0 ? 'bytes */0' : 'bytes $offset-${end - 1}/$total',
                },
                body: bytes.sublist(offset, end),
                idempotent: false,
                accept: const {308},
                timeout: const Duration(minutes: 10),
              );
          done = finish(r);
          if (done == null) {
            offset = received(r);
            progress?.call(offset, total);
          }
        } on ApiException catch (e) {
          // 4xx other than 408/429 means the session is gone or the bundle
          // was refused: asking again won't help.
          final status = e.statusCode;
          final transient = status == null || status == 408 || status == 429 || status >= 500;
          if (!transient || recoveries >= maxRecoveries) rethrow;
          recoveries++;
          final r = await this.auth.client.send(
            'PUT',
            session,
            what: 'asking Google Play how much of the bundle arrived',
            headers: {...await auth(), 'Content-Range': 'bytes */$total'},
            body: const <int>[],
            accept: const {308},
          );
          done = finish(r);
          if (done == null) offset = received(r);
        }
      }
      final code = done['versionCode'];
      if (code is! num) throw ApiException('Google Play returned no version code for the bundle.');
      return (versionCode: code.toInt(), sha256: (done['sha256'] as String?)?.toLowerCase());
    } on ApiException catch (e) {
      throw ApiException('${e.message}\n${playHint(e, packageName, this.auth.account.clientEmail)}',
          statusCode: e.statusCode, reason: e.reason);
    }
  }

  String get _uploadHost => base.host;

  /// Replaces the releases of [track] in [editId].
  Future<void> updateTrack(String editId, String track, List<Map<String, Object?>> releases) =>
      _call('PUT', 'edits/${Uri.encodeComponent(editId)}/tracks/${Uri.encodeComponent(track)}',
          what: 'updating the $track track', body: {'track': track, 'releases': releases});

  /// Commits [editId]: the changes go live (or to review).
  ///
  /// Google's default cancels any changes already in review and resubmits
  /// everything; frk asks for an error instead unless [cancelInReview].
  Future<void> commitEdit(String editId, {bool changesNotSentForReview = false, bool cancelInReview = false}) {
    final query = [
      if (changesNotSentForReview) 'changesNotSentForReview=true',
      'changesInReviewBehavior=${cancelInReview ? 'CANCEL_IN_REVIEW_AND_SUBMIT' : 'ERROR_IF_IN_REVIEW'}',
    ].join('&');
    return _call('POST', 'edits/${Uri.encodeComponent(editId)}:commit?$query',
        what: 'committing the Play edit', idempotent: false);
  }

  /// The store listing of every language: language → API fields.
  Future<Map<String, Map<String, String>>> listListings(String editId) async {
    final doc = await _call('GET', 'edits/${Uri.encodeComponent(editId)}/listings', what: 'reading the store listings');
    return {
      for (final l in (doc['listings'] as List?) ?? const [])
        if (l is Map && l['language'] is String)
          l['language'] as String: {
            for (final e in l.entries)
              if (e.key != 'language' && e.key != 'kind' && e.value is String) '${e.key}': e.value as String
          }
    };
  }

  /// The app details: default language and contact fields.
  Future<Map<String, String>> getDetails(String editId) async {
    final doc = await _call('GET', 'edits/${Uri.encodeComponent(editId)}/details', what: 'reading the app details');
    return {
      for (final e in doc.entries)
        if (e.key != 'kind' && e.value is String) e.key: e.value as String
    };
  }

  /// Changes [fields] of one language's listing ([create]: a new language).
  Future<void> writeListing(String editId, String language, Map<String, String> fields, {required bool create}) =>
      _call(create ? 'PUT' : 'PATCH', 'edits/${Uri.encodeComponent(editId)}/listings/${Uri.encodeComponent(language)}',
          what: 'updating the $language listing', body: {'language': language, ...fields});

  /// Changes [fields] of the app details.
  Future<void> patchDetails(String editId, Map<String, String> fields) =>
      _call('PATCH', 'edits/${Uri.encodeComponent(editId)}/details', what: 'updating the app details', body: fields);

  /// Deletes [editId] without committing it.
  Future<void> deleteEdit(String editId) =>
      _call('DELETE', 'edits/${Uri.encodeComponent(editId)}', what: 'discarding the Play edit');
}

/// One release on a Play track, as the API reports it.
class PlayRelease {
  PlayRelease({required this.status, required this.versionCodes, this.name, this.userFraction});

  factory PlayRelease.fromJson(Map<String, Object?> json) => PlayRelease(
        status: (json['status'] as String?) ?? 'unknown',
        versionCodes: [for (final v in (json['versionCodes'] as List?) ?? const []) '$v'],
        name: json['name'] as String?,
        userFraction: (json['userFraction'] as num?)?.toDouble(),
      )..raw = json;

  /// `completed`, `inProgress` (staged rollout), `halted` or `draft`.
  final String status;

  /// The release as the API expects it in a track update, unchanged.
  Map<String, Object?> raw = const {};
  final List<String> versionCodes;
  final String? name;

  /// The staged-rollout fraction (0–1) of an `inProgress` or `halted` release.
  final double? userFraction;

  Map<String, Object?> toJson() => {
        'status': status,
        'version_codes': versionCodes,
        if (name != null) 'name': name,
        if (userFraction != null) 'user_fraction': userFraction,
      };
}

/// A Play track and its releases.
class PlayTrack {
  PlayTrack(this.name, this.releases);

  factory PlayTrack.fromJson(Map<String, Object?> json) => PlayTrack(
        (json['track'] as String?) ?? '?',
        [for (final r in (json['releases'] as List?) ?? const []) PlayRelease.fromJson((r as Map).cast())],
      );

  final String name;
  final List<PlayRelease> releases;

  Map<String, Object?> toJson() => {
        'track': name,
        'releases': [for (final r in releases) r.toJson()]
      };
}

/// The tracks every app has, in release order.
const standardTracks = ['internal', 'alpha', 'beta', 'production'];

/// A release as `applications.tracks.releases.list` reports it (no edit).
class PlayReleaseSummary {
  PlayReleaseSummary(this.name, this.state, this.versionCodes);

  factory PlayReleaseSummary.fromJson(Map<String, Object?> json) => PlayReleaseSummary(
        json['releaseName'] as String?,
        _state(json['releaseLifecycleState'] as String?),
        [
          for (final a in (json['activeArtifacts'] as List?) ?? const [])
            if (a is Map && a['versionCode'] != null) '${a['versionCode']}'
        ],
      );

  final String? name;

  /// draft, not sent for review, in review, approved (not published),
  /// rejected, published (including staged and halted rollouts), or unknown.
  final String state;
  final List<String> versionCodes;

  static String _state(String? s) => switch (s) {
        'RELEASE_LIFECYCLE_STATE_DRAFT' => 'draft',
        'RELEASE_LIFECYCLE_STATE_NOT_SENT_FOR_REVIEW' => 'not sent for review',
        'RELEASE_LIFECYCLE_STATE_IN_REVIEW' => 'in review',
        'RELEASE_LIFECYCLE_STATE_APPROVED_NOT_PUBLISHED' => 'approved, not published',
        'RELEASE_LIFECYCLE_STATE_NOT_APPROVED' => 'rejected',
        'RELEASE_LIFECYCLE_STATE_PUBLISHED' => 'published',
        _ => 'unknown',
      };

  Map<String, Object?> toJson() => {if (name != null) 'name': name, 'state': state, 'version_codes': versionCodes};
}

/// The releases on [tracks], read without an edit, so an edit open elsewhere
/// (an upload in progress) is not invalidated. Standard tracks are read
/// first: every app has them, so a 404 there means the app itself is unknown
/// and is reported as such. A custom track Google does not know maps to null.
Future<Map<String, List<PlayReleaseSummary>?>> readTrackReleases(PlayApi api, List<String> tracks) async {
  final ordered = [
    ...tracks.where(standardTracks.contains),
    ...tracks.where((t) => !standardTracks.contains(t)),
  ];
  final read = <String, List<PlayReleaseSummary>?>{};
  for (final t in ordered) {
    try {
      read[t] = [for (final r in await api.listReleases(t)) PlayReleaseSummary.fromJson(r)];
    } on ApiException catch (e) {
      if (e.statusCode != 404 || standardTracks.contains(t)) rethrow;
      read[t] = null;
    }
  }
  return {for (final t in tracks) t: read[t]};
}

/// What to do about a failed Play API call.
String playHint(ApiException e, String packageName, String clientEmail) {
  final message = e.message.toLowerCase();
  if (e.statusCode == 403 && (message.contains('has not been used') || message.contains('is disabled'))) {
    return 'Enable the Google Play Android Developer API for the service account\'s Google Cloud project: '
        'https://console.cloud.google.com/apis/library/androidpublisher.googleapis.com';
  }
  if (e.message.contains('CHANGES_ALREADY_IN_REVIEW') || e.reason == 'CHANGES_ALREADY_IN_REVIEW') {
    return 'Other changes to this app are in review in Play Console. Wait for that review, or pass '
        '--cancel-in-review to cancel it and send everything for review again.';
  }
  return switch (e.statusCode) {
    401 => 'The access token was refused. Check the key and this computer\'s clock.',
    403 => 'In Play Console → Users and permissions, invite $clientEmail and give it access to $packageName. '
        'Google Cloud IAM roles do not grant Play Console access. New permissions can take a while to apply.',
    404 => 'Google Play has no app $packageName that this account can see. Check application_id, and that the '
        'app exists in Play Console (the very first upload of a new app must be made in Play Console).',
    _ => 'Try again later; if it keeps failing, check https://status.cloud.google.com.',
  };
}

/// One check made by [validatePlayAccess].
class PlayCheck {
  PlayCheck(this.name, this.ok, this.message);
  final String name;
  final bool ok;
  final String message;
  Map<String, Object?> toJson() => {'check': name, 'ok': ok, 'message': message};
}

/// Checks that [account] can sign in and read [packageName], without changing
/// anything: it reads the production releases, opening no edit. This shows
/// the account can see the app; it does not prove it may release.
Future<List<PlayCheck>> validatePlayAccess(ServiceAccount account, String packageName, ApiClient client,
    {Uri? base}) async {
  final checks = <PlayCheck>[
    PlayCheck('credentials', true, '${account.clientEmail} (${account.source}: ${account.path})'),
  ];
  final auth = PlayAuth(account, client);
  try {
    await auth.token();
    checks.add(PlayCheck('sign-in', true, 'signed in to Google as ${account.clientEmail}'));
  } on ApiException catch (e) {
    checks.add(PlayCheck('sign-in', false, e.message));
    return checks;
  }
  // No edit: opening one would invalidate an edit this account already has
  // open (https://developers.google.com/android-publisher/edits).
  final api = PlayApi(auth, packageName, base: base);
  try {
    final releases = await api.listReleases('production');
    checks.add(PlayCheck('app access', true,
        'can read $packageName (production: ${releases.length} release${releases.length == 1 ? '' : 's'})'));
  } on ApiException catch (e) {
    checks.add(PlayCheck('app access', false, e.message));
  }
  return checks;
}
