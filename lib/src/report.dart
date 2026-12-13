import 'output.dart';

/// Result of one check in [Report].
enum CheckStatus {
  ok('✓', Style.green),
  problem('✗', Style.red),
  note('!', Style.yellow);

  const CheckStatus(this.symbol, this.style);
  final String symbol;
  final Style style;
}

/// A list of checks grouped in sections, as `frk doctor` and `frk verify`
/// print them. With [json] nothing is printed until [toJson].
class Report {
  Report({this.json = false});
  final bool json;

  final _checks = <({String section, CheckStatus status, String message})>[];
  String _section = '';

  int get problems => _checks.where((c) => c.status == CheckStatus.problem).length;

  void section(String name) {
    _section = name;
    if (!json) info(_checks.isEmpty ? name : '\n$name');
  }

  void ok(String message) => _add(CheckStatus.ok, message);
  void bad(String message) => _add(CheckStatus.problem, message);
  void note(String message) => _add(CheckStatus.note, message);

  /// An indented detail line under the previous check (text output only).
  void detail(String message) {
    if (!json) info('      $message');
  }

  void _add(CheckStatus status, String message) {
    _checks.add((section: _section, status: status, message: message));
    if (!json) info('  ${status.style.paint(status.symbol, enabled: Output.stdoutColour)} $message');
  }

  /// Prints the closing line: [success] or the number of problems.
  void summary({String success = 'All good.'}) {
    if (json) return;
    final colour = Output.stdoutColour;
    info(problems == 0
        ? '\n${Style.green.paint(success, enabled: colour)}'
        : '\n${Style.red.paint('$problems problem(s) found.', enabled: colour)}');
  }

  int get exitCode => problems == 0 ? 0 : 1;

  List<Map<String, String>> checksJson() => [
        for (final c in _checks) {'section': c.section, 'status': c.status.name, 'message': c.message},
      ];
}
