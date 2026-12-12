import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'android_tools.dart';
import 'config.dart';
import 'devices.dart';
import 'flutter_sdk.dart';
import 'secrets.dart';
import 'shell.dart';

/// `flutter build <subcommand>` for each target's quick build.
const _buildSubcommand = {
  Target.android: 'apk',
  Target.ios: 'ios',
  Target.macos: 'macos',
  Target.windows: 'windows',
  Target.linux: 'linux',
  Target.web: 'web',
};

Future<void> runPre(AppConfig cfg, Target t) async {
  final command = cfg.pre[t];
  if (command == null) return;
  await exec(command.first, command.sublist(1), workingDirectory: cfg.root);
}

/// [base] followed by each of [extra] that [base] doesn't already contain, so
/// a flag given both in release.yaml and on the command line is passed once.
List<String> withExtraArgs(List<String> base, List<String> extra) => [
      ...base,
      for (final a in extra)
        if (!base.contains(a)) a,
    ];

/// Quick build: debug key, no checks. [mode] is `release` or `debug`.
Future<void> quickBuild(
  AppConfig cfg,
  Target t, {
  required String mode,
  required bool prod,
  List<String> extraArgs = const [],
}) async {
  await runPre(cfg, t);
  final options = prod ? cfg.releaseOptions(t) : cfg.devOptions(t);
  final args = ['build', _buildSubcommand[t]!, '--$mode', ...withExtraArgs(options.flutterArgs, extraArgs)];
  if (t == Target.ios) args.add('--no-codesign'); // signing happens on deploy (Xcode team)
  // Never pick up release signing for a quick build, even if exported in the shell.
  await exec(flutterExecutable(cfg.root), args,
      workingDirectory: cfg.root, environment: childEnvironment(strip: ['FRK_']));
}

/// Builds, installs and starts the app on [device]. With [resident] it stays
/// attached for hot reload (`frk run`); otherwise it exits after launching.
Future<void> runOnDevice(
  AppConfig cfg,
  Device device, {
  required String mode,
  required bool prod,
  required bool resident,
  List<String> extra = const [],
}) async {
  final platform = device.platform;
  if (platform == null) throw FrkException('frk does not know which platform ${device.name} is.');
  if (!cfg.targets.contains(platform)) {
    throw FrkException('${device.name} is a ${platform.name} device, but release.yaml targets are '
        '${cfg.targets.map((t) => t.name).join(', ')}.');
  }
  var runMode = mode;
  if (platform == Target.ios && device.emulator && mode != 'debug') {
    info('Note: iOS simulators only run debug builds; using --debug.');
    runMode = 'debug';
  }
  await runPre(cfg, platform);
  final options = prod ? cfg.releaseOptions(platform) : cfg.devOptions(platform);
  if (platform == Target.android) _checkAndroidGuard(cfg, device, options, prod: prod);
  await exec(
    flutterExecutable(cfg.root),
    ['run', '-d', device.id, '--$runMode', ...options.flutterArgs, if (!resident) '--no-resident', ...extra],
    workingDirectory: cfg.root,
    environment: childEnvironment(strip: ['FRK_']),
  );
}

/// Refuses to replace an installed app unless it has the dev-only component
/// (protects real data in a production install that shares the package ID).
void _checkAndroidGuard(AppConfig cfg, Device device, BuildOptions options, {required bool prod}) {
  if (prod || options is! DevOptions || options.guardComponent == null) return;
  final adb = findAdb() ?? (throw FrkException('adb not found; install Android SDK platform-tools'));
  final pkg = cfg.android!.applicationId;
  final installed = capture(adb, ['-s', device.id, 'shell', 'pm', 'path', pkg]);
  if (installed.exitCode != 0 || '${installed.stdout}'.trim().isEmpty) return; // not installed
  final component = '$pkg/${options.guardComponent}';
  final r = capture(adb, ['-s', device.id, 'shell', 'cmd', 'package', 'resolve-activity', '--brief', '-n', component]);
  final found = '${r.stdout}'.split('\n').map((l) => l.trim()).contains(component);
  if (!found) {
    throw FrkException('refusing to replace $pkg on ${device.name}: the installed app is not a dev build '
        '(no ${options.guardComponent}). It may hold real data. Uninstall it deliberately, or use another device.');
  }
}

/// A file written to `dist/vX.Y.Z/`.
class Artifact {
  Artifact(this.path, {required this.target, this.signer, this.applicationId});
  final String path;
  final Target target;

  /// The verified signer (Android only).
  final Certificate? signer;

  /// The verified application ID (Android only; null when it couldn't be checked).
  final String? applicationId;

  String get name => p.basename(path);
  late final String sha256 = sha256Of(path);
  int get size => File(path).lengthSync();
}

String sha256Of(String path) => sha256.convert(File(path).readAsBytesSync()).toString();

