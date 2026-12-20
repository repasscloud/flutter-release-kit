import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:http/http.dart' as http;

import '../links.dart';
import '../shell.dart';
import 'redact.dart';

/// A failed store API call. The message is already redacted.
class ApiException extends FrkException {
  ApiException(super.message, {this.statusCode, this.reason});

  /// The HTTP status, or null for a network failure.
  final int? statusCode;

  /// The provider's error reason or status text, when it gave one
  /// (for example `PERMISSION_DENIED`).
  final String? reason;
}

/// A response from [ApiClient.send].
class ApiResponse {
  ApiResponse(this.statusCode, this.headers, this.bodyBytes);
  final int statusCode;
  final Map<String, String> headers;
  final List<int> bodyBytes;

  String get body => utf8.decode(bodyBytes, allowMalformed: true);

  /// The body as a JSON object (an empty map for an empty body).
  Map<String, Object?> get json {
    if (bodyBytes.isEmpty) return const {};
    final Object? doc;
    try {
      doc = jsonDecode(body);
    } on FormatException {
      // The exception quotes the body, which may hold a token: say nothing of it.
      throw ApiException('the server sent a response that is not valid JSON (HTTP $statusCode, '
          '${bodyBytes.length} bytes).');
    }
    if (doc is! Map<String, Object?>) {
      throw ApiException('the server sent JSON that is not an object (HTTP $statusCode, ${doc.runtimeType}).');
    }
    return doc;
  }
}

/// HTTP for store APIs: bounded retries with backoff for network failures,
/// 408, 429 and 5xx (honouring `Retry-After`), a timeout per attempt, and
/// error messages that never contain a token or key.
///
/// Only requests marked [ApiRequest.idempotent] are retried after the server
/// may have acted on them; others are retried only when they never reached it.
class ApiClient {
  ApiClient({
    http.Client? client,
    this.maxAttempts = 5,
    this.timeout = const Duration(minutes: 2),
    Future<void> Function(Duration)? sleep,
    Random? random,
  })  : _client = client ?? http.Client(),
        _sleep = sleep ?? Future.delayed,
        _random = random ?? Random();

  final http.Client _client;
  final int maxAttempts;
  final Duration timeout;
  final Future<void> Function(Duration) _sleep;
  final Random _random;

  /// Sent with every request. Names the tool only; nothing about the user.
  static const userAgent = 'flutter_release_kit/$packageVersion';

  static const _retryStatuses = {408, 429, 500, 502, 503, 504};

  void close() => _client.close();

  /// Sends a request and returns a 2xx response (or one whose status is in
  /// [accept], such as a resumable upload's 308), or throws [ApiException].
  Future<ApiResponse> send(
    String method,
    Uri url, {
    required String what,
    Map<String, String> headers = const {},
    Object? body,
    bool idempotent = true,
    Duration? timeout,
    Set<int> accept = const {},
  }) async {
    final bytes = switch (body) {
      null => null,
      final String s => utf8.encode(s),
      final List<int> b => b,
      _ => utf8.encode(jsonEncode(body)),
    };
    final allHeaders = {
      'User-Agent': userAgent,
      if (body != null && body is! String && body is! List<int>) 'Content-Type': 'application/json; charset=utf-8',
      ...headers,
    };
    for (var attempt = 1;; attempt++) {
      final request = http.Request(method, url)..headers.addAll(allHeaders);
      // A 3xx the caller handles (308 Resume Incomplete) is not a redirect.
      if (accept.isNotEmpty) request.followRedirects = false;
      if (bytes != null) request.bodyBytes = bytes;
      try {
        final streamed = await _client.send(request).timeout(timeout ?? this.timeout);
        final responseBytes = await streamed.stream.toBytes().timeout(timeout ?? this.timeout);
        final response = ApiResponse(streamed.statusCode, streamed.headers, responseBytes);
        if ((response.statusCode >= 200 && response.statusCode < 300) || accept.contains(response.statusCode)) {
          return response;
        }
        final retryable = _retryStatuses.contains(response.statusCode) && (idempotent || response.statusCode == 429);
        if (retryable && attempt < maxAttempts) {
          await _sleep(_delay(attempt, response.headers['retry-after']));
          continue;
        }
        throw _httpError(what, response);
      } on ApiException {
        rethrow;
      } on Object catch (e) {
        if (e is! SocketException && e is! TimeoutException && e is! http.ClientException && e is! HandshakeException) {
          rethrow;
        }
        // No response does not prove the request never arrived: a server can
        // apply an upload or commit and then drop the connection. Only
        // requests that are safe to repeat are retried.
        if (idempotent && attempt < maxAttempts) {
          await _sleep(_delay(attempt, null));
          continue;
        }
        throw ApiException('$what failed: ${redact(_networkMessage(e))} '
            '(after $attempt attempt${attempt == 1 ? '' : 's'}). '
            '${idempotent ? 'Check the network connection and try again.' : 'It may or may not have reached the server, so frk did not repeat it; check the store before trying again.'}');
      }
    }
  }

