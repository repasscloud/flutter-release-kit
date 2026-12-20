import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import '../shell.dart';

/// Store metadata kept in the repository, Google Play half of the #22 layout:
///
/// ```
/// store/store.yaml                         schema_version: 1
/// store/google/details.yaml                default_language, contact_*
/// store/google/<locale>/listing.yaml       title, short_description, video
/// store/google/<locale>/full_description.txt
/// store/google/<locale>/release_notes.txt  "What's new" for the next upload
/// store/google/.last-pull.json            what Google Play had at the last pull
/// ```
///
/// A field that is absent locally is not managed by frk: the remote value is
/// kept. Locales are the folders under store/google/.
const storeSchemaVersion = 1;

/// API field → local key, for a language's listing.
const listingKeys = {'title': 'title', 'shortDescription': 'short_description', 'video': 'video'};

/// API field → local key, for the app details.
const detailKeys = {
  'defaultLanguage': 'default_language',
  'contactEmail': 'contact_email',
  'contactPhone': 'contact_phone',
  'contactWebsite': 'contact_website',
};

/// The listing field kept in its own text file.
const fullDescriptionFile = 'full_description.txt';

/// A language's "What's new" text for the next upload. Release notes belong to
/// a release, not the listing: `upload` sends them, `diff` and `apply` don't.
const releaseNotesFile = 'release_notes.txt';

/// Google Play's limit for release notes, per language.
const releaseNotesLimit = 500;

/// What Google Play had at the last `pull`, as hashes (store/-relative).
const snapshotPath = 'google/.last-pull.json';

/// The listing fields frk manages, in API names.
const managedListingFields = {
  ...{'title', 'shortDescription', 'video'},
  'fullDescription'
};

/// Google Play's length limits, in characters.
const listingLimits = {'title': 30, 'shortDescription': 80, 'fullDescription': 4000};

/// Google Play metadata: details and listings by language, in API field names.
class PlayMetadata {
  PlayMetadata(this.details, this.listings);
  final Map<String, String> details;
  final Map<String, Map<String, String>> listings;
}

String storeRoot(String repo) => p.join(repo, 'store');

/// Reads store/ (null when there is no store/store.yaml). Throws on a bad
/// layout, unknown keys or values over Google's limits.
PlayMetadata? readLocalMetadata(String repo) {
  final root = storeRoot(repo);
  final manifest = File(p.join(root, 'store.yaml'));
  if (!manifest.existsSync()) return null;
  final doc = _yamlMap(manifest.path);
  final version = doc['schema_version'];
  if (version is! int || version > storeSchemaVersion) {
    throw FrkException('${manifest.path}: schema_version $version is not supported by this frk (up to '
        '$storeSchemaVersion).');
  }
  final google = p.join(root, 'google');
  final details = <String, String>{};
  final detailsFile = File(p.join(google, 'details.yaml'));
  if (detailsFile.existsSync()) details.addAll(_fields(detailsFile.path, detailKeys));
  final listings = <String, Map<String, String>>{};
  if (Directory(google).existsSync()) {
    final locales = Directory(google).listSync().whereType<Directory>().toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    for (final dir in locales) {
      final locale = p.basename(dir.path);
      if (!RegExp(r'^[a-z]{2,3}(-[A-Za-z0-9]{2,8})*$').hasMatch(locale)) {
        throw FrkException('${dir.path}: $locale is not a language code such as en-US.');
      }
      final fields = <String, String>{};
      final listing = File(p.join(dir.path, 'listing.yaml'));
      if (listing.existsSync()) fields.addAll(_fields(listing.path, listingKeys));
      final full = File(p.join(dir.path, fullDescriptionFile));
      if (full.existsSync()) fields['fullDescription'] = _fromTextFile(full.readAsStringSync());
      listings[locale] = fields;
    }
  }
  final problems = validateMetadata(PlayMetadata(details, listings));
  if (problems.isNotEmpty) throw FrkException('store/ has problems:\n  ${problems.join('\n  ')}');
  return PlayMetadata(details, listings);
}