/// Release build for one target into [dist]. Returns the artifacts written.
Future<List<Artifact>> releaseBuild(
  AppConfig cfg,
  Target t, {
  required String baseName,
  required String dist,
  AndroidSigning? signing,
  Certificate? signingCert,
  List<String> extraArgs = const [],
}) async {
  await runPre(cfg, t);
  final flutter = flutterExecutable(cfg.root);
  final args = withExtraArgs(cfg.releaseOptions(t).flutterArgs, extraArgs);
  switch (t) {
    case Target.android:
      return _releaseAndroid(cfg, baseName, dist, signing!, signingCert!, args);
    case Target.web:
      await exec(flutter, ['build', 'web', '--release', ...args],
          workingDirectory: cfg.root, environment: childEnvironment(strip: ['FRK_']));
      final zip = p.join(dist, '$baseName-web.zip');
      await _zipFolder(p.join(cfg.root, 'build', 'web'), zip);
      return [Artifact(zip, target: t)];
    case Target.linux:
      await exec(flutter, ['build', 'linux', '--release', ...args],
          workingDirectory: cfg.root, environment: childEnvironment(strip: ['FRK_']));
      final archDirs = Directory(p.join(cfg.root, 'build', 'linux')).listSync().whereType<Directory>();
      final out = <Artifact>[];
      for (final arch in archDirs) {
        final bundle = p.join(arch.path, 'release', 'bundle');
        if (!Directory(bundle).existsSync()) continue;
        final tarball = p.join(dist, '$baseName-linux-${p.basename(arch.path)}.tar.gz');
        await exec('tar', ['-czf', tarball, '-C', p.dirname(bundle), 'bundle']);
        out.add(Artifact(tarball, target: t));
      }
      if (out.isEmpty) throw FrkException('flutter build linux finished but no bundle was found');
      return out;
    case Target.ios:
    case Target.macos:
    case Target.windows:
      throw FrkException('release builds for ${t.name} are not set up yet');
  }
}

Future<List<Artifact>> _releaseAndroid(
    AppConfig cfg, String baseName, String dist, AndroidSigning signing, Certificate key, List<String> args) async {
  final android = cfg.android!;
  final options = android.release;
  final flutter = flutterExecutable(cfg.root);
  // Keep stray Gradle switches (e.g. device-test packages) out of release builds.
  final env = childEnvironment(strip: ['ORG_GRADLE_PROJECT_', 'FRK_'], extra: signing.gradleEnvironment);
  final flavor = options.flavor;
  final out = <Artifact>[];

  void checkSigner(Certificate signer, String what) {
    info('Signer: ${signer.owner}');
    if (signer.isDebug) throw FrkException('$what is signed with the DEBUG key; do not upload it.');
    if (signer.sha256 != key.sha256) {
      throw FrkException('$what signer (${signer.prettySha256}) does not match the key in '
          '${signing.keystore} (${key.prettySha256}). Is the frk Gradle snippet installed?');
    }
    info('Signer SHA-256 matches the signing key: ${signer.prettySha256}');
  }

  if (android.releaseArtifacts.contains('aab')) {
    step('Building signed app bundle (.aab) for Google Play');
    await exec(flutter, ['build', 'appbundle', '--release', ...args], workingDirectory: cfg.root, environment: env);
    final built = flavor == null
        ? p.join(cfg.root, 'build/app/outputs/bundle/release/app-release.aab')
        : p.join(cfg.root, 'build/app/outputs/bundle/${flavor}Release/app-$flavor-release.aab');
    if (!File(built).existsSync()) throw FrkException('build finished but $built is missing');
    step('Verifying the app bundle');
    final signer = bundleSigner(built);
    checkSigner(signer, 'the bundle');
    if (!bundleDeclaresApplicationId(built, android.applicationId)) {
      throw FrkException('the bundle is not for ${android.applicationId} (check application_id and flavor).');
    }
    info('Application ID: ${android.applicationId}');
    final target = p.join(dist, '$baseName.aab');
    File(built).copySync(target);
    out.add(Artifact(target, target: Target.android, signer: signer, applicationId: android.applicationId));
  }

  if (android.releaseArtifacts.contains('apk')) {
    step('Building signed APK (for sideloading)');
    throwIfInterrupted();
    await exec(flutter, ['build', 'apk', '--release', ...args], workingDirectory: cfg.root, environment: env);
    final built = flavor == null
        ? p.join(cfg.root, 'build/app/outputs/flutter-apk/app-release.apk')
        : p.join(cfg.root, 'build/app/outputs/flutter-apk/app-$flavor-release.apk');
    if (!File(built).existsSync()) throw FrkException('build finished but $built is missing');
    step('Verifying the APK');
    final signer = apkSigner(built);
    checkSigner(signer, 'the APK');
    final id = apkApplicationId(built);
    if (id == null) {
      warn('could not check the APK application ID (no apkanalyzer or aapt2 found).');
    } else if (id != android.applicationId) {
      throw FrkException('the APK is for $id, expected ${android.applicationId}.');
    } else {
      info('Application ID: $id');
    }
    final target = p.join(dist, '$baseName.apk');
    File(built).copySync(target);
    out.add(Artifact(target, target: Target.android, signer: signer, applicationId: id));
  }
  return out;
}

Future<void> _zipFolder(String folder, String zip) async {
  if (!Directory(folder).existsSync()) throw FrkException('$folder is missing');
  if (which('zip') != null) {
    await exec('zip', ['-qr', zip, '.'], workingDirectory: folder);
  } else {
    await exec('tar', ['-a', '-cf', zip, '-C', folder, '.']); // bsdtar (macOS, Windows 10+)
  }
}
