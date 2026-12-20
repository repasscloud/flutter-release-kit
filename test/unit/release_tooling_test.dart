import 'dart:io';

import 'package:test/test.dart';

/// Checks for `tool/release-macos-binary.sh` and `tool/macos/frk.entitlements`,
/// which build, sign and notarise the frk binary for macOS.
void main() {
  const script = 'tool/release-macos-binary.sh';
  final hasBash = !Platform.isWindows;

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
    });

    test('can read packageVersion from links.dart', () {
      // The script reads the version with sed and this exact line shape.
      final links = File('lib/src/links.dart').readAsStringSync();
      expect(links, matches(RegExp(r"^const packageVersion = '\d+\.\d+\.\d+';$", multiLine: true)));
    });
  });
}
