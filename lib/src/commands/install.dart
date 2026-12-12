import 'dart:io';

import 'package:path/path.dart' as p;

import '../android_tools.dart';
import '../config.dart';
import '../devices.dart';
import '../secrets.dart';
import '../shell.dart';

/// A release artefact found in `dist/` for `frk install`.
class InstallArtifact {
  InstallArtifact(this.path, this.build);
  final String path;

  /// Build number (Android versionCode), from the file name; null if unknown.
  final int? build;

  bool get isBundle => path.toLowerCase().endsWith('.aab');
}

final _versionArg = RegExp(r'^v?(\d+\.\d+\.\d+)(?:\+(\d+))?$');

/// Finds the artefact for [what]: `vX.Y.Z`, `vX.Y.Z+N`, or a path to an
/// `.aab` or `.apk`. Prefers the `.aab` unless [preferApk].
InstallArtifact findInstallArtifact(AppConfig cfg, String what, {required bool preferApk}) {
  final lower = what.toLowerCase();
  if (lower.endsWith('.aab') || lower.endsWith('.apk')) {
    final file = File(p.isAbsolute(what) ? what : p.join(Directory.current.path, what));
    if (!file.existsSync()) throw FrkException('${file.path} does not exist.');
    final build = RegExp(r'\+(\d+)\.(aab|apk)$', caseSensitive: false).firstMatch(file.path)?[1];
    return InstallArtifact(file.path, build == null ? null : int.parse(build));
  }
  final m = _versionArg.firstMatch(what.trim());
  if (m == null) {
    throw FrkException("'$what' is not a release. Give vX.Y.Z (as in dist/vX.Y.Z/), vX.Y.Z+N, "
        'or the path to an .aab or .apk.');
  }
  final version = m[1]!;
  final wantedBuild = m[2] == null ? null : int.parse(m[2]!);
  final dist = Directory(p.join(cfg.root, 'dist', 'v$version'));
  if (!dist.existsSync()) {
    throw FrkException('dist/v$version/ does not exist. Release it first (frk release v$version android), '
        'or give the path to an .aab or .apk.');
  }
  final pattern = RegExp('^${RegExp.escape(cfg.app)}-${RegExp.escape(version)}\\+(\\d+)\\.(aab|apk)\$');
  final found = <InstallArtifact>[];
  for (final f in dist.listSync().whereType<File>()) {
    final fm = pattern.firstMatch(p.basename(f.path));
    if (fm == null) continue;
    final build = int.parse(fm[1]!);
    if (wantedBuild != null && build != wantedBuild) continue;
    found.add(InstallArtifact(f.path, build));
  }
  if (found.isEmpty) {
    throw FrkException('no ${cfg.app}-$version${wantedBuild == null ? '' : '+$wantedBuild'} .aab or .apk '
        'in dist/v$version/.');
  }
  found.sort((a, b) {
    if (a.isBundle != b.isBundle) return (a.isBundle == !preferApk) ? -1 : 1;
    return b.build!.compareTo(a.build!);
  });
  return found.first;
}

/// `bundletool` as a command: `bundletool` on PATH, or `java -jar $BUNDLETOOL_JAR`.
List<String> bundletoolCommand() {
  final jar = Platform.environment['BUNDLETOOL_JAR'];
  if (jar != null && jar.isNotEmpty) {
    if (!File(jar).existsSync()) throw FrkException('BUNDLETOOL_JAR points to $jar, which does not exist.');
    return ['java', '-jar', jar];
  }
  final onPath = which('bundletool');
  if (onPath != null) return [onPath];
  throw FrkException(
      'bundletool is needed to install an .aab. Install it (macOS: `brew install bundletool`), '
      'or download bundletool-all.jar from https://github.com/google/bundletool/releases and set '
      'BUNDLETOOL_JAR to its path.',
      exitCode: exitToolMissing);
}

/// The versionCode of [applicationId] installed on [deviceId], or null.
int? installedVersionCode(String adb, String deviceId, String applicationId) {
  final r = capture(adb, ['-s', deviceId, 'shell', 'dumpsys', 'package', applicationId]);
  if (r.exitCode != 0) return null;
  final m = RegExp(r'versionCode=(\d+)').firstMatch('${r.stdout}');
  return m == null ? null : int.parse(m[1]!);
}

const _incompatibleHint = 'If the output above says INSTALL_FAILED_UPDATE_INCOMPATIBLE, the installed app is signed '
    'with a different key: a debug build, or a copy from Google Play (Play re-signs with its app signing key). '
    'Uninstall it first; that deletes its data.';

