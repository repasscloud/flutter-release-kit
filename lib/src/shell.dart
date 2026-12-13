import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'output.dart';

export 'output.dart' show info, step, warn;

/// Exit code for a required tool that is not installed (as shells use).
const exitToolMissing = 127;

/// Exit code after Ctrl-C or SIGTERM (128 + SIGINT, as shells use).
const exitInterrupted = 130;

/// An expected failure: printed as `error: <message>` without a stack trace.
class FrkException implements Exception {
  FrkException(this.message, {this.exitCode = 1});
  final String message;
  final int exitCode;
  @override
  String toString() => message;
}

/// Environment for child processes. When [strip] is given, variables whose
/// names start with any of those prefixes are removed (used to keep stray
/// `ORG_GRADLE_PROJECT_*` switches out of release builds).
Map<String, String> childEnvironment({
  Map<String, String> extra = const {},
  List<String> strip = const [],
}) {
  final env = Map<String, String>.of(Platform.environment)..removeWhere((key, _) => strip.any(key.startsWith));
  env.addAll(extra);
  return env;
}

/// How to start [executable] on this OS.
///
/// On Windows, `.exe` files start directly. Batch files (`flutter.bat`, for
/// example) need `cmd.exe`, which re-parses the command line; arguments with
/// characters cmd treats specially are refused rather than risk running
/// something other than what was asked.
({String executable, bool runInShell}) launchSpec(String executable, List<String> args) {
  if (!Platform.isWindows) return (executable: executable, runInShell: false);
  final resolved = _resolveWindows(executable);
  // Not on PATH: fail like Process.start does elsewhere, so callers report
  // exit code 127. (Through cmd.exe it would just be "exit 1".)
  if (resolved == _notFound) throw ProcessException(executable, args, 'not found on PATH', 2);
  // `where` itself could not run: let cmd.exe try to find it.
  if (resolved == null) return (executable: executable, runInShell: true);
  final lower = resolved.toLowerCase();
  if (lower.endsWith('.bat') || lower.endsWith('.cmd')) {
    final bad = args.where(hasCmdMetacharacters).toList();
    if (bad.isNotEmpty) {
      throw FrkException('on Windows, $executable runs through cmd.exe, which would misread these arguments: '
          '${bad.join(' ')}\nRemove the characters & | < > ^ % " from them (for example in build_args).');
    }
    return (executable: resolved, runInShell: true);
  }
  return (executable: resolved, runInShell: false);
}

/// True when [arg] contains a character `cmd.exe` interprets.
bool hasCmdMetacharacters(String arg) => RegExp(r'[&|<>^%"]').hasMatch(arg);

final _windowsResolved = <String, String?>{};
const _notFound = '';

