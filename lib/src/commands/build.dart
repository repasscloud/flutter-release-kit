import 'dart:io';

import '../config.dart';
import '../devices.dart';
import '../host.dart';
import '../shell.dart';
import '../targets.dart';
import '../version.dart';

/// Raises the build number in pubspec.yaml (not committed). Returns the new value.
PubspecVersion bumpBuildNumber(AppConfig cfg) {
  final file = File(cfg.pubspecPath);
  final text = file.readAsStringSync();
  final current = readPubspecVersion(text);
  final next = PubspecVersion(current.name, current.build + 1);
  file.writeAsStringSync(writePubspecVersion(text, next.name, next.build));
  info('Build number: $current -> $next (pubspec.yaml, not committed)');
  return next;
}

Future<void> build(
  AppConfig cfg, {
  required List<String> targetNames,
  required bool debug,
  required bool prod,
  required String? deploy,
  required bool bump,
  List<String> extraArgs = const [],
}) async {
  final mode = debug ? 'debug' : 'release';

  if (deploy != null) {
    if (targetNames.isNotEmpty) {
      throw FrkException('with --deploy the target comes from the device; drop "${targetNames.join(' ')}".');
    }
    if (extraArgs.isNotEmpty) {
      throw FrkException('--deploy runs `flutter run`, which does not accept ${extraArgs.join(' ')}. '
          'Build without --deploy, or set it in release.yaml for builds only.');
    }
    final device = await resolveDevice(deploy);
    if (bump) bumpBuildNumber(cfg);
    step('Building and installing on ${device.name} (${device.platform?.name})');
    await runOnDevice(cfg, device, mode: mode, prod: prod, resident: false);
    return;
  }

  final all = targetNames.contains('all');
  final targets = all
      ? cfg.targets.where((t) => hostProblem(t) == null).toList()
      : targetNames.expand((n) => n.split(',')).where((n) => n.isNotEmpty).map(parseTarget).toList();
  if (targets.isEmpty) {
    throw FrkException('say what to build, e.g. `frk build android`, `frk build all`, '
        'or `frk build --deploy <device>`.');
  }
  for (final t in targets) {
    if (!cfg.targets.contains(t)) throw FrkException('${t.name} is not in release.yaml targets.');
    final why = hostProblem(t);
    if (why != null) throw FrkException(why);
  }
  if (bump) bumpBuildNumber(cfg);
  for (final t in targets) {
    step('Quick ${t.name} build ($mode, debug signing)');
    await quickBuild(cfg, t, mode: mode, prod: prod, extraArgs: extraArgs);
  }
  info('\nDone. Quick builds are for testing only; use `frk release vX.Y.Z ...` for store builds.');
}