  /// Exponential backoff (1 s, 2 s, 4 s, … up to 30 s) with jitter, or the
  /// server's Retry-After, as seconds or an HTTP date (RFC 9110), capped at
  /// 60 s.
  Duration _delay(int attempt, String? retryAfter) {
    final value = retryAfter?.trim() ?? '';
    final seconds = int.tryParse(value);
    if (seconds != null && seconds >= 0) return Duration(seconds: min(seconds, 60));
    if (value.isNotEmpty) {
      try {
        final wait = HttpDate.parse(value).difference(DateTime.now().toUtc());
        return wait.isNegative
            ? Duration.zero
            : (wait > const Duration(seconds: 60) ? const Duration(seconds: 60) : wait);
      } on HttpException {
        // Not a date either: back off as usual.
      }
    }
    final base = min(30000, 1000 * pow(2, attempt - 1).toInt());
    return Duration(milliseconds: base ~/ 2 + _random.nextInt(base ~/ 2 + 1));
  }
}

String _networkMessage(Object e) => switch (e) {
      TimeoutException() => 'no answer in time',
      SocketException(:final message, :final osError) => osError?.message ?? message,
      http.ClientException(:final message) => message,
      _ => '$e',
    };

/// An [ApiException] for a non-2xx response, using the Google-style
/// `{"error": {"message", "status"}}` or Apple-style `{"errors": [{"detail"}]}`
/// body when there is one.
ApiException _httpError(String what, ApiResponse response) {
  String? detail;
  String? reason;
  try {
    final doc = jsonDecode(response.body);
    if (doc is Map) {
      final error = doc['error'];
      if (error is Map) {
        detail = error['message'] as String?;
        reason = error['status'] as String?;
      } else if (error is String) {
        reason = error;
        detail = doc['error_description'] as String?;
      }
      final errors = doc['errors'];
      if (errors is List && errors.isNotEmpty && errors.first is Map) {
        final first = errors.first as Map;
        detail = (first['detail'] ?? first['title']) as String?;
        reason = first['code'] as String?;
      }
    }
  } on FormatException {
    // Not JSON (or cut short). Its text is not shown: a truncated body can
    // hold part of a credential that redaction cannot recognise.
  }
  final type = response.headers['content-type']?.split(';').first.trim();
  final text = detail ??
      (response.bodyBytes.isEmpty
          ? null
          : '${type == null || type.isEmpty ? '' : '$type, '}${response.bodyBytes.length} bytes, not shown');
  // A reason is a short code such as PERMISSION_DENIED or invalid_grant;
  // anything else is dropped rather than trusted.
  final code = reason != null && RegExp(r'^[A-Za-z][A-Za-z0-9_.-]{0,63}$').hasMatch(reason) ? reason : null;
  return ApiException(
      redact(
          '$what failed: HTTP ${response.statusCode}${code == null ? '' : ' $code'}${text == null ? '' : ': $text'}'),
      statusCode: response.statusCode,
      reason: code);
}