String? _resolveWindows(String executable) => _windowsResolved.putIfAbsent(executable, () {
      if (executable.contains(r'\') || executable.contains('/')) return executable;
      try {
        final r = Process.runSync('where', [executable], stdoutEncoding: utf8);
        if (r.exitCode != 0) return _notFound;
        final lines = '${r.stdout}'.split(RegExp(r'\r?\n')).map((l) => l.trim()).where((l) => l.isNotEmpty);
        // `where` lists extensionless shims first; prefer something runnable.
        for (final l in lines) {
          final lower = l.toLowerCase();
          if (lower.endsWith('.exe') || lower.endsWith('.bat') || lower.endsWith('.cmd')) return l;
        }
        return lines.isEmpty ? _notFound : lines.first;
      } on ProcessException {
        return null;
      }
    });

FrkException _missing(String executable) => FrkException(
    '`$executable` was not found. Install it or add it to your PATH (`frk doctor` checks the tools frk needs).',
    exitCode: exitToolMissing);

/// The child process [exec] is waiting for, so an interrupt can stop it.
Process? _running;

/// Stops the child process [exec] is waiting for, if any.
void killRunningProcess() => _running?.kill();

/// Runs [executable] with the terminal attached. Throws on a non-zero exit.
/// The command line is echoed; the environment (which may hold passwords) is not.
Future<void> exec(
  String executable,
  List<String> args, {
  String? workingDirectory,
  Map<String, String>? environment,
  bool echo = true,
}) async {
  if (echo) info('\$ ${[executable, ...args].map(_quote).join(' ')}');
  final Process process;
  try {
    final spec = launchSpec(executable, args);
    process = await Process.start(
      spec.executable,
      args,
      workingDirectory: workingDirectory,
      environment: environment,
      includeParentEnvironment: environment == null,
      runInShell: spec.runInShell,
      mode: ProcessStartMode.inheritStdio,
    );
  } on ProcessException {
    throw _missing(executable);
  }
  _running = process;
  final int code;
  try {
    code = await process.exitCode;
  } finally {
    _running = null;
  }
  if (code != 0) {
    throw FrkException('`$executable ${args.isEmpty ? '' : args.first}` failed (exit $code).');
  }
}

/// Runs a command and returns its result without printing anything. A missing
/// executable gives exit code 127 instead of throwing.
ProcessResult capture(
  String executable,
  List<String> args, {
  String? workingDirectory,
  Map<String, String>? environment,
}) {
  try {
    final spec = launchSpec(executable, args);
    return Process.runSync(
      spec.executable,
      args,
      workingDirectory: workingDirectory,
      environment: environment,
      includeParentEnvironment: environment == null,
      runInShell: spec.runInShell,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
  } on ProcessException catch (e) {
    return ProcessResult(0, exitToolMissing, '', e.message);
  }
}

/// Like [capture] but throws [FrkException] with [what] on failure.
String captureOrThrow(
  String executable,
  List<String> args, {
  required String what,
  String? workingDirectory,
  Map<String, String>? environment,
}) {
  final result = capture(executable, args, workingDirectory: workingDirectory, environment: environment);
  if (result.exitCode == exitToolMissing && '${result.stdout}'.isEmpty && which(executable) == null) {
    throw _missing(executable);
  }
  if (result.exitCode != 0) {
    final detail = '${result.stderr}'.trim();
    throw FrkException('$what${detail.isEmpty ? '' : ':\n$detail'}');
  }
  return '${result.stdout}';
}

/// Full path of [tool] on PATH, or null.
String? which(String tool) {
  final ProcessResult result;
  try {
    result = Platform.isWindows
        ? Process.runSync('where', [tool], stdoutEncoding: utf8)
        : Process.runSync('/usr/bin/env', ['which', tool], stdoutEncoding: utf8);
  } on ProcessException {
    return null;
  }
  if (result.exitCode != 0) return null;
  final first = '${result.stdout}'.trim().split(RegExp(r'\r?\n')).first;
  return first.isEmpty ? null : first;
}

String _quote(String arg) =>
    RegExp(r'^[A-Za-z0-9_./:=+@,%-]+$').hasMatch(arg) ? arg : "'${arg.replaceAll("'", "'\\''")}'";

/// Reads a line without echoing it (for passwords).
String readSecret(String prompt) {
  if (!stdin.hasTerminal) throw FrkException('a terminal is needed to type the password.');
  stdout.write(prompt);
  stdin.echoMode = false;
  try {
    return stdin.readLineSync() ?? '';
  } finally {
    stdin.echoMode = true;
    stdout.writeln();
  }
}

String prompt(String question, {String? defaultValue}) {
  if (!stdin.hasTerminal) {
    if (defaultValue != null) return defaultValue;
    throw FrkException('a terminal is needed to answer: $question');
  }
  stdout.write(defaultValue == null ? '$question: ' : '$question [$defaultValue]: ');
  final answer = stdin.readLineSync()?.trim() ?? '';
  return answer.isEmpty ? (defaultValue ?? '') : answer;
}

/// Runs [body] with Ctrl-C (and SIGTERM where supported) caught: the running
/// child process is stopped and [body] sees the failure, so its own cleanup
/// runs. Afterwards the failure is reported as an interruption (exit 130).
///
/// Use it around steps that must be undone if they don't finish.
Future<T> guardInterrupts<T>(Future<T> Function() body) async {
  var interrupted = false;
  void onSignal(ProcessSignal _) {
    if (interrupted) return;
    interrupted = true;
    stderr.writeln('\nInterrupted; stopping and cleaning up (this takes a moment)...');
    killRunningProcess();
  }

  final subscriptions = <StreamSubscription<ProcessSignal>>[
    ProcessSignal.sigint.watch().listen(onSignal),
    if (!Platform.isWindows) ProcessSignal.sigterm.watch().listen(onSignal),
  ];
  _interruptedCheck = () => interrupted;
  try {
    return await body();
  } on Object {
    if (interrupted) throw FrkException('interrupted.', exitCode: exitInterrupted);
    rethrow;
  } finally {
    _interruptedCheck = null;
    for (final s in subscriptions) {
      await s.cancel();
    }
  }
}

bool Function()? _interruptedCheck;

/// Throws when an interrupt arrived during [guardInterrupts]. Call between
/// steps so a Ctrl-C during synchronous work is noticed promptly.
void throwIfInterrupted() {
  if (_interruptedCheck?.call() ?? false) throw FrkException('interrupted.', exitCode: exitInterrupted);
}