/// Values over Google's limits, and malformed contact fields.
List<String> validateMetadata(PlayMetadata m) => [
      for (final entry in m.listings.entries)
        for (final limit in listingLimits.entries)
          if ((entry.value[limit.key]?.runes.length ?? 0) > limit.value)
            '${entry.key} ${_local(limit.key)}: ${entry.value[limit.key]!.runes.length} characters, '
                'Google Play allows ${limit.value}',
      if (m.details['contactEmail'] != null && !m.details['contactEmail']!.contains('@'))
        'details contact_email is not an email address (Google Play requires one)',
      if (m.details['defaultLanguage'] == '') 'details default_language cannot be empty',
      // An empty website or phone clears it; both are optional on Play.
      if ((m.details['contactWebsite'] ?? '').isNotEmpty &&
          !RegExp(r'^https?://').hasMatch(m.details['contactWebsite']!))
        'details contact_website must start with https:// or http:// (or be "" to remove it)',
    ];

String _local(String apiField) => listingKeys[apiField] ?? detailKeys[apiField] ?? 'full_description';

YamlMap _yamlMap(String path) {
  final Object? doc;
  try {
    doc = loadYaml(File(path).readAsStringSync());
  } on YamlException catch (e) {
    throw FrkException('$path: ${e.message}');
  }
  if (doc == null) return YamlMap();
  if (doc is! YamlMap) throw FrkException('$path must be a mapping (key: value lines).');
  return doc;
}

Map<String, String> _fields(String path, Map<String, String> keys) {
  final doc = _yamlMap(path);
  final byLocal = {for (final e in keys.entries) e.value: e.key};
  final out = <String, String>{};
  for (final e in doc.entries) {
    final api = byLocal['${e.key}'] ??
        (throw FrkException("$path: unknown setting '${e.key}'. Allowed: ${keys.values.join(', ')}."));
    if (e.value is YamlMap || e.value is YamlList || e.value == null) {
      throw FrkException('$path: ${e.key} must be text (leave it out to keep the value in Google Play).');
    }
    out[api] = '${e.value}';
  }
  return out;
}

/// Text files end with one newline that is not part of the value. A file
/// saved with Windows line endings (CRLF) reads the same as one with LF.
String _fromTextFile(String text) {
  final lf = text.replaceAll('\r\n', '\n');
  return lf.endsWith('\n') ? lf.substring(0, lf.length - 1) : lf;
}

/// A single-line YAML file of `key: "value"` lines (JSON-quoted, so any text
/// round-trips), in a fixed order.
String _yamlFile(Map<String, String> values, Map<String, String> keys) {
  final b = StringBuffer();
  for (final e in keys.entries) {
    final v = values[e.key];
    if (v != null) b.writeln('${e.value}: ${_quote(v)}');
  }
  return b.toString();
}

String _quote(String s) {
  final b = StringBuffer('"');
  for (final r in s.runes) {
    switch (r) {
      case 0x22:
        b.write(r'\"');
      case 0x5c:
        b.write(r'\\');
      case 0x0a:
        b.write(r'\n');
      case 0x0d:
        b.write(r'\r');
      case 0x09:
        b.write(r'\t');
      default:
        b.write(r < 0x20 ? '\\u${r.toRadixString(16).padLeft(4, '0')}' : String.fromCharCode(r));
    }
  }
  return (b..write('"')).toString();
}

/// `store/google/<locale>/release_notes.txt` for every language that has one:
/// language → text. Empty when there is no store/store.yaml.
Map<String, String> readLocalReleaseNotes(String repo) {
  final root = storeRoot(repo);
  if (!File(p.join(root, 'store.yaml')).existsSync()) return const {};
  final google = Directory(p.join(root, 'google'));
  if (!google.existsSync()) return const {};
  final notes = <String, String>{};
  final dirs = google.listSync().whereType<Directory>().toList()..sort((a, b) => a.path.compareTo(b.path));
  for (final dir in dirs) {
    final f = File(p.join(dir.path, releaseNotesFile));
    if (!f.existsSync()) continue;
    final text = _fromTextFile(f.readAsStringSync()).trim();
    if (text.isEmpty) throw FrkException('${f.path} is empty; delete it, or write the release notes in it.');
    if (text.runes.length > releaseNotesLimit) {
      throw FrkException('${f.path}: ${text.runes.length} characters, Google Play allows $releaseNotesLimit.');
    }
    notes[p.basename(dir.path)] = text;
  }
  return notes;
}

