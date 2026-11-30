import 'dart:io';

import 'package:flutter_release_kit/src/commands/release.dart';
import 'package:flutter_release_kit/src/config.dart';
import 'package:flutter_release_kit/src/secrets.dart';
import 'package:flutter_release_kit/src/shell.dart';
import 'package:flutter_release_kit/src/version.dart';
import 'package:pub_semver/pub_semver.dart';
import 'package:test/test.dart';

void main() {
  group('release versions', () {
    test('accepts only vX.Y.Z', () {
      expect(parseReleaseTag('v1.2.3'), Version(1, 2, 3));
      for (final bad in ['1.2.3', 'v1.2', 'v1.2.3-beta', 'v01.2.3', 'v1.2.3+4', 'V1.2.3']) {
        expect(() => parseReleaseTag(bad), throwsA(isA<FrkException>()), reason: bad);
      }
    });

    test('compares numerically, not as text', () {
      expect(highestReleaseTag(['v1.0.9', 'v1.0.10', 'v1.0.2', 'backup/x', 'v2.0.0-rc']), Version(1, 0, 10));
      expect(highestReleaseTag(['other']), isNull);
    });

    test('must be strictly higher than the last tag', () {
      final last = Version(1, 1, 2);
      final pub = Version(1, 1, 2);
      expect(releaseVersionProblem(Version(1, 1, 2), lastTag: last, pubspec: pub), isNotNull);
      expect(releaseVersionProblem(Version(1, 1, 1), lastTag: last, pubspec: pub), isNotNull);
      expect(releaseVersionProblem(Version(1, 1, 3), lastTag: last, pubspec: pub), isNull);
      expect(releaseVersionProblem(Version(2, 0, 0), lastTag: last, pubspec: pub), isNull);
    });

    test('first release may use the pubspec version but not go below it', () {
      final pub = Version(1, 0, 0);
      expect(releaseVersionProblem(Version(1, 0, 0), lastTag: null, pubspec: pub), isNull);
      expect(releaseVersionProblem(Version(0, 9, 0), lastTag: null, pubspec: pub), isNotNull);
    });
  });

  group('pubspec version line', () {
    const pubspec = 'name: app\n# version: 9.9.9+9 in a comment\nversion: 1.0.0+2 # keep me\n'
        'environment:\n  sdk: ^3.6.0\n';

    test('reads name and build', () {
      final v = readPubspecVersion(pubspec);
      expect(v.name, Version(1, 0, 0));
      expect(v.build, 2);
    });

    test('rewrites only the version line and keeps its comment', () {
      final out = writePubspecVersion(pubspec, Version(1, 2, 0), 3);
      expect(out, pubspec.replaceFirst('version: 1.0.0+2 # keep me', 'version: 1.2.0+3 # keep me'));
    });

    test('missing build number counts as 0', () {
      expect(readPubspecVersion('version: 1.0.0\n').build, 0);
    });

    test('rejects a pubspec without a version', () {
      expect(() => readPubspecVersion('name: x\n'), throwsA(isA<FrkException>()));
    });
  });

  group('release.yaml', () {
    test('parses a full config', () {
      final cfg = parseConfig('''
app: health-journal
changelog: optional
targets: [android, ios, web]
android:
  application_id: com.example.app
  flavor: production
  release_artifacts: [aab, apk]
  upload_cert_sha256: "ab:cd"
dev:
  android: {flavor: review, entrypoint: lib/main_review.dart, guard_component: .ReviewEntry}
web:
  pre: [scripts/web.sh, setup]
  build_args: [--wasm]
''', root: '/tmp/x');
      expect(cfg.branch, 'main');
      expect(cfg.targets, [Target.android, Target.ios, Target.web]);
      expect(cfg.android!.secrets, 'health-journal');
      expect(cfg.android!.uploadCertSha256, 'ABCD');
      expect(cfg.releaseOptions(Target.android).flutterArgs, ['--flavor', 'production']);
      expect(cfg.devOptions(Target.android).flutterArgs,
          ['--flavor', 'review', '-t', 'lib/main_review.dart']);
      expect(cfg.devOptions(Target.web).flutterArgs, ['--wasm']);
      expect(cfg.pre[Target.web], ['scripts/web.sh', 'setup']);
      expect(cfg.checks, ['analyze', 'test']);
    });

    test('rejects typos and missing android settings', () {
      expect(() => parseConfig('app: a\ntargets: [web]\nwebb: {}\n', root: '/'), throwsA(isA<FrkException>()));
      expect(() => parseConfig('app: a\ntargets: [android]\n', root: '/'), throwsA(isA<FrkException>()));
      expect(() => parseConfig('app: A_b\ntargets: [web]\n', root: '/'), throwsA(isA<FrkException>()));
      expect(() => parseConfig('app: a\ntargets: [web, tv]\n', root: '/'), throwsA(isA<FrkException>()));
      expect(() => parseConfig('app: a\ntargets: [web]\nandroid: {application_id: x}\n', root: '/'),
          throwsA(isA<FrkException>()));
    });

    test('selects targets by list, comma list or --all', () {
      final cfg = parseConfig('app: a\ntargets: [web, linux, android]\nandroid: {application_id: x}\n', root: '/');
      expect(selectTargets(cfg, ['web,android'], all: false), [Target.android, Target.web]);
      expect(selectTargets(cfg, ['linux', 'web'], all: false), [Target.linux, Target.web]);
      expect(selectTargets(cfg, [], all: true), [Target.android, Target.linux, Target.web]);
      expect(() => selectTargets(cfg, ['ios'], all: false), throwsA(isA<FrkException>()));
      expect(() => selectTargets(cfg, [], all: false), throwsA(isA<FrkException>()));
    });
  });

  group('signing settings', () {
    test('values are verbatim after the first =', () {
      final v = parseEnvFile('# comment\n\nexport ANDROID_KEY_ALIAS=upload\r\nANDROID_STORE_PASSWORD=a b=c#d \n',
          name: 'f', allowed: AndroidSigning.keys);
      expect(v['ANDROID_KEY_ALIAS'], 'upload');
      expect(v['ANDROID_STORE_PASSWORD'], 'a b=c#d ');
    });

    test('rejects unknown keys and junk lines', () {
      expect(() => parseEnvFile('PASSWORD=x\n', name: 'f', allowed: AndroidSigning.keys),
          throwsA(isA<FrkException>()));
      expect(() => parseEnvFile('just text\n', name: 'f'), throwsA(isA<FrkException>()));
    });

    test('permission checks and fixes', () {
      if (Platform.isWindows) return;
      final dir = Directory.systemTemp.createTempSync('frk');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/s.env')..writeAsStringSync('x');
      Process.runSync('chmod', ['644', file.path]);
      expect(isPrivate(file.path), isFalse);
      makePrivate(file.path);
      expect(octal(permissionBits(file.path)!), '600');
      Process.runSync('chmod', ['755', dir.path]);
      makePrivate(dir.path);
      expect(octal(permissionBits(dir.path)!), '700');
    });

  });
}
