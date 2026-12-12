// The command line itself: help, usage errors, exit codes, completions.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_release_kit/src/cli.dart';
import 'package:flutter_release_kit/src/commands/completion.dart';
import 'package:flutter_release_kit/src/links.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../support/harness.dart';

void main() {
  ProcessResult frk(List<String> args, {String? dir, Map<String, String>? env}) =>
      Process.runSync(frkExecutable(), args,
          workingDirectory: dir, environment: {'NO_COLOR': '1', ...?env}, stdoutEncoding: utf8, stderrEncoding: utf8);

  final commands = FrkRunner().commands.keys.where((c) => c != 'help').toList();

  test('frk --help lists every command and exits 0', () {
    final r = frk(['--help']);
    expect(r.exitCode, 0);
    for (final c in commands) {
      expect('${r.stdout}', contains('  $c '), reason: c);
    }
    expect('${r.stdout}', contains(guideUrl));
  });

  test('no arguments prints help', () {
    final r = frk([]);
    expect(r.exitCode, 0);
    expect('${r.stdout}', contains('Available commands'));
  });

  test('every command has --help (exit 0)', () {
    for (final c in [...commands, 'keys init']) {
      final r = frk([...c.split(' '), '--help']);
      expect(r.exitCode, 0, reason: '$c: ${r.stderr}');
      expect('${r.stdout}', contains('Usage:'), reason: c);
    }
  });

  test('frk help <command> works like --help', () {
    final r = frk(['help', 'release']);
    expect(r.exitCode, 0);
    expect('${r.stdout}', contains('frk release <vX.Y.Z|patch|minor|major>'));
  });

  test('--version prints the package version', () {
    final r = frk(['--version']);
    expect(r.exitCode, 0);
    expect('${r.stdout}'.trim(), 'frk $packageVersion');
  });

  test('an unknown command suggests the closest one and exits 2', () {
    final r = frk(['relase']);
    expect(r.exitCode, 2);
    expect('${r.stderr}', contains('release'));
  });

  test('an unknown option exits 2', () {
    final r = frk(['doctor', '--bogus']);
    expect(r.exitCode, 2);
  });

  test('arguments after -- are only accepted by frk run', () {
    final r = frk(['build', 'web', '--', '--verbose']);
    expect(r.exitCode, 2);
    expect('${r.stderr}', contains('only `frk run`'));
  });

  test('outside an app, commands explain how to start', () {
    final dir = Directory.systemTemp.createTempSync('frk-empty');
    addTearDown(() => dir.deleteSync(recursive: true));
    final r = frk(['version'], dir: dir.path);
    expect(r.exitCode, 1);
    expect('${r.stderr}', contains('frk init'));
    expect('${r.stderr}', isNot(contains('#0')), reason: 'no stack trace');
  });

  test('NO_COLOR keeps escape codes out of the output', () {
    final r = frk(['--help'], env: {'NO_COLOR': '1'});
    expect('${r.stdout}', isNot(contains('\x1B[')));
  });

  group('completion', () {
    final model = CompletionModel.from(FrkRunner());

    test('covers every command, nested commands and their options', () {
      expect(model.entries.firstWhere((e) => e.path.isEmpty).words, containsAll(commands));
      final keysInit = model.entries.firstWhere((e) => e.key == 'keys init');
      expect(keysInit.words, ['android']);
      expect(keysInit.options, contains('--dname'));
      final release = model.entries.firstWhere((e) => e.key == 'release');
      expect(release.words, containsAll(['patch', 'android', 'web']));
      expect(release.options, containsAll(['--dry-run', '--abort', '--no-tree-shake-icons']));
    });

    test('rejects an unknown shell', () {
      expect(frk(['completion', 'tcsh']).exitCode, 2);
    });

    for (final shell in completionShells) {
      test('$shell script is valid syntax', () {
        final r = frk(['completion', shell]);
        expect(r.exitCode, 0);
        // The syntax checker for each shell, given the script's path.
        final List<String> Function(String)? check = switch (shell) {
          'bash' => (f) => ['bash', '-n', f],
          'zsh' => (f) => ['zsh', '-n', f],
          'fish' => (f) => ['fish', '--no-execute', f],
          'powershell' => (f) => [
                'pwsh',
                '-NoProfile',
                '-Command',
                "\$e = \$null; [void][System.Management.Automation.Language.Parser]::ParseFile('$f', [ref]\$null, "
                    "[ref]\$e); if (\$e) { \$e; exit 1 }",
              ],
          _ => null,
        };
        // On Windows, `bash` is usually the WSL launcher, not a POSIX shell.
        final posixShell = shell != 'powershell';
        final tool = check == null || (posixShell && Platform.isWindows) ? null : _which(check('x').first);
        if (check == null || tool == null) {
          markTestSkipped('${check?.call('x').first ?? shell} not installed; script generated only');
          return;
        }
        final dir = Directory.systemTemp.createTempSync('frk-comp');
        addTearDown(() => dir.deleteSync(recursive: true));
        final file = File(p.join(dir.path, 'frk.$shell'))..writeAsStringSync('${r.stdout}');
        final command = check(file.path);
        final c = Process.runSync(command.first, command.skip(1).toList());
        expect(c.exitCode, 0, reason: '${c.stderr}');
      });
    }

    test('bash completes nested commands and skips option values', () {
      if (Platform.isWindows || _which('bash') == null) return markTestSkipped('needs a POSIX bash');
      final script = '${frk(['completion', 'bash']).stdout}';
      final r = Process.runSync('bash', [
        '-c',
        '$script\nCOMP_WORDS=(frk -C /tmp keys init ""); COMP_CWORD=5; _frk; echo "\${COMPREPLY[*]}"',
      ]);
      expect('${r.stdout}'.trim().split(' ').first, 'android', reason: '${r.stderr}');
    });
  });
}

String? _which(String tool) {
  try {
    final r = Process.runSync(Platform.isWindows ? 'where' : 'which', [tool]);
    return r.exitCode == 0 ? '${r.stdout}'.trim() : null;
  } on ProcessException {
    return null;
  }
}
