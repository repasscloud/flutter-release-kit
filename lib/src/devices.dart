import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'config.dart';
import 'flutter_sdk.dart';
import 'shell.dart';

class Device {
  Device(this.id, this.name, this.platform, {this.emulator = false});
  final String id;
  final String name;
  final Target? platform;
  final bool emulator;
}

Target? _platformOf(String targetPlatform) {
  if (targetPlatform.startsWith('android')) return Target.android;
  if (targetPlatform == 'ios') return Target.ios;
  if (targetPlatform.startsWith('darwin')) return Target.macos;
  if (targetPlatform.startsWith('linux')) return Target.linux;
  if (targetPlatform.startsWith('windows')) return Target.windows;
  if (targetPlatform.startsWith('web')) return Target.web;
  return null;
}

/// Devices Flutter can run on right now (phones, booted simulators, desktop, browsers).
List<Device> runningDevices() {
  final r = capture(flutterExecutable(), ['devices', '--machine']);
  if (r.exitCode != 0) throw FrkException('`flutter devices` failed:\n${r.stderr}');
  final out = '${r.stdout}';
  final start = out.indexOf('[');
  if (start < 0) return [];
  final list = jsonDecode(out.substring(start)) as List;
  return [
    for (final d in list.cast<Map<String, dynamic>>())
      if (d['isSupported'] != false)
        Device('${d['id']}', '${d['name']}', _platformOf('${d['targetPlatform']}'), emulator: d['emulator'] == true),
  ];
}

class Emulator {
  Emulator(this.id, this.name, this.platform);
  final String id;
  final String name;
  final String platform;
}

/// Emulators `flutter emulators --launch` can start (Android AVDs, iOS generic).
List<Emulator> launchableEmulators() {
  final r = capture(flutterExecutable(), ['emulators']);
  if (r.exitCode != 0) return [];
  final result = <Emulator>[];
  for (final line in '${r.stdout}'.split('\n')) {
    final parts = line.split('•').map((s) => s.trim()).toList();
    if (parts.length == 4 && parts[0].isNotEmpty && parts[0] != 'Id') {
      result.add(Emulator(parts[0], parts[1], parts[3]));
    }
  }
  return result;
}

class Simulator {
  Simulator(this.udid, this.name, this.runtime);
  final String udid;
  final String name;
  final String runtime;
}

/// Shut-down iOS simulators, newest runtime first (macOS only).
List<Simulator> shutDownSimulators() {
  if (!Platform.isMacOS) return [];
  final r = capture('xcrun', ['simctl', 'list', 'devices', 'available', '-j']);
  if (r.exitCode != 0) return [];
  final runtimes = (jsonDecode('${r.stdout}') as Map<String, dynamic>)['devices'] as Map<String, dynamic>;
  final keys = runtimes.keys.where((k) => k.contains('.iOS-')).toList()
    ..sort((a, b) => _runtimeVersion(b).compareTo(_runtimeVersion(a)));
  return [
    for (final k in keys)
      for (final d in (runtimes[k] as List).cast<Map<String, dynamic>>())
        if (d['state'] == 'Shutdown')
          Simulator(
              '${d['udid']}', '${d['name']}', k.split('.').last.replaceFirst('iOS-', 'iOS ').replaceAll('-', '.')),
  ];
}

int _runtimeVersion(String key) {
  final m = RegExp(r'iOS-(\d+)-(\d+)').firstMatch(key);
  return m == null ? 0 : int.parse(m[1]!) * 100 + int.parse(m[2]!);
}

/// Everything [printTargets] shows, as JSON.
Map<String, Object?> targetsJson() => {
      'schemaVersion': 1,
      'devices': [
        for (final d in runningDevices())
          {'id': d.id, 'name': d.name, 'platform': d.platform?.name, 'emulator': d.emulator},
      ],
      'emulators': [
        for (final e in launchableEmulators()) {'id': e.id, 'name': e.name, 'platform': e.platform},
      ],
      'simulators': [
        for (final s in shutDownSimulators()) {'id': s.udid, 'name': s.name, 'runtime': s.runtime},
      ],
    };

void printTargets() {
  final devices = runningDevices();
  info('== Running / connected devices ==');
  if (devices.isEmpty) info('  (none)');
  for (final d in devices) {
    info('  ${d.name.padRight(32)} ${(d.platform?.name ?? '?').padRight(8)} id: ${d.id}');
  }
  info('\n== Emulators (started for you) ==');
  final emus = launchableEmulators();
  if (emus.isEmpty) info('  (none)');
  for (final e in emus) {
    info('  ${e.id.padRight(32)} ${e.platform}');
  }
  if (Platform.isMacOS) {
    info('\n== iOS simulators, shut down (booted for you) ==');
    final sims = shutDownSimulators();
    if (sims.isEmpty) info('  (none)');
    for (final s in sims) {
      info('  ${s.name.padRight(32)} ${s.runtime.padRight(8)} id: ${s.udid}');
    }
  }
  final example = devices.isNotEmpty ? devices.first.name : 'iPhone 17';
  info('\nUse a name or id:');
  info('  frk run "$example"                hot reload');
  info('  frk build --deploy "$example"     quick build, install and launch');
}

/// Finds [query] among running devices, shut-down simulators and emulators,
/// booting/launching it when needed. Matches name or id, case-insensitively.
Future<Device> resolveDevice(String query) async {
  final q = query.toLowerCase();

  final running = runningDevices();
  final exact = running.where((d) => d.id.toLowerCase() == q || d.name.toLowerCase() == q).toList();
  if (exact.length == 1) return exact.single;
  if (exact.length > 1) {
    throw FrkException('more than one device is called "$query"; use its id:\n'
        '${exact.map((d) => '  ${d.name}  id: ${d.id}').join('\n')}');
  }

  for (final s in shutDownSimulators()) {
    if (s.name.toLowerCase() == q || s.udid.toLowerCase() == q) {
      info('Booting iOS simulator ${s.name} (${s.runtime})');
      captureOrThrow('xcrun', ['simctl', 'boot', s.udid], what: 'could not boot ${s.name}');
      capture('open', ['-a', 'Simulator']);
      return Device(s.udid, s.name, Target.ios, emulator: true);
    }
  }

  for (final e in launchableEmulators()) {
    if (e.id.toLowerCase() != q && e.name.toLowerCase() != q) continue;
    final before = running.map((d) => d.id).toSet();
    info('Starting emulator ${e.id} (waiting up to 3 minutes)...');
    captureOrThrow(flutterExecutable(), ['emulators', '--launch', e.id], what: 'could not start ${e.id}');
    final deadline = DateTime.now().add(const Duration(minutes: 3));
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(seconds: 3));
      final fresh = runningDevices().where((d) => !before.contains(d.id) && d.emulator).toList();
      if (fresh.isNotEmpty) return fresh.first;
    }
    throw FrkException('emulator ${e.id} did not come up within 3 minutes');
  }

  final partial = running.where((d) => d.name.toLowerCase().contains(q)).toList();
  if (partial.length == 1) return partial.single;

  printTargets();
  throw FrkException('no device, simulator or emulator matches "$query".');
}
