import 'dart:convert';
import 'dart:io';

import 'package:flutter_release_kit/src/android_tools.dart';
import 'package:flutter_release_kit/src/commands/doctor.dart';
import 'package:flutter_release_kit/src/commands/install.dart';
import 'package:flutter_release_kit/src/commands/release.dart';
import 'package:flutter_release_kit/src/config.dart';
import 'package:flutter_release_kit/src/flutter_sdk.dart';
import 'package:flutter_release_kit/src/manifest.dart';
import 'package:flutter_release_kit/src/shell.dart';
import 'package:flutter_release_kit/src/targets.dart';
import 'package:path/path.dart' as p;
import 'package:pub_semver/pub_semver.dart';
import 'package:test/test.dart';

Directory tempDir() {
  final d = Directory.systemTemp.createTempSync('frk-unit');
  addTearDown(() => d.deleteSync(recursive: true));
  return d;
}

void main() {
  group('next version', () {
    test('patch, minor and major count from the last tag', () {
      final last = Version(1, 4, 2);
      expect(nextVersion('patch', last), Version(1, 4, 3));
      expect(nextVersion('minor', last), Version(1, 5, 0));
      expect(nextVersion('major', last), Version(2, 0, 0));
    });

    test('needs a tag to count from', () {
      expect(() => nextVersion('patch', null), throwsA(isA<FrkException>()));
    });
  });

  group('changelog sections', () {
    const changelog = '# Changelog\n\n## [Unreleased]\n- next\n\n## [1.2.0] - 2026-12-01\n\n### Added\n- a\n- b\n\n'
        '## [1.1.0] - 2026-11-01\n- old\n\n[1.2.0]: https://example.invalid/compare\n';

    test('returns the body of one version', () {
      expect(changelogSection(changelog, '1.2.0'), '### Added\n- a\n- b');
      expect(changelogSection(changelog, '1.1.0'), '- old');
    });

    test('null when the version has no section; no partial matches', () {
      expect(changelogSection(changelog, '1.3.0'), isNull);
      expect(changelogSection(changelog, '1.2'), isNull);
    });
  });

  test('extra flutter arguments are added once', () {
    expect(
        withExtraArgs(['--flavor', 'prod'], ['--no-tree-shake-icons']), ['--flavor', 'prod', '--no-tree-shake-icons']);
    expect(withExtraArgs(['--no-tree-shake-icons'], ['--no-tree-shake-icons']), ['--no-tree-shake-icons']);
    expect(withExtraArgs(['--wasm'], []), ['--wasm']);
  });

  group('certificates', () {
    test('reads the end of validity from keytool output', () {
      const out = 'Owner: CN=Example\nValid from: Mon Jan 05 10:00:00 AEDT 2026 until: Wed Mar 12 09:30:15 AEDT 2053\n'
          '\t SHA256: AB:CD\n';
      expect(parseKeytoolUntil(out), DateTime.utc(2053, 3, 12, 9, 30, 15));
      expect(parseKeytool(out)!.validUntil, DateTime.utc(2053, 3, 12, 9, 30, 15));
      expect(parseKeytoolUntil('no dates'), isNull);
    });

    test('warns within 180 days of expiry and fails after it', () {
      final now = DateTime.utc(2026, 12, 12);
      expect(certificateExpiryProblem(DateTime.utc(2053), now), isNull);
      expect(certificateExpiryProblem(null, now), isNull);
      expect(certificateExpiryProblem(DateTime.utc(2027, 3, 1), now), contains('expires on 2027-03-01'));
      expect(certificateExpiryProblem(DateTime.utc(2026, 1, 1), now), contains('expired on 2026-01-01'));
    });
  });

  group('process launching', () {
    test('flags arguments cmd.exe would misread', () {
      for (final bad in ['a&b', 'x|y', '<in', 'out>', '^', '%PATH%', '"q"']) {
        expect(hasCmdMetacharacters(bad), isTrue, reason: bad);
      }
      for (final ok in ['--dart-define=A=B', 'Pixel 9', r'C:\path\to', '--flavor']) {
        expect(hasCmdMetacharacters(ok), isFalse, reason: ok);
      }
    });

    test('runs executables directly (no shell) on macOS and Linux', () {
      if (Platform.isWindows) return markTestSkipped('POSIX only');
      final spec = launchSpec('flutter', ['build', 'a&b']);
      expect(spec.runInShell, isFalse);
      expect(spec.executable, 'flutter');
    });

    test('a missing executable is a clear error with exit code 127', () async {
      await expectLater(
          exec('frk-test-no-such-tool', [], echo: false),
          throwsA(isA<FrkException>()
              .having((e) => e.exitCode, 'exitCode', exitToolMissing)
              .having((e) => e.message, 'message', contains('was not found'))));
      expect(() => captureOrThrow('frk-test-no-such-tool', [], what: 'x'),
          throwsA(isA<FrkException>().having((e) => e.exitCode, 'exitCode', exitToolMissing)));
    });
  });

  group('flutter executable', () {
    test('FRK_FLUTTER wins', () {
      expect(flutterExecutable(tempDir().path, {'FRK_FLUTTER': '/opt/f/bin/flutter'}), '/opt/f/bin/flutter');
    });

    test('PATH flutter without FVM', () {
      expect(flutterExecutable(tempDir().path, {}), 'flutter');
    });

    test('the FVM-pinned SDK when installed, an error when not', () {
      final dir = tempDir();
      File(p.join(dir.path, '.fvmrc')).writeAsStringSync('{"flutter":"3.0.0"}');
      final nested = Directory(p.join(dir.path, 'lib'))..createSync();
      expect(() => flutterExecutable(nested.path, {}), throwsA(isA<FrkException>()));
      final bin = File(p.join(dir.path, '.fvm', 'flutter_sdk', 'bin', Platform.isWindows ? 'flutter.bat' : 'flutter'))
        ..createSync(recursive: true);
      expect(flutterExecutable(nested.path, {}), bin.path);
    });
  });

  group('manifest', () {
    test('reads SHA256SUMS lines in both text and binary form', () {
      final f = File(p.join(tempDir().path, 'SHA256SUMS'))
        ..writeAsStringSync('${'a' * 64}  app.aab\n${'B' * 64} *app web.zip\njunk\n');
      expect(readSha256Sums(f.path), {'app.aab': 'a' * 64, 'app web.zip': 'b' * 64});
    });

    test('refuses a manifest from a newer frk', () {
      final dir = tempDir();
      File(p.join(dir.path, manifestFileName)).writeAsStringSync(jsonEncode({'schemaVersion': 99}));
      expect(() => Manifest.read(dir.path), throwsA(isA<FrkException>()));
      expect(Manifest.read(tempDir().path), isNull);
    });
  });

  group('install artefacts', () {
    late Directory dir;
    late AppConfig cfg;
    setUp(() {
      dir = tempDir();
      cfg = parseConfig('app: demo\ntargets: [android]\nandroid: {application_id: com.example.demo}\n', root: dir.path);
      for (final f in ['demo-1.2.0+7.aab', 'demo-1.2.0+7.apk', 'other-1.2.0+7.aab']) {
        File(p.join(dir.path, 'dist', 'v1.2.0', f)).createSync(recursive: true);
      }
    });

    test('prefers the bundle, or the APK when asked', () {
      expect(p.basename(findInstallArtifact(cfg, 'v1.2.0', preferApk: false).path), 'demo-1.2.0+7.aab');
      expect(p.basename(findInstallArtifact(cfg, '1.2.0+7', preferApk: true).path), 'demo-1.2.0+7.apk');
      expect(findInstallArtifact(cfg, 'v1.2.0', preferApk: false).build, 7);
    });

    test('accepts a path and reads its build number', () {
      final a = findInstallArtifact(cfg, p.join(dir.path, 'dist', 'v1.2.0', 'demo-1.2.0+7.apk'), preferApk: false);
      expect(a.build, 7);
      expect(a.isBundle, isFalse);
    });

    test('rejects nonsense, missing versions and missing builds', () {
      for (final bad in ['latest', 'v9.9.9', 'v1.2.0+8']) {
        expect(() => findInstallArtifact(cfg, bad, preferApk: false), throwsA(isA<FrkException>()), reason: bad);
      }
    });
  });

  test('schema/release.schema.json allows exactly what release.yaml parsing allows', () {
    final schema = jsonDecode(File('schema/release.schema.json').readAsStringSync()) as Map<String, dynamic>;
    final props = schema['properties'] as Map<String, dynamic>;
    expect(props.keys.toSet(), topLevelKeys);
    Set<String> keysOf(Map<String, dynamic> section) => (section['properties'] as Map).keys.cast<String>().toSet();
    expect(keysOf(props['android'] as Map<String, dynamic>), {...targetKeys, ...androidKeys});
    for (final t in Target.values.where((t) => t != Target.android)) {
      final apple = t == Target.ios || t == Target.macos;
      expect(keysOf(props[t.name] as Map<String, dynamic>), {...targetKeys, if (apple) ...appleKeys}, reason: t.name);
    }
    final dev = (props['dev'] as Map<String, dynamic>)['properties'] as Map<String, dynamic>;
    expect(dev.keys.toSet(), {for (final t in Target.values) t.name});
    expect(keysOf(dev['android'] as Map<String, dynamic>), devKeys);
    expect(keysOf(dev['web'] as Map<String, dynamic>), devKeys.difference({'guard_component'}));
    final targetEnum = ((props['targets'] as Map)['items'] as Map)['enum'] as List;
    expect(targetEnum, [for (final t in Target.values) t.name]);
  });
}
