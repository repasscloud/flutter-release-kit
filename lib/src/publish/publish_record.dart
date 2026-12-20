import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'redact.dart';

/// A record of one store change, kept next to the release it changed:
/// `dist/<tag>/publish/<provider>-<command>-<time>.json`.
///
/// It is updated after every step, so when a run stops part-way (a dropped
/// connection while committing, a closed laptop) the next run can say what
/// happened and check the store before doing anything again. It holds no
/// tokens, keys, host names or absolute paths, and its messages are redacted.
/// `frk verify` ignores the folder: it checks only the release's own files.
class PublishRecord {
  PublishRecord._(this.file, this.data);

  /// Starts a record for [command] (`upload`, …) of [tag] on [provider].
  factory PublishRecord.start(String dist,
      {required String provider,
      required String command,
      required String tag,
      required Map<String, Object?> details,
      DateTime? now}) {
    final time = (now ?? DateTime.now()).toUtc();
    final stamp = time.toIso8601String().replaceAll(RegExp(r'[-:]'), '').split('.').first;
    final dir = Directory(p.join(dist, 'publish'))..createSync(recursive: true);
    var file = File(p.join(dir.path, '$provider-$command-${stamp}Z.json'));
    for (var n = 2; file.existsSync(); n++) {
      file = File(p.join(dir.path, '$provider-$command-${stamp}Z-$n.json'));
    }
    final record = PublishRecord._(file, {
      'schemaVersion': schemaVersion,
      'provider': provider,
      'command': command,
      'tag': tag,
      ...details,
      'status': 'started',
      'startedAt': time.toIso8601String(),
      'steps': <Map<String, Object?>>[],
    });
    record._write(time);
    return record;
  }

  static const schemaVersion = 1;

  final File file;
  final Map<String, Object?> data;

  String get status => data['status'] as String;

  /// Records that the run reached [status], with optional [details] and a
  /// [message] (redacted before it is written).
  void update(String status, {Map<String, Object?> details = const {}, String? message, DateTime? now}) {
    final time = (now ?? DateTime.now()).toUtc();
    data
      ..addAll(details)
      ..['status'] = status;
    (data['steps'] as List).add({
      'status': status,
      'at': time.toIso8601String(),
      if (message != null) 'message': redact(message),
    });
    _write(time);
  }

  void _write(DateTime time) {
    data['updatedAt'] = time.toIso8601String();
    final tmp = File('${file.path}.tmp')..writeAsStringSync('${const JsonEncoder.withIndent('  ').convert(data)}\n');
    tmp.renameSync(file.path);
  }

  /// The newest record in `dist/<tag>/publish/` for [provider] and [command]
  /// whose fields include [match], or null.
  static PublishRecord? latest(String dist,
      {required String provider, required String command, Map<String, Object?> match = const {}}) {
    final dir = Directory(p.join(dist, 'publish'));
    if (!dir.existsSync()) return null;
    final files = dir
        .listSync()
        .whereType<File>()
        .where((f) => p.basename(f.path).startsWith('$provider-$command-') && f.path.endsWith('.json'))
        .toList()
      // `…Z.json` is the first of its second, `…Z-2.json` the next.
      ..sort((a, b) => a.path.replaceFirst('Z.json', 'Z-1.json').compareTo(b.path.replaceFirst('Z.json', 'Z-1.json')));
    for (final f in files.reversed) {
      try {
        final doc = jsonDecode(f.readAsStringSync());
        if (doc is! Map<String, Object?>) continue;
        if (match.entries.every((e) => doc[e.key] == e.value)) return PublishRecord._(f, doc);
      } on FormatException {
        continue;
      }
    }
    return null;
  }

  /// The path to show: relative to [root].
  String shown(String root) => p.relative(file.path, from: root);
}