String _hash(String value) => sha256.convert(utf8.encode(value)).toString();

/// Hashes of the managed values in [m], keyed `details/<field>` or
/// `<language>/<field>`: what `pull` saw, without copying the text again.
Map<String, String> metadataSnapshot(PlayMetadata m) => {
      for (final e in m.details.entries)
        if (detailKeys.containsKey(e.key) && e.value.isNotEmpty) 'details/${e.key}': _hash(e.value),
      for (final l in m.listings.entries)
        for (final f in l.value.entries)
          if (managedListingFields.contains(f.key) && f.value.isNotEmpty) '${l.key}/${f.key}': _hash(f.value),
    };

/// A value's snapshot hash. Empty and absent are the same: "" clears an
/// optional detail, and Google Play may then leave the field out or send it
/// empty, so neither may look like a change.
String? _baseline(String? value) => value == null || value.isEmpty ? null : _hash(value);

/// The next snapshot: a field's baseline moves to Google Play's value only
/// when store/ and Google Play now agree on it (just pulled, just applied, or
/// already equal). Any other field keeps its earlier baseline, so a Play
/// Console change that frk skipped or kept stays visible as stale or a
/// conflict until it is really settled.
Map<String, String> advanceSnapshot(Map<String, String>? previous, PlayMetadata local, PlayMetadata remote) {
  final next = {...?previous};
  void settle(String key, String? l, String? r) {
    final lh = _baseline(l), rh = _baseline(r);
    if (lh != rh) return; // not settled: keep the earlier baseline
    rh == null ? next.remove(key) : next[key] = rh;
  }

  for (final f in detailKeys.keys) {
    settle('details/$f', local.details[f], remote.details[f]);
  }
  final languages = {...local.listings.keys, ...remote.listings.keys};
  for (final lang in languages) {
    for (final f in managedListingFields) {
      settle('$lang/$f', local.listings[lang]?[f], remote.listings[lang]?[f]);
    }
  }
  return next;
}

/// The snapshot file's content.
String snapshotFile(Map<String, String> snapshot) => '${const JsonEncoder.withIndent('  ').convert({
          'schema': 1,
          'note': 'Written by frk publish google listing pull; '
              'lets diff and apply see what changed in Google Play since. Commit it with store/.',
          'values': Map.fromEntries(snapshot.entries.toList()..sort((a, b) => a.key.compareTo(b.key)))
        })}\n';

/// The snapshot from the last pull, or null when there is none.
Map<String, String>? readSnapshot(String repo) {
  final f = File(p.join(storeRoot(repo), snapshotPath));
  if (!f.existsSync()) return null;
  try {
    final doc = jsonDecode(f.readAsStringSync());
    final values = doc is Map ? doc['values'] : null;
    if (values is! Map) throw const FormatException();
    return {for (final e in values.entries) '${e.key}': '${e.value}'};
  } on FormatException {
    throw FrkException('${f.path} is damaged; run frk publish google listing pull --force to write it again.');
  }
}

/// Listing fields Google Play returned that frk does not manage, as
/// `<language> <field>`: kept as they are, and reported.
List<String> unsupportedFields(PlayMetadata remote) => [
      for (final l in (remote.listings.keys.toList()..sort()))
        for (final f in (remote.listings[l]!.keys.toList()..sort()))
          if (!managedListingFields.contains(f)) '$l $f',
    ];

/// The files `pull` writes for [m] (and [releaseNotes] by language): path
/// (relative to the repository) → content.
Map<String, String> metadataFiles(PlayMetadata m, {Map<String, String> releaseNotes = const {}}) {
  final files = <String, String>{
    'store/store.yaml': '# frk store metadata (see doc/publishing.md).\nschema_version: $storeSchemaVersion\n',
  };
  if (m.details.isNotEmpty) files['store/google/details.yaml'] = _yamlFile(m.details, detailKeys);
  for (final locale in (m.listings.keys.toList()..sort())) {
    final l = m.listings[locale]!;
    files['store/google/$locale/listing.yaml'] = _yamlFile(l, listingKeys);
    if (l['fullDescription'] != null) files['store/google/$locale/$fullDescriptionFile'] = '${l['fullDescription']}\n';
  }
  for (final e in releaseNotes.entries) {
    files['store/google/${e.key}/$releaseNotesFile'] = '${e.value}\n';
  }
  return files;
}

