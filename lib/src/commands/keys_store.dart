import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../android_tools.dart';
import '../output.dart';
import '../secrets.dart';
import '../shell.dart';
import '../store.dart';

/// Days before an Apple certificate or profile expires that frk starts
/// warning. (Apple items last a year; Android upload certificates decades.)
const storeWarningDays = 30;

/// One file in the frk store, as `frk keys status` reports it.
class StoreItem {
  StoreItem({
    required this.kind,
    required this.path,
    this.owner,
    this.sha256,
    this.validUntil,
    this.usedBy,
    this.problem,
    this.note,
  });

  /// android-keystore, certificate, provisioning-profile, p12, service-account.
  final String kind;
  final String path;
  final String? owner;
  final String? sha256;
  final DateTime? validUntil;

  /// The app (Android) or team the item belongs to.
  final String? usedBy;
  final String? problem;
  final String? note;

  /// ok, expiring, expired, problem or unknown (expiry can't be read).
  String status(DateTime now) {
    if (problem != null) return 'problem';
    final until = validUntil;
    if (until == null) return 'unknown';
    if (until.isBefore(now)) return 'expired';
    if (until.difference(now).inDays <= storeWarningDays) return 'expiring';
    return 'ok';
  }

  Map<String, Object?> toJson(DateTime now) => {
        'kind': kind,
        'path': path,
        'status': status(now),
        if (owner != null) 'owner': owner,
        if (sha256 != null) 'sha256': sha256,
        if (validUntil != null) 'valid_until': validUntil!.toIso8601String().substring(0, 10),
        if (usedBy != null) 'used_by': usedBy,
        if (problem != null) 'problem': problem,
        if (note != null) 'note': note,
      };
}

/// Reads a certificate file (PEM or DER) with keytool.
Certificate? readCertificateFile(String path) {
  if (which('keytool') == null) return null;
  final r = capture('keytool', ['-J-Duser.language=en', '-J-Duser.country=US', '-printcert', '-file', path]);
  if (r.exitCode != 0) return null;
  return parseKeytool('${r.stdout}');
}

/// The name, team and expiry of a provisioning profile (macOS only: the
/// profile is a signed CMS message that `security cms -D` opens).
({String? name, String? team, DateTime? expires})? readProvisioningProfile(String path) {
  if (!Platform.isMacOS) return null;
  final r = capture('security', ['cms', '-D', '-i', path]);
  if (r.exitCode != 0) return null;
  return parseProfilePlist('${r.stdout}');
}

/// The fields `frk keys status` shows, from a decoded profile plist.
({String? name, String? team, DateTime? expires}) parseProfilePlist(String plist) {
  String? value(String key, String type) =>
      RegExp('<key>$key</key>\\s*<$type>([^<]*)</$type>').firstMatch(plist)?[1]?.trim();
  final team = RegExp(r'<key>TeamIdentifier</key>\s*<array>\s*<string>([^<]*)</string>').firstMatch(plist)?[1];
  final expires = value('ExpirationDate', 'date');
  return (name: value('Name', 'string'), team: team, expires: expires == null ? null : DateTime.tryParse(expires));
}

