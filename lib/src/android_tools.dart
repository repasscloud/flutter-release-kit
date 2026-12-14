import 'dart:io';

import 'package:path/path.dart' as p;

import 'config.dart';
import 'secrets.dart';
import 'shell.dart';
import 'zip.dart';

class Certificate {
  Certificate(this.owner, this.sha256, {this.validUntil});

  /// Distinguished name, e.g. `CN=Example Pty Ltd, O=Example, C=AU`.
  final String owner;

  /// Upper-case hex without colons.
  final String sha256;

  /// End of the certificate's validity (to the day; the time zone is ignored),
  /// or null when it couldn't be read.
  final DateTime? validUntil;

  bool get isDebug => owner.contains('CN=Android Debug');

  String get prettySha256 => [for (var i = 0; i < sha256.length; i += 2) sha256.substring(i, i + 2)].join(':');
}

/// keytool's output follows the JVM locale; these options make it English so
/// it can be parsed.
const _keytoolLocale = ['-J-Duser.language=en', '-J-Duser.country=US'];

Certificate? parseKeytool(String output) {
  final owner = RegExp(r'^Owner: (.+)$', multiLine: true).firstMatch(output)?[1]?.trim();
  final sha = RegExp(r'^\s*SHA256: ([0-9A-Fa-f:]+)', multiLine: true).firstMatch(output)?[1];
  if (owner == null || sha == null) return null;
  return Certificate(owner, normaliseFingerprint(sha), validUntil: parseKeytoolUntil(output));
}

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// The first `until:` date in keytool output (`... until: Wed Mar 12 10:00:00 AEDT 2053`).
DateTime? parseKeytoolUntil(String output) {
  final m = RegExp(r'until: \w{3} (\w{3}) (\d{1,2}) (\d{2}):(\d{2}):(\d{2}) \S+ (\d{4})').firstMatch(output);
  if (m == null) return null;
  final month = _months.indexOf(m[1]!) + 1;
  if (month == 0) return null;
  return DateTime.utc(int.parse(m[6]!), month, int.parse(m[2]!), int.parse(m[3]!), int.parse(m[4]!), int.parse(m[5]!));
}

/// Opens the key in the keystore with the stored password. Fails fast on a
/// wrong password or alias, before any slow build.
Certificate readSigningKey(AndroidSigning signing) {
  final out = captureOrThrow(
    'keytool',
    [
      ..._keytoolLocale,
      '-list',
      '-v',
      '-keystore',
      signing.keystore,
      '-alias',
      signing.keyAlias,
      '-storepass:env',
      'FRK_KEYTOOL_PASS'
    ],
    what: "keytool could not open alias '${signing.keyAlias}' in ${signing.keystore} "
        '(wrong password or alias?)',
    environment: childEnvironment(extra: {'FRK_KEYTOOL_PASS': signing.storePassword}),
  );
  return parseKeytool(out) ?? (throw FrkException('could not read the certificate from keytool output'));
}

/// Signer of an .aab (jar signature).
Certificate bundleSigner(String aab) {
  final out = captureOrThrow('keytool', [..._keytoolLocale, '-printcert', '-jarfile', aab],
      what: 'keytool could not read the signature of $aab');
  return parseKeytool(out) ?? (throw FrkException('$aab does not look signed'));
}

String? androidSdk() {
  for (final candidate in [
    Platform.environment['ANDROID_HOME'],
    Platform.environment['ANDROID_SDK_ROOT'],
    p.join(homeDir(), 'Library', 'Android', 'sdk'),
    p.join(homeDir(), 'Android', 'Sdk'),
    if (Platform.environment['LOCALAPPDATA'] != null) p.join(Platform.environment['LOCALAPPDATA']!, 'Android', 'Sdk'),
  ]) {
    if (candidate != null && candidate.isNotEmpty && Directory(p.join(candidate, 'build-tools')).existsSync()) {
      return candidate;
    }
  }
  return null;
}

/// Whether the Android SDK licence that builds need has been accepted in [sdk].
/// Optional licences (previews, other architectures) are not checked.
bool androidSdkLicenceAccepted(String sdk) => File(p.join(sdk, 'licenses', 'android-sdk-license')).existsSync();

/// Newest build-tools `apksigner`, or null.
String? findApksigner() {
  final onPath = which('apksigner');
  if (onPath != null) return onPath;
  final sdk = androidSdk();
  if (sdk == null) return null;
  final dirs = Directory(p.join(sdk, 'build-tools')).listSync().whereType<Directory>().toList()
    ..sort((a, b) => _compareDotted(p.basename(b.path), p.basename(a.path)));
  for (final dir in dirs) {
    for (final name in ['apksigner', 'apksigner.bat']) {
      final file = p.join(dir.path, name);
      if (File(file).existsSync()) return file;
    }
  }
  return null;
}

