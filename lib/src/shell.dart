import 'dart:convert';
import 'dart:io';

/// An expected failure: printed as `error: <message>` without a stack trace.
class FrkException implements Exception {
  FrkException(this.message, {this.exitCode = 1});
  final String message;
  final int exitCode;
  @override
  String toString() => message;
}

void step(String message) => stdout.writeln('\n==> $message');
void info(String message) => stdout.writeln(message);
void warn(String message) => stderr.writeln('WARNING: $message');

/// Environment for child processes. When [strip] is given, variables whose
/// names start with any of those prefixes are removed (used to keep stray
/// `ORG_GRADLE_PROJECT_*` switches out of release builds).
Map<String, String> childEnvironment({
  Map<String, String> extra = const {},
  List<String> strip = const [],
}) {
  final env = Map<String, String>.of(Platform.environment)
    ..removeWhere((key, _) => strip.any(key.startsWith));
  env.addAll(extra);
  return env;
}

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
  final process = await Process.start(
    executable,
    args,
    workingDirectory: workingDirectory,
    environment: environment,
    includeParentEnvironment: environment == null,
    runInShell: Platform.isWindows,
    mode: ProcessStartMode.inheritStdio,
  );
  final code = await process.exitCode;
  if (code != 0) {
    throw FrkException('`$executable ${args.isEmpty ? '' : args.first}` failed (exit $code).');
  }
}

/// Runs a command and returns its result without printing anything.
ProcessResult capture(
  String executable,
  List<String> args, {
  String? workingDirectory,
  Map<String, String>? environment,
}) {
  try {
    return Process.runSync(
      executable,
      args,
      workingDirectory: workingDirectory,
      environment: environment,
      includeParentEnvironment: environment == null,
      runInShell: Platform.isWindows,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
  } on ProcessException catch (e) {
    return ProcessResult(0, 127, '', e.message);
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
  final result = capture(executable, args,
      workingDirectory: workingDirectory, environment: environment);
  if (result.exitCode != 0) {
    final detail = '${result.stderr}'.trim();
    throw FrkException('$what${detail.isEmpty ? '' : ':\n$detail'}');
  }
  return '${result.stdout}';
}

/// Full path of [tool] on PATH, or null.
String? which(String tool) {
  final result = Platform.isWindows
      ? capture('where', [tool])
      : capture('/usr/bin/env', ['which', tool]);
  if (result.exitCode != 0) return null;
  final first = '${result.stdout}'.trim().split(RegExp(r'\r?\n')).first;
  return first.isEmpty ? null : first;
}

String _quote(String arg) =>
    RegExp(r'^[A-Za-z0-9_./:=+@,%-]+$').hasMatch(arg) ? arg : "'${arg.replaceAll("'", "'\\''")}'";

/// Asks a yes/no question on the terminal. Returns false when not interactive.
bool confirm(String question) {
  if (!stdin.hasTerminal) return false;
  stdout.write('$question [y/N] ');
  final answer = stdin.readLineSync()?.trim().toLowerCase() ?? '';
  return answer == 'y' || answer == 'yes';
}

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
