import 'dart:convert';
import 'dart:io';

/// Terminal output: plain text, optional colour, and JSON for `--json`.
///
/// Colour is used only when the stream is a terminal that supports ANSI
/// escapes, `NO_COLOR` is not set, and `--no-color` was not given. The text is
/// identical with and without colour; colour only decorates symbols and labels.
class Output {
  Output._();

  /// Set from `--no-color`.
  static bool noColor = false;

  /// Set from `--json`: human-readable progress goes to stderr so stdout
  /// carries only the JSON document.
  static bool json = false;

  static bool _colourFor(Stdout stream) {
    if (noColor) return false;
    final env = Platform.environment['NO_COLOR'];
    if (env != null && env.isNotEmpty) return false;
    return stream.hasTerminal && stream.supportsAnsiEscapes;
  }

  static bool get stdoutColour => _colourFor(stdout);
  static bool get stderrColour => _colourFor(stderr);
}

/// ANSI styles. [paint] returns [text] unchanged when [enabled] is false.
enum Style {
  bold('1'),
  red('31'),
  green('32'),
  yellow('33'),
  cyan('36');

  const Style(this.code);
  final String code;

  String paint(String text, {required bool enabled}) => enabled ? '\x1B[${code}m$text\x1B[0m' : text;
}

IOSink get _human => Output.json ? stderr : stdout;
bool get _humanColour => Output.json ? Output.stderrColour : Output.stdoutColour;

/// A progress heading: `==> message`.
void step(String message) => _human.writeln('\n${Style.cyan.paint('==>', enabled: _humanColour)} $message');

/// A line of normal output.
void info(String message) => _human.writeln(message);

/// A warning on stderr.
void warn(String message) => stderr.writeln('${Style.yellow.paint('WARNING:', enabled: Output.stderrColour)} $message');

/// An error on stderr (the message of a failed command).
void error(String message) => stderr.writeln('${Style.red.paint('error:', enabled: Output.stderrColour)} $message');

/// Writes [data] as pretty-printed JSON on stdout.
void printJson(Object? data) => stdout.writeln(const JsonEncoder.withIndent('  ').convert(data));