/// Every item in the frk store, in a stable order. With [android] false,
/// apps' keystores are not opened (no keytool runs, no secrets are read).
List<StoreItem> storeItems({bool android = true}) {
  final items = <StoreItem>[];
  final appsDir = Directory(p.join(FrkStore.root, 'apps'));
  if (android && appsDir.existsSync()) {
    final apps = appsDir.listSync().whereType<Directory>().map((d) => p.basename(d.path)).toList()..sort();
    for (final app in apps) {
      final settings = AndroidSigning.pathFor(app);
      if (!File(settings).existsSync()) continue;
      try {
        final signing = AndroidSigning.load(app, hint: false);
        if (which('keytool') == null) {
          items.add(StoreItem(
              kind: 'android-keystore', path: signing.keystore, usedBy: app, note: 'install a JDK to read it'));
        } else {
          final cert = readSigningKey(signing);
          items.add(StoreItem(
              kind: 'android-keystore',
              path: signing.keystore,
              owner: cert.owner,
              sha256: cert.prettySha256,
              validUntil: cert.validUntil,
              usedBy: app));
        }
      } on FrkException catch (e) {
        items.add(StoreItem(kind: 'android-keystore', path: settings, usedBy: app, problem: e.message));
      }
    }
  }
  final teamsDir = Directory(p.join(FrkStore.root, 'teams'));
  if (teamsDir.existsSync()) {
    final files = teamsDir.listSync(recursive: true).whereType<File>().toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    for (final file in files) {
      final rel = p.split(p.relative(file.path, from: teamsDir.path));
      final team = rel.first;
      final ext = p.extension(file.path).toLowerCase();
      switch (ext) {
        case '.cer' || '.crt' || '.pem':
          final cert = readCertificateFile(file.path);
          items.add(cert == null
              ? StoreItem(
                  kind: 'certificate',
                  path: file.path,
                  usedBy: team,
                  note: which('keytool') == null ? 'install a JDK to read it' : 'not a certificate keytool can read')
              : StoreItem(
                  kind: 'certificate',
                  path: file.path,
                  owner: cert.owner,
                  sha256: cert.prettySha256,
                  validUntil: cert.validUntil,
                  usedBy: team));
        case '.mobileprovision' || '.provisionprofile':
          final profile = readProvisioningProfile(file.path);
          items.add(StoreItem(
              kind: 'provisioning-profile',
              path: file.path,
              owner: profile?.name,
              validUntil: profile?.expires,
              usedBy: team,
              note: profile == null ? (Platform.isMacOS ? 'could not be read' : 'readable on macOS only') : null));
        case '.p12':
          items.add(StoreItem(
              kind: 'p12',
              path: file.path,
              usedBy: team,
              note: 'password-protected; import its .cer too to see the expiry date'));
        case '.json':
          items.add(_serviceAccount(file.path, team));
      }
    }
  }
  return items;
}

StoreItem _serviceAccount(String path, String team) {
  try {
    final doc = jsonDecode(File(path).readAsStringSync());
    if (doc is! Map || doc['type'] != 'service_account') {
      return StoreItem(kind: 'service-account', path: path, usedBy: team, problem: 'not a Google service-account key');
    }
    final email = doc['client_email'];
    if (email is! String || email.isEmpty || doc['private_key'] is! String) {
      return StoreItem(
          kind: 'service-account',
          path: path,
          usedBy: team,
          problem: 'missing or malformed client_email or private_key');
    }
    return StoreItem(kind: 'service-account', path: path, owner: email, usedBy: team);
  } on FormatException {
    return StoreItem(kind: 'service-account', path: path, usedBy: team, problem: 'not valid JSON');
  } on FileSystemException catch (e) {
    return StoreItem(kind: 'service-account', path: path, usedBy: team, problem: 'cannot be read (${e.message})');
  }
}

/// `frk keys status`.
int keysStatus({required bool json, DateTime? now}) {
  final at = now ?? DateTime.now().toUtc();
  final items = storeItems();
  final bad = items.where((i) => {'problem', 'expired'}.contains(i.status(at))).length;
  if (json) {
    printJson({
      'schema': 1,
      'store': FrkStore.root,
      'items': [for (final i in items) i.toJson(at)],
    });
    return bad == 0 ? 0 : 1;
  }
  info('frk store: ${FrkStore.root}');
  if (items.isEmpty) {
    info('\nIt holds no keys, certificates or credentials yet.');
    return 0;
  }
  for (final i in items) {
    final until = i.validUntil == null ? '' : ', until ${i.validUntil!.toIso8601String().substring(0, 10)}';
    final status = i.status(at);
    info('\n${i.kind}: ${i.path}');
    if (i.usedBy != null) info('  for:     ${i.usedBy}');
    if (i.owner != null) info('  owner:   ${i.owner}');
    if (i.sha256 != null) info('  SHA-256: ${i.sha256}');
    info('  status:  $status$until${i.problem == null ? '' : ': ${i.problem}'}${i.note == null ? '' : ' (${i.note})'}');
  }
  return bad == 0 ? 0 : 1;
}

