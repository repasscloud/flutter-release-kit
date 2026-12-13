import 'dart:convert';
import 'dart:io';

import 'package:flutter_release_kit/src/commands/init.dart';
import 'package:flutter_release_kit/src/config.dart';
import 'package:flutter_release_kit/src/links.dart';
import 'package:flutter_release_kit/src/shell.dart';
import 'package:flutter_release_kit/src/zip.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

final _frk = p.absolute('bin/frk.dart');

void main() {
  test('the Gradle templates match the snippets frk prints', () {
    expect(File('templates/android-signing.gradle.kts').readAsStringSync(), gradleSnippet,
        reason: 'run: dart run tool/write_templates.dart');
    expect(File('templates/android-signing.gradle').readAsStringSync(), gradleSnippetGroovy,
        reason: 'run: dart run tool/write_templates.dart');
  });

  test('frk --version matches pubspec.yaml', () {
    final version = RegExp(r'^version: (\S+)', multiLine: true).firstMatch(File('pubspec.yaml').readAsStringSync())![1];
    expect(packageVersion, version);
  });

  test('the shipped templates and example parse', () {
    for (final file in ['example/release.yaml']) {
      final cfg = parseConfig(File(file).readAsStringSync(), root: '/tmp');
      expect(cfg.app, 'my-app', reason: file);
    }
  });

  test('generated release.yaml is valid for every target combination', () {
    for (final targets in [
      [Target.android],
      [Target.web],
      Target.values,
    ]) {
      for (final id in [null, 'com.example.app']) {
        final text = releaseYamlFor(app: 'my-app', targets: targets, applicationId: id, changelogSections: id != null);
        final cfg = parseConfig(text, root: '/tmp');
        expect(cfg.targets, targets);
      }
    }
  });

  group('frk init', () {
    late Directory dir;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('frk-init');
      File(p.join(dir.path, 'pubspec.yaml')).writeAsStringSync('name: my_cool_app\nversion: 1.0.0+1\n');
      for (final d in ['android/app', 'ios', 'web']) {
        Directory(p.join(dir.path, d)).createSync(recursive: true);
      }
      File(p.join(dir.path, 'android/app/build.gradle.kts'))
          .writeAsStringSync('android {\n  defaultConfig {\n    applicationId = "com.example.cool"\n  }\n}\n');
      File(p.join(dir.path, 'CHANGELOG.md')).writeAsStringSync('## [1.0.0] - 2026-01-01\n');
      File(p.join(dir.path, '.gitignore')).writeAsStringSync('build/');
    });
    tearDown(() => dir.deleteSync(recursive: true));

    ProcessResult run(List<String> args) => Process.runSync(Platform.resolvedExecutable, ['run', _frk, ...args],
        workingDirectory: dir.path, stdoutEncoding: utf8, stderrEncoding: utf8);

    test('detects name, targets, application ID and changelog style', () {
      final r = run(['init']);
      expect(r.exitCode, 0, reason: '${r.stdout}\n${r.stderr}');
      final cfg = parseConfig(File(p.join(dir.path, 'release.yaml')).readAsStringSync(), root: dir.path);
      expect(cfg.app, 'my-cool-app');
      expect(cfg.targets, [Target.android, Target.ios, Target.web]);
      expect(cfg.android!.applicationId, 'com.example.cool');
      expect(cfg.changelog, ChangelogPolicy.required);
      expect(File(p.join(dir.path, '.gitignore')).readAsStringSync(), 'build/\n# frk release output\n/dist/\n');
    });

    test('never overwrites an existing release.yaml', () {
      File(p.join(dir.path, 'release.yaml')).writeAsStringSync('keep');
      final r = run(['init']);
      expect(r.exitCode, isNot(0));
      expect(File(p.join(dir.path, 'release.yaml')).readAsStringSync(), 'keep');
    });

    test('--gradle prints the snippet for the build file the app uses', () {
      var r = run(['init', '--gradle']);
      expect(r.exitCode, 0);
      expect('${r.stdout}', gradleSnippet);
      r = run(['init', '--gradle', '--groovy']);
      expect('${r.stdout}', gradleSnippetGroovy);
      File(p.join(dir.path, 'android/app/build.gradle.kts')).renameSync(p.join(dir.path, 'android/app/build.gradle'));
      r = run(['init', '--gradle']);
      expect('${r.stdout}', gradleSnippetGroovy);
      r = run(['init', '--gradle', '--no-groovy']);
      expect('${r.stdout}', gradleSnippet);
    });

    test('--dry-run prints release.yaml and writes nothing', () {
      final r = run(['init', '--dry-run']);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect('${r.stdout}', startsWith('# yaml-language-server: \$schema=$schemaUrl'));
      expect(parseConfig('${r.stdout}', root: dir.path).app, 'my-cool-app');
      expect(File(p.join(dir.path, 'release.yaml')).existsSync(), isFalse);
      expect(File(p.join(dir.path, '.gitignore')).readAsStringSync(), 'build/');
    });

    test('detects the application ID in a Groovy build.gradle', () {
      File(p.join(dir.path, 'android/app/build.gradle.kts')).deleteSync();
      File(p.join(dir.path, 'android/app/build.gradle'))
          .writeAsStringSync("android {\n  defaultConfig {\n    applicationId 'com.example.groovy'\n  }\n}\n");
      final r = run(['init', '--dry-run']);
      expect(parseConfig('${r.stdout}', root: dir.path).android!.applicationId, 'com.example.groovy');
    });
  });

  group('zip reader', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('frk-zip'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('reads deflated and stored entries', () {
      if (which('zip') == null) {
        markTestSkipped('zip not installed');
        return;
      }
      final big = List.generate(5000, (i) => 'line $i\n').join();
      Directory(p.join(dir.path, 'base/manifest')).createSync(recursive: true);
      File(p.join(dir.path, 'base/manifest/AndroidManifest.xml')).writeAsStringSync(big);
      File(p.join(dir.path, 'small.txt')).writeAsStringSync('hi');
      final archive = p.join(dir.path, 'a.zip');
      Process.runSync('zip', ['-qr', archive, 'base'], workingDirectory: dir.path);
      Process.runSync('zip', ['-q0', archive, 'small.txt'], workingDirectory: dir.path);

      expect(String.fromCharCodes(readZipEntry(archive, 'base/manifest/AndroidManifest.xml')!), big);
      expect(String.fromCharCodes(readZipEntry(archive, 'small.txt')!), 'hi');
      expect(readZipEntry(archive, 'missing'), isNull);
    });
  });
}
