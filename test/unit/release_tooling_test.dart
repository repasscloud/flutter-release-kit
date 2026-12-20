import 'dart:io';

import 'package:test/test.dart';

/// Checks for `tool/release-macos-binary.sh` and `tool/macos/frk.entitlements`,
/// which build, sign and notarise the frk binary for macOS.
void main() {
  const script = 'tool/release-macos-binary.sh';
  final hasBash = !Platform.isWindows;
  // Probed only where bash runs: Windows may have no `which`, and the probe
  // runs while tests are registered, before any skip takes effect.
  final hasPython3 = hasBash && Process.runSync('which', ['python3']).exitCode == 0;

  group('macOS binary entitlements', () {
    test('grant only unsigned executable memory', () {
      // The Dart AOT runtime needs this under the hardened runtime, or macOS
      // kills frk at launch. Anything broader weakens the signature for no gain.
      final plist = File('tool/macos/frk.entitlements').readAsStringSync();
      final keys = RegExp(r'<key>([^<]+)</key>').allMatches(plist).map((m) => m[1]).toList();
      expect(keys, ['com.apple.security.cs.allow-unsigned-executable-memory']);
      expect(plist, contains('<true/>'));
    });
  });

  group('macOS DMG', () {
    test('icons sit where the background draws the arrow', () {
      final background = File('tool/macos/dmg/background.py').readAsStringSync();
      final settings = File('tool/macos/dmg/settings.py').readAsStringSync();
      final m = RegExp(r'FRK_X, BIN_X, ICON_Y = (\d+), (\d+), (\d+)').firstMatch(background)!;
      final (frk, bin, y) = (m[1], m[2], m[3]);
      expect(settings, contains('icon_locations = {name: ($frk, $y), "bin": ($bin, $y)}'));
      expect(settings, contains('symlinks = {"bin": "/usr/local/bin"}'));
    });

    test('pins every DMG tool to an exact version', () {
      final lines = File('tool/macos/dmg/requirements.txt')
          .readAsLinesSync()
          .where((l) => l.trim().isNotEmpty && !l.startsWith('#'));
      expect(lines, isNotEmpty);
      for (final l in lines) {
        expect(l, matches(RegExp(r'^[A-Za-z0-9_.-]+==\d+(\.\d+)*$')), reason: l);
      }
    });
  });

  group('release-macos-binary.sh', skip: hasBash ? null : 'needs bash', () {
    test('is valid bash and executable', () {
      expect(Process.runSync('bash', ['-n', script]).exitCode, 0);
      final mode = File(script).statSync().mode;
      expect(mode & 0x40, isNot(0), reason: 'owner execute bit');
    });

    test('refuses an unknown option before doing anything', () {
      final r = Process.runSync('bash', [script, '--bogus']);
      expect(r.exitCode, 1);
      expect(r.stderr, contains('unknown option: --bogus'));
    });

    test('--help prints the usage', () {
      final r = Process.runSync('bash', [script, '--help']);
      expect(r.exitCode, 0);
      expect(r.stdout, contains('--dry-run'));
      expect(r.stdout, contains('--notary-profile'));
      expect(r.stdout, isNot(contains('set -euo')), reason: 'usage stops at the header');
    });

    /// A folder of stand-ins for the macOS tools the script checks for, with
    /// `uname` reporting a Mac with [cpu] (Apple silicon by default). Returns
    /// the PATH to use.
    String fakeMac(Directory dir, {required String pythonVersion, String cpu = 'arm64'}) {
      void stub(String name, String body) {
        final f = File('${dir.path}/$name')..writeAsStringSync('#!/bin/sh\n$body\n');
        Process.runSync('chmod', ['+x', f.path]);
      }

      for (final t in ['dart', 'codesign', 'xcrun', 'tar', 'shasum', 'plutil', 'iconutil', 'tiffutil', 'diskutil']) {
        stub(t, 'echo "unexpected call: $t \$*" >&2; exit 99');
      }
      stub('uname', 'case "\$1" in -s) echo Darwin ;; -m) echo $cpu ;; *) echo Darwin ;; esac');
      stub('security', r'''echo '  1) 0123456789ABCDEF "Developer ID Application: Test (TEAM123456)"' ''');
      final (major, minor) = (pythonVersion.split('.')[0], pythonVersion.split('.')[1]);
      stub('fakepython', 'exec /usr/bin/env python3 -c "import sys; sys.exit(($major, $minor) < (3, 11))"');
      return '${dir.path}:/usr/bin:/bin';
    }

    test('stops before building when Python is older than 3.11', () {
      // Regression: dmgbuild 2.0.0 and Pillow 13 need 3.11+, and Apple's
      // python3 is 3.9, so the DMG step failed after compiling and signing.
      final dir = Directory.systemTemp.createTempSync('frk-fakemac');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = fakeMac(dir, pythonVersion: '3.9');
      final r = Process.runSync('bash', [script, '--dry-run'],
          environment: {'PATH': path, 'FRK_PYTHON': '${dir.path}/fakepython'}, includeParentEnvironment: false);
      expect(r.exitCode, 1, reason: '${r.stderr}');
      expect(r.stderr, contains('is not Python 3.11 or newer'));
      expect(r.stderr, isNot(contains('unexpected call')), reason: 'nothing may run before the check');
    }, skip: hasPython3 ? null : 'needs python3');

    test('refuses an Intel Mac before building', () {
      // frk's macOS binary is Apple silicon only (Dart can't cross-compile).
      final dir = Directory.systemTemp.createTempSync('frk-fakemac');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = fakeMac(dir, pythonVersion: '3.12', cpu: 'x86_64');
      final r = Process.runSync('bash', [script, '--dry-run'],
          environment: {'PATH': path, 'FRK_PYTHON': '${dir.path}/fakepython'}, includeParentEnvironment: false);
      expect(r.exitCode, 1, reason: '${r.stderr}');
      expect(r.stderr, contains('Apple silicon only'));
      expect(r.stderr, contains('dart pub global activate flutter_release_kit'));
      expect(r.stderr, isNot(contains('unexpected call')), reason: 'nothing may run before the check');
    });

    test('names the Homebrew tarball and DMG after the aarch64 target triple', () {
      final text = File(script).readAsStringSync();
      expect(text, contains('arm64) triple=aarch64-apple-darwin'));
      expect(text, contains(r'name="frk-$version-$triple"'));
      expect(text, contains(r'tarball="$work/$name.tar.gz"'));
      // frk alone at the top, with no AppleDouble files or extended attributes.
      expect(text, contains('COPYFILE_DISABLE=1 tar --no-mac-metadata --no-xattrs --no-acls'));
      expect(text, contains(r'shasum -a 256 frk "$name.tar.gz" "$name.dmg"'));
      expect(text, isNot(contains('.zip')));
    });

    test('mounts the DMG with option spellings older macOS accepts', () {
      // Regression: Ventura's diskutil rejects --mountOptions/--readOnly.
      final text = File(script).readAsStringSync();
      expect(text, contains('diskutil image attach -nobrowse -readOnly'));
      expect(text, isNot(contains('--mountOptions')));
      expect(text, isNot(contains('--readOnly')));
    });

    test('can read packageVersion from links.dart', () {
      // The script reads the version with sed and this exact line shape.
      final links = File('lib/src/links.dart').readAsStringSync();
      expect(links, matches(RegExp(r"^const packageVersion = '\d+\.\d+\.\d+';$", multiLine: true)));
    });
  });
}
