import 'dart:io';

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

/// The files `pull` writes for [m]: path (relative to the repository) → content.
Map<String, String> metadataFiles(PlayMetadata m) {
  final files = <String, String>{
    'store/store.yaml': '# frk store metadata (see doc/publishing.md).\nschema_version: $storeSchemaVersion\n',
  };
  if (m.details.isNotEmpty) files['store/google/details.yaml'] = _yamlFile(m.details, detailKeys);
  for (final locale in (m.listings.keys.toList()..sort())) {
    final l = m.listings[locale]!;
    files['store/google/$locale/listing.yaml'] = _yamlFile(l, listingKeys);
    if (l['fullDescription'] != null) files['store/google/$locale/$fullDescriptionFile'] = '${l['fullDescription']}\n';
  }
  return files;
}

/// One difference between store/ and Google Play.
class MetadataChange {
  MetadataChange(this.scope, this.field, this.local, this.remote);

  /// `details`, or a language code.
  final String scope;

  /// The API field name.
  final String field;
  final String? local;
  final String? remote;

  /// `add` (no remote value or a new language), `update`, or `remote-only`
  /// (Google has it and store/ does not manage it: kept).
  String get kind => local == null
      ? 'remote-only'
      : remote == null
          ? 'add'
          : 'update';

  String describe() {
    final name = _local(field);
    String show(String v) {
      final one = v.replaceAll('\n', '⏎');
      return one.length > 60 ? '"${one.substring(0, 57)}…" (${v.runes.length} characters)' : '"$one"';
    }

    return switch (kind) {
      'add' => '+ $scope $name: ${show(local!)}',
      'update' => '~ $scope $name: ${show(remote!)} → ${show(local!)}',
      _ when field == 'language' => '= $scope: this language is only in Google Play (kept)',
      _ => '= $scope $name: only in Google Play (kept)',
    };
  }
}

/// The differences, details first, then languages in order. A language only
/// in Google Play is kept and reported once.
List<MetadataChange> diffMetadata(PlayMetadata local, PlayMetadata remote) {
  final changes = <MetadataChange>[];
  for (final field in detailKeys.keys) {
    final l = local.details[field];
    final r = remote.details[field];
    // "" clears an optional field, so it matches one Play does not have.
    if (l != null && l != (r ?? (l.isEmpty ? '' : null))) changes.add(MetadataChange('details', field, l, r));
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
      if (lv != null && lv != rv) changes.add(MetadataChange(locale, field, lv, rv));
    }
  }
  return changes;
}