String? findAdb() {
  final onPath = which('adb');
  if (onPath != null) return onPath;
  final sdk = androidSdk();
  if (sdk == null) return null;
  final file = p.join(sdk, 'platform-tools', Platform.isWindows ? 'adb.exe' : 'adb');
  return File(file).existsSync() ? file : null;
}

int _compareDotted(String a, String b) {
  final pa = a.split(RegExp(r'[.-]')).map((s) => int.tryParse(s) ?? 0).toList();
  final pb = b.split(RegExp(r'[.-]')).map((s) => int.tryParse(s) ?? 0).toList();
  for (var i = 0; i < pa.length || i < pb.length; i++) {
    final x = i < pa.length ? pa[i] : 0, y = i < pb.length ? pb[i] : 0;
    if (x != y) return x.compareTo(y);
  }
  return 0;
}

/// Signer of an .apk via apksigner (handles v2/v3 signatures).
Certificate apkSigner(String apk) {
  final apksigner = findApksigner() ?? (throw FrkException('apksigner not found; install Android SDK build-tools'));
  final out = captureOrThrow(apksigner, ['verify', '--print-certs', apk], what: 'apksigner verify failed for $apk');
  // Formats vary by build-tools version: "Signer #1 certificate DN: ...",
  // "V2 Signer: certificate DN: ..." – take the first of any form.
  final owner = RegExp(r'^.*[Ss]igner.*certificate DN: (.+)$', multiLine: true).firstMatch(out)?[1]?.trim();
  final sha = RegExp(r'^.*[Ss]igner.*certificate SHA-256 digest: ([0-9a-fA-F]+)', multiLine: true).firstMatch(out)?[1];
  if (owner == null || sha == null) throw FrkException('could not read the signer of $apk');
  return Certificate(owner, normaliseFingerprint(sha));
}

/// Checks that the bundle's manifest declares `package="<applicationId>"`.
///
/// An .aab stores AndroidManifest.xml as an aapt2 protobuf. The root element's
/// `package` attribute is encoded as: name (field 2) "package", then value
/// (field 3) the application ID. We look for exactly that byte sequence, which
/// cannot match a longer ID such as `<id>.devicetest`.
bool bundleDeclaresApplicationId(String aab, String applicationId) {
  final bytes = readZipEntry(aab, 'base/manifest/AndroidManifest.xml') ??
      (throw FrkException('$aab has no base/manifest/AndroidManifest.xml'));
  final id = applicationId.codeUnits;
  if (id.length > 127) throw FrkException('application ID too long to check');
  final needle = [0x12, 7, ...'package'.codeUnits, 0x1a, id.length, ...id];
  outer:
  for (var i = 0; i + needle.length <= bytes.length; i++) {
    for (var j = 0; j < needle.length; j++) {
      if (bytes[i + j] != needle[j]) continue outer;
    }
    return true;
  }
  return false;
}

/// Application ID of an .apk via apkanalyzer or aapt2, or null when neither exists.
String? apkApplicationId(String apk) {
  final sdk = androidSdk();
  final analyzer = which('apkanalyzer') ??
      (sdk == null
          ? null
          : _firstExisting([
              p.join(sdk, 'cmdline-tools', 'latest', 'bin', 'apkanalyzer'),
              p.join(sdk, 'cmdline-tools', 'latest', 'bin', 'apkanalyzer.bat'),
            ]));
  if (analyzer != null) {
    final r = capture(analyzer, ['manifest', 'application-id', apk]);
    if (r.exitCode == 0) return '${r.stdout}'.trim();
  }
  if (sdk != null) {
    final dirs = Directory(p.join(sdk, 'build-tools')).listSync().whereType<Directory>().toList()
      ..sort((a, b) => _compareDotted(p.basename(b.path), p.basename(a.path)));
    for (final d in dirs) {
      final aapt2 = _firstExisting([p.join(d.path, 'aapt2'), p.join(d.path, 'aapt2.exe')]);
      if (aapt2 == null) continue;
      final r = capture(aapt2, ['dump', 'packagename', apk]);
      if (r.exitCode == 0) return '${r.stdout}'.trim();
    }
  }
  return null;
}

String? _firstExisting(List<String> files) {
  for (final f in files) {
    if (File(f).existsSync()) return f;
  }
  return null;
}