final _teamPattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]*$');

/// What `frk keys import` accepts for each provider.
const importExtensions = {
  'apple': {'.p12', '.cer', '.crt', '.pem', '.mobileprovision', '.provisionprofile'},
  'google': {'.json'},
};

/// `frk keys import <apple|google> --team <team> <files...>`: copies the files
/// into `teams/<team>/<provider>/`, checking each copy. Never moves or
/// deletes the originals.
int keysImport(String provider, String team, List<String> files, {required bool dryRun, required bool yes}) {
  final allowed = importExtensions[provider] ?? (throw FrkException('use: frk keys import apple|google ...'));
  if (!_teamPattern.hasMatch(team)) {
    throw FrkException("--team '$team' must be letters, digits, '.', '_' or '-' (for example your Apple team ID).");
  }
  if (files.isEmpty) throw FrkException('name the files to import.');
  final dir = provider == 'apple' ? FrkStore.teamAppleDir(team) : FrkStore.teamGoogleDir(team);
  final plan = <(String, String)>[];
  for (final f in files) {
    final source = p.normalize(p.absolute(expandHome(f)));
    final ext = p.extension(source).toLowerCase();
    if (ext == '.p8') {
      throw FrkException('$f: App Store Connect keys stay in ~/.appstoreconnect/private_keys/, where Apple\'s tools '
          'look for them. frk refers to them there.');
    }
    if (!allowed.contains(ext)) {
      throw FrkException('$f: $provider imports ${allowed.join(', ')} files.');
    }
    if (!File(source).existsSync()) throw FrkException('$f does not exist.');
    if (provider == 'google') {
      final item = _serviceAccount(source, team);
      if (item.problem != null) throw FrkException('$f is ${item.problem}.');
    }
    final dest = p.join(dir, p.basename(source));
    final clash = plan.where((e) => e.$2 == dest && _sha(e.$1) != _sha(source));
    if (clash.isNotEmpty) {
      throw FrkException('$f and ${clash.first.$1} have the same name but different contents; '
          'import them separately with different names.');
    }
    if (File(dest).existsSync() && _sha(dest) != _sha(source)) {
      throw FrkException('$dest already exists and is a different file. frk never overwrites it.');
    }
    plan.add((source, dest));
  }
  info('Copy into ${p.join(dir, '')}:');
  for (final (source, dest) in plan) {
    info('  $source${File(dest).existsSync() ? ' (already there)' : ''}');
  }
  info('The originals are not moved or deleted.');
  if (dryRun) {
    info('Dry run: nothing copied.');
    return 0;
  }
  if (!yes) {
    if (!stdin.hasTerminal) throw FrkException('run with --yes to copy without being asked.');
    final answer = prompt('Copy? [y/N]', defaultValue: 'n');
    if (!{'y', 'yes'}.contains(answer.toLowerCase())) {
      info('Nothing copied.');
      return 1;
    }
  }
  for (final (source, dest) in plan) {
    if (File(dest).existsSync()) {
      makePrivate(dest); // The same file is already there: keep it, but private.
      continue;
    }
    // Temporary file, verified, then renamed: never a partial file in the store.
    FrkStore.writePrivateBytes(dest, File(source).readAsBytesSync(), expectedSha256: _sha(source));
  }
  info('Copied. Check them with: frk keys status');
  if (plan.any((e) => e.$1.toLowerCase().endsWith('.p12'))) {
    info('Keep each .p12 password in your password manager; to keep it on this computer too: '
        'frk secrets set keychain:<name>');
  }
  return 0;
}

String _sha(String path) => sha256.convert(File(path).readAsBytesSync()).toString();
