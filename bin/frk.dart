import 'dart:io';

import 'package:args/args.dart';
import 'package:flutter_release_kit/src/commands/build.dart';
import 'package:flutter_release_kit/src/commands/doctor.dart';
import 'package:flutter_release_kit/src/commands/init.dart';
import 'package:flutter_release_kit/src/commands/keys.dart';
import 'package:flutter_release_kit/src/commands/release.dart';
import 'package:flutter_release_kit/src/config.dart';
import 'package:flutter_release_kit/src/devices.dart';
import 'package:flutter_release_kit/src/git.dart';
import 'package:flutter_release_kit/src/links.dart';
import 'package:flutter_release_kit/src/shell.dart';
import 'package:flutter_release_kit/src/targets.dart';
import 'package:flutter_release_kit/src/version.dart';

const usage = '''
frk – build, deploy and release Flutter apps, the same way in every app.

Run it anywhere inside an app repository that has a release.yaml.

  frk init [--gradle]                    create release.yaml for this app (--gradle: print the signing snippet)
  frk doctor [--fix]                     check tools, config, keys and file permissions
  frk version                            show the current version, last release and next build
  frk keys init android [--dname "..."]  create a new upload key for this app (new apps only)

  frk devices                            list phones, emulators and simulators you can run on
  frk run [device] [-- flutter args]     run with hot reload (no device: list devices)
  frk build <targets|all> [--debug] [--prod]
                                         quick build; raises the build number (not committed)
  frk build --deploy <device> [--debug] [--prod]
                                         quick build, install and launch on a device/emulator/simulator

  frk release vX.Y.Z <targets|--all> [--dry-run] [--skip-checks] [--skip-unavailable] [--offline]
                                         signed release: checks, commit, build, verify, tag (never pushes)

Targets: android ios macos windows linux web  (several: `android web` or `android,web`)
Full guide: $guideUrl''';

Future<void> main(List<String> argv) async {
  try {
    exitCode = await _main(argv);
  } on FrkException catch (e) {
    stderr.writeln('\nerror: ${e.message}');
    exitCode = e.exitCode;
  } on UsageException catch (e) {
    stderr.writeln('error: ${e.message}\n\n$usage');
    exitCode = 2;
  } on FormatException catch (e) {
    stderr.writeln('error: ${e.message}\n\n$usage');
    exitCode = 2;
  }
}

class UsageException implements Exception {
  UsageException(this.message);
  final String message;
}

Future<int> _main(List<String> argv) async {
  if (argv.isEmpty || argv.first == '-h' || argv.first == '--help' || argv.first == 'help') {
    info(usage);
    return 0;
  }
  if (argv.first == '--version') {
    info('frk $packageVersion');
    return 0;
  }
  final command = argv.first;
  // Everything after `--` goes to flutter unchanged (frk run only).
  final dashDash = argv.indexOf('--');
  final rest = argv.sublist(1, dashDash < 0 ? argv.length : dashDash);
  final passthrough = dashDash < 0 ? <String>[] : argv.sublist(dashDash + 1);

  switch (command) {
    case 'init':
      final a = (ArgParser()..addFlag('gradle', negatable: false)).parse(rest);
      _noPositional(a);
      init(gradleOnly: a.flag('gradle'));
      return 0;

    case 'doctor':
      final a = (ArgParser()..addFlag('fix', negatable: false)).parse(rest);
      _noPositional(a);
      return doctor(fix: a.flag('fix'));

    case 'version':
      final cfg = loadConfig();
      final v = readPubspecVersion(File(cfg.pubspecPath).readAsStringSync());
      final last = highestReleaseTag(Git(cfg.root).tags());
      info('pubspec.yaml:  $v');
      info('last release:  ${last == null ? '(none yet)' : 'v$last'}  (local tags; `frk release` fetches first)');
      info('next build:    +${v.build + 1}');
      return 0;

    case 'keys':
      final a = (ArgParser()..addOption('dname')).parse(rest);
      if (a.rest.length != 2 || a.rest[0] != 'init' || a.rest[1] != 'android') {
        throw UsageException('use: frk keys init android');
      }
      await keysInitAndroid(loadConfig(), dname: a.option('dname'));
      return 0;

    case 'devices':
      _noPositional(ArgParser().parse(rest));
      printTargets();
      return 0;

    case 'run':
      final a = (ArgParser()
            ..addFlag('release', negatable: false)
            ..addFlag('profile', negatable: false)
            ..addFlag('prod', negatable: false))
          .parse(rest);
      final cfg = loadConfig();
      if (a.rest.isEmpty) {
        printTargets();
        return 0;
      }
      if (a.rest.length > 1) throw UsageException('quote device names with spaces: frk run "iPhone 17"');
      final device = await resolveDevice(a.rest.single);
      final mode = a.flag('release')
          ? 'release'
          : a.flag('profile')
              ? 'profile'
              : 'debug';
      info('Running on ${device.name} (${device.platform?.name}, $mode)');
      await runOnDevice(cfg, device, mode: mode, prod: a.flag('prod'), resident: true, extra: passthrough);
      return 0;

    case 'build':
      final a = (ArgParser()
            ..addFlag('debug', negatable: false)
            ..addFlag('prod', negatable: false)
            ..addFlag('bump', defaultsTo: true)
            ..addOption('deploy'))
          .parse(rest);
      await build(loadConfig(),
          targetNames: a.rest,
          debug: a.flag('debug'),
          prod: a.flag('prod'),
          deploy: a.option('deploy'),
          bump: a.flag('bump'));
      return 0;

    case 'release':
      final a = (ArgParser()
            ..addFlag('all', negatable: false)
            ..addFlag('dry-run', negatable: false)
            ..addFlag('skip-checks', negatable: false)
            ..addFlag('skip-unavailable', negatable: false)
            ..addFlag('offline', negatable: false))
          .parse(rest);
      if (a.rest.isEmpty) throw UsageException('give the version first: frk release v1.2.0 android');
      await release(loadConfig(),
          versionArg: a.rest.first,
          targetNames: a.rest.sublist(1),
          all: a.flag('all'),
          dryRun: a.flag('dry-run'),
          skipChecks: a.flag('skip-checks'),
          skipUnavailable: a.flag('skip-unavailable'),
          offline: a.flag('offline'));
      return 0;

    default:
      throw UsageException("unknown command '$command'");
  }
}

void _noPositional(ArgResults a) {
  if (a.rest.isNotEmpty) throw UsageException('unexpected: ${a.rest.join(' ')}');
}