/// One difference between store/ and Google Play.
class MetadataChange {
  MetadataChange(this.scope, this.field, this.local, this.remote, {this.since});

  /// `details`, or a language code.
  final String scope;

  /// The API field name.
  final String field;
  final String? local;
  final String? remote;

  /// Set when Google Play changed this value since the last pull: `stale`
  /// (store/ still has what was pulled, so applying would undo the change)
  /// or `conflict` (store/ was edited too). `unsupported`: a field frk
  /// doesn't manage.
  final String? since;

  /// `add` (no remote value or a new language), `update`, `remote-only`
  /// (Google has it and store/ does not manage it: kept), or [since].
  String get kind =>
      since ??
      (local == null
          ? 'remote-only'
          : remote == null
              ? 'add'
              : 'update');

  /// Whether `apply` sends it.
  bool get applies => kind == 'add' || kind == 'update';

  String describe() {
    final name = _local(field);
    String show(String v) {
      final one = v.replaceAll('\n', '⏎');
      return one.length > 60 ? '"${one.substring(0, 57)}…" (${v.runes.length} characters)' : '"$one"';
    }

    return switch (kind) {
      'add' => '+ $scope $name: ${show(local!)}',
      'update' => '~ $scope $name: ${show(remote!)} → ${show(local!)}',
      'stale' => '! $scope $name: changed in Google Play since the last pull (kept); pull again to take it',
      'conflict' => '! $scope $name: changed both here and in Google Play since the last pull: '
          '${show(remote ?? '')} in Google Play, ${show(local!)} here',
      'unsupported' => '= $scope $field: not managed by frk (kept)',
      _ when field == 'language' => '= $scope: this language is only in Google Play (kept)',
      _ => '= $scope $name: only in Google Play (kept)',
    };
  }
}

/// The differences, details first, then languages in order. A language only
/// in Google Play is kept and reported once, as is a field frk doesn't manage.
///
/// With the [snapshot] from the last pull, a value Google Play changed since
/// is marked `stale` (store/ still has the old value) or `conflict` (store/
/// was edited too), so `apply` never silently undoes a Play Console edit.
List<MetadataChange> diffMetadata(PlayMetadata local, PlayMetadata remote, {Map<String, String>? snapshot}) {
  final changes = <MetadataChange>[];
  MetadataChange change(String scope, String field, String l, String? r) {
    if (snapshot == null) return MetadataChange(scope, field, l, r);
    final seen = snapshot['$scope/$field'];
    final remoteChanged = seen != _baseline(r);
    if (!remoteChanged) return MetadataChange(scope, field, l, r);
    final localEdited = seen != _baseline(l);
    return MetadataChange(scope, field, l, r, since: localEdited ? 'conflict' : 'stale');
  }

  for (final field in detailKeys.keys) {
    final l = local.details[field];
    final r = remote.details[field];
    // "" clears an optional field, so it matches one Play does not have.
    if (l != null && l != (r ?? (l.isEmpty ? '' : null))) changes.add(change('details', field, l, r));
  }
  final locales = {...local.listings.keys, ...remote.listings.keys}.toList()..sort();
  for (final locale in locales) {
    final l = local.listings[locale];
    final r = remote.listings[locale];
    if (l == null) {
      changes.add(MetadataChange(locale, 'language', null, 'present'));
      continue;
    }
    for (final field in [...listingKeys.keys, 'fullDescription']) {
      final lv = l[field];
      final rv = r?[field];
      if (lv != null && lv != rv) changes.add(change(locale, field, lv, rv));
    }
    for (final f in ((r?.keys.toList() ?? <String>[])..sort())) {
      if (!managedListingFields.contains(f)) changes.add(MetadataChange(locale, f, null, r![f], since: 'unsupported'));
    }
  }
  return changes;
}