/// `frk install`: installs a released `.aab` (re-signed for the device with the
/// app's upload key, like the store does) or `.apk` on an Android device.
Future<void> install(
  AppConfig cfg, {
  required String what,
  required String deviceQuery,
  required bool force,
  required bool launch,
  required bool preferApk,
}) async {
  final android = cfg.android ?? (throw FrkException('android is not a target in release.yaml.'));
  final artifact = findInstallArtifact(cfg, what, preferApk: preferApk);
  info('Artefact: ${p.relative(artifact.path, from: cfg.root)}');
  // Check the tools before touching any device.
  final bundletool = artifact.isBundle ? bundletoolCommand() : null;
  final adb = findAdb() ?? (throw FrkException('adb not found; install Android SDK platform-tools.'));

  final device = await resolveDevice(deviceQuery);
  if (device.platform != Target.android) {
    throw FrkException('${device.name} is not an Android device; frk install only installs Android release builds.');
  }

  final installed = installedVersionCode(adb, device.id, android.applicationId);
  if (installed != null && artifact.build != null) {
    if (installed > artifact.build!) {
      if (!force) {
        throw FrkException('${device.name} has build $installed of ${android.applicationId}; this is build '
            '${artifact.build}. Installing it is a downgrade, which Android only allows for debuggable apps and '
            'may break the app\'s data. Add --force to try anyway.');
      }
      warn('downgrading from build $installed to ${artifact.build} (--force).');
    } else if (installed == artifact.build) {
      info('Build ${artifact.build} is already installed; reinstalling it.');
    } else {
      info('Updating build $installed to ${artifact.build}.');
    }
  }

  try {
    // Ctrl-C or SIGTERM stops the running tool and still runs the cleanup
    // below (the private password files), then exits with code 130.
    await guardInterrupts(() async {
      if (bundletool != null) {
        await _installBundle(cfg, bundletool, adb, device, artifact, force: force);
      } else {
        step('Installing on ${device.name}');
        await exec(adb, ['-s', device.id, 'install', '-r', if (force) '-d', artifact.path]);
      }
    });
  } on FrkException catch (e) {
    if (e.exitCode == exitToolMissing || e.exitCode == exitInterrupted) rethrow;
    throw FrkException('${e.message}\n$_incompatibleHint');
  }

  if (launch) {
    step('Launching ${android.applicationId}');
    captureOrThrow(
        adb,
        [
          '-s',
          device.id,
          'shell',
          'monkey',
          '-p',
          android.applicationId,
          '-c',
          'android.intent.category.LAUNCHER',
          '1'
        ],
        what: 'could not launch ${android.applicationId}');
  }
  info('\nInstalled ${p.basename(artifact.path)} on ${device.name}.');
}

Future<void> _installBundle(
  AppConfig cfg,
  List<String> bundletool,
  String adb,
  Device device,
  InstallArtifact artifact, {
  required bool force,
}) async {
  final signing = AndroidSigning.load(cfg.android!.secrets, repoRoot: cfg.root);
  // The passwords go to bundletool in private files, never on its command line.
  final temp = Directory.systemTemp.createTempSync('frk-install-');
  try {
    makePrivate(temp.path);
    String secretFile(String name, String value) {
      final file = File(p.join(temp.path, name))..createSync();
      makePrivate(file.path);
      file.writeAsStringSync(value);
      return file.path;
    }

    final storePass = secretFile('store.pass', signing.storePassword);
    final keyPass = secretFile('key.pass', signing.keyPassword);
    final apks = p.join(temp.path, 'app.apks');
    step('Building device APKs from the bundle (signed with the upload key)');
    await exec(bundletool.first, [
      ...bundletool.skip(1),
      'build-apks',
      '--bundle=${artifact.path}',
      '--output=$apks',
      '--connected-device',
      '--device-id=${device.id}',
      '--adb=$adb',
      '--ks=${signing.keystore}',
      '--ks-key-alias=${signing.keyAlias}',
      '--ks-pass=file:$storePass',
      '--key-pass=file:$keyPass',
    ]);
    throwIfInterrupted();
    step('Installing on ${device.name}');
    await exec(bundletool.first, [
      ...bundletool.skip(1),
      'install-apks',
      '--apks=$apks',
      '--device-id=${device.id}',
      '--adb=$adb',
      if (force) '--allow-downgrade',
    ]);
  } finally {
    temp.deleteSync(recursive: true);
  }
}
