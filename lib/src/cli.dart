import 'dart:io';

import 'package:args/args.dart';
import 'package:args/command_runner.dart';

import 'commands/build.dart';
import 'commands/completion.dart';
import 'commands/doctor.dart';
import 'commands/init.dart';
import 'commands/install.dart';
import 'commands/keys.dart';
import 'commands/keys_store.dart';
import 'commands/migrate.dart';
import 'commands/publish.dart';
import 'commands/release.dart';
import 'commands/secrets.dart';
import 'commands/verify.dart';
import 'config.dart';
import 'devices.dart';
import 'git.dart';
import 'links.dart';
import 'output.dart';
import 'shell.dart';
import 'targets.dart';
import 'version.dart';

/// Exit code for a command line frk could not understand.
const exitUsage = 2;

/// Exit code for an unexpected internal error (a bug in frk).
const exitInternal = 70;

const _targetsHelp = 'Targets: android ios macos windows linux web (several: `android web` or `android,web`).';

/// Runs frk with [argv] and returns the process exit code. Errors are printed
/// here; nothing is thrown.
Future<int> runFrk(List<String> argv) async {
  // Everything after `--` is passed to flutter unchanged (frk run only).
  final dashDash = argv.indexOf('--');
  final args = dashDash < 0 ? argv : argv.sublist(0, dashDash);
  final passthrough = dashDash < 0 ? const <String>[] : argv.sublist(dashDash + 1);
  final runner = FrkRunner(passthrough);
  try {
    return await runner.run(args) ?? 0;
  } on UsageException catch (e) {
    error('${e.message}\n\n${e.usage}');
    return exitUsage;
  } on FrkException catch (e) {
    stderr.writeln();
    error(e.message);
    return e.exitCode;
  } catch (e, stack) {
    error('unexpected failure: $e\n$stack\n'
        'This is a bug in frk. Please report it at https://github.com/repasscloud/flutter-release-kit/issues');
    return exitInternal;
  }
}

/// The `frk` command tree. Exposed for shell completion and tests.
class FrkRunner extends CommandRunner<int> {
  FrkRunner([this.passthrough = const []])
      : super('frk', 'frk – build, deploy and release Flutter apps, the same way in every app.') {
    argParser
      ..addFlag('version', negatable: false, help: 'Print the frk version.')
      ..addOption('directory',
          abbr: 'C', valueHelp: 'path', help: 'Run as if frk was started in <path> (the app repository).')
      ..addFlag('color',
          defaultsTo: true, help: 'Colour the output when the terminal supports it (NO_COLOR also turns it off).');
    for (final c in [
      InitCommand(),
      DoctorCommand(),
      VersionCommand(),
      KeysCommand(),
      SecretsCommand(),
      MigrateCommand(),
      DevicesCommand(),
      RunCommand(),
      BuildCommand(),
      ReleaseCommand(),
      InstallCommand(),
      VerifyCommand(),
      PublishCommand(),
      ChangelogCommand(),
      CompletionCommand(),
    ]) {
      addCommand(c);
    }
  }

  /// Arguments after `--`.
  final List<String> passthrough;

  @override
  String get usageFooter => '\n$_targetsHelp\n'
      'Run anywhere inside an app repository that has a release.yaml.\n'
      'Exit codes: 0 success, 1 failure, 2 bad command line, 70 internal error, 127 missing tool, 130 interrupted.\n'
      'Full guide: $guideUrl';

  @override
  Future<int?> runCommand(ArgResults topLevelResults) async {
    Output.noColor = !topLevelResults.flag('color');
    if (topLevelResults.flag('version')) {
      info('frk $packageVersion');
      return 0;
    }
    final dir = topLevelResults.option('directory');
    if (dir != null) {
      if (!Directory(dir).existsSync()) throw FrkException('-C: $dir is not a folder.');
      Directory.current = dir;
    }
    final command = topLevelResults.command;
    if (passthrough.isNotEmpty && command?.name != 'run') {
      throw UsageException('only `frk run` passes arguments after `--` to flutter.', usage);
    }
    return super.runCommand(topLevelResults);
  }
}

/// Shared helpers for frk's commands.
abstract class FrkCommand extends Command<int> {
  ArgResults get args => argResults!;
  List<String> get rest => args.rest;

  void noPositional() {
    if (rest.isNotEmpty) usageException('unexpected: ${rest.join(' ')}');
  }

  /// `--no-tree-shake-icons`, when given, as extra flutter build arguments.
  List<String> get treeShakeArgs => args.flag('tree-shake-icons') ? const [] : const ['--no-tree-shake-icons'];

  void addTreeShakeFlag() => argParser.addFlag('tree-shake-icons',
      defaultsTo: true,
      help: 'Shrink icon fonts to the glyphs the app uses (Flutter default). --no-tree-shake-icons keeps them whole, '
          'for apps that build IconData at run time.');
}

class InitCommand extends FrkCommand {
  InitCommand() {
    argParser
      ..addFlag('gradle', negatable: false, help: 'Print the Gradle signing snippet instead of creating release.yaml.')
      ..addFlag('groovy',
          defaultsTo: null,
          help: 'With --gradle: print the Groovy (build.gradle) or, with --no-groovy, the Kotlin '
              '(build.gradle.kts) snippet. Default: whichever the app uses.')
      ..addFlag('dry-run', negatable: false, help: 'Print the release.yaml that would be written; change nothing.');
  }
  @override
  final name = 'init';
  @override
  final description = 'Create release.yaml for this app (and add /dist/ to .gitignore).';
  @override
  final category = 'Set up';

  @override
  Future<int> run() async {
    noPositional();
    init(
        gradleOnly: args.flag('gradle'),
        groovy: args.wasParsed('groovy') ? args.flag('groovy') : null,
        dryRun: args.flag('dry-run'));
    return 0;
  }
}

class DoctorCommand extends FrkCommand {
  DoctorCommand() {
    argParser
      ..addFlag('fix', negatable: false, help: 'Make secret folders 700 and files 600.')
      ..addFlag('json', negatable: false, help: 'Print the checks as JSON.');
  }
  @override
  final name = 'doctor';
  @override
  final description =
      'Check tools (Xcode, CocoaPods, Android licence), release.yaml, the signing key and file permissions.';
  @override
  final category = 'Set up';

  @override
  Future<int> run() async {
    noPositional();
    Output.json = args.flag('json');
    return doctor(fix: args.flag('fix'), json: args.flag('json'));
  }
}

class VersionCommand extends FrkCommand {
  VersionCommand() {
    argParser.addFlag('json', negatable: false, help: 'Print as JSON.');
  }
  @override
  final name = 'version';
  @override
  final description = 'Show the current version, the last release and the next build number.';
  @override
  final category = 'Set up';

  @override
  Future<int> run() async {
    noPositional();
    final cfg = loadConfig();
    final v = readPubspecVersion(File(cfg.pubspecPath).readAsStringSync());
    final git = Git(cfg.root);
    final last = git.isRepo ? highestReleaseTag(git.tags()) : null;
    if (args.flag('json')) {
      printJson({
        'schemaVersion': 1,
        'app': cfg.app,
        'version': '${v.name}',
        'build': v.build,
        'lastRelease': last == null ? null : 'v$last',
        'nextBuild': v.build + 1,
        'next': last == null
            ? null
            : {'patch': 'v${last.nextPatch}', 'minor': 'v${last.nextMinor}', 'major': 'v${last.nextMajor}'},
      });
      return 0;
    }
    info('pubspec.yaml:  $v');
    info('last release:  ${last == null ? '(none yet)' : 'v$last'}  (local tags; `frk release` fetches first)');
    info('next build:    +${v.build + 1}');
    if (last != null) {
      info('next version:  v${last.nextPatch} (patch), v${last.nextMinor} (minor), v${last.nextMajor} (major)');
    }
    return 0;
  }
}

class KeysCommand extends FrkCommand {
  KeysCommand() {
    addSubcommand(KeysInitCommand());
    addSubcommand(KeysStatusCommand());
    addSubcommand(KeysImportCommand());
  }
  @override
  final name = 'keys';
  @override
  final description = 'Manage this app\'s signing keys.';
  @override
  final category = 'Set up';
}

class KeysInitCommand extends FrkCommand {
  KeysInitCommand() {
    argParser.addOption('dname',
        valueHelp: 'CN=...', help: 'Certificate details, e.g. "CN=Example Pty Ltd, C=AU" (asked for if omitted).');
  }
  @override
  final name = 'init';
  @override
  final description = 'Create a new upload key for this app and its private settings file (never overwrites a key).';
  @override
  String get invocation => 'frk keys init android [--dname "..."]';

  @override
  Future<int> run() async {
    if (rest.length != 1 || rest.single != 'android') usageException('use: frk keys init android');
    await keysInitAndroid(loadConfig(), dname: args.option('dname'));
    return 0;
  }
}

class SecretsCommand extends FrkCommand {
  SecretsCommand() {
    addSubcommand(SecretsSetCommand());
    addSubcommand(SecretsExistsCommand());
    addSubcommand(SecretsDeleteCommand());
    addSubcommand(SecretsListCommand());
    addSubcommand(SecretsCiEnvCommand());
  }
  @override
  final name = 'secrets';
  @override
  final description = 'Store and check passwords and tokens in this computer\'s secret store (never prints them).';
  @override
  final category = 'Set up';
  @override
  String get usageFooter => '\nA secret reference is <backend>:<name>. Backends: keychain (macOS), '
      'secret-service (Linux), env (environment variable), file (a private file). '
      'Example: keychain:frk:my-app:android-store-password';
}

String _oneRef(FrkCommand c, String verb) {
  if (c.rest.length != 1) c.usageException('use: frk secrets $verb <backend>:<name>');
  return c.rest.single;
}

class SecretsSetCommand extends FrkCommand {
  SecretsSetCommand() {
    argParser.addFlag('stdin',
        negatable: false, help: 'Read the value from standard input instead of asking (for scripts).');
  }
  @override
  final name = 'set';
  @override
  final description = 'Save a secret (asked for twice without echo, or read from --stdin). Replaces an older value.';
  @override
  String get invocation => 'frk secrets set <backend>:<name> [--stdin]';
  @override
  Future<int> run() async {
    await secretsSet(_oneRef(this, 'set'), fromStdin: args.flag('stdin'));
    return 0;
  }
}

class SecretsExistsCommand extends FrkCommand {
  @override
  final name = 'exists';
  @override
  final description = 'Exit 0 when a secret is stored, 1 when not. A secret store that cannot be read (no '
      'Secret Service, a locked keyring) is an error, not "not stored". Never prints the value.';
  @override
  String get invocation => 'frk secrets exists <backend>:<name>';
  @override
  Future<int> run() async => secretsExists(_oneRef(this, 'exists'));
}

class SecretsDeleteCommand extends FrkCommand {
  SecretsDeleteCommand() {
    argParser.addFlag('yes', abbr: 'y', negatable: false, help: 'Do not ask for confirmation.');
  }
  @override
  final name = 'delete';
  @override
  final description = 'Delete a stored secret (asks first).';
  @override
  String get invocation => 'frk secrets delete <backend>:<name> [--yes]';
  @override
  Future<int> run() async => secretsDelete(_oneRef(this, 'delete'), yes: args.flag('yes'));
}

class SecretsListCommand extends FrkCommand {
  SecretsListCommand() {
    argParser.addFlag('json', negatable: false, help: 'Print as JSON.');
  }
  @override
  final name = 'list';
  @override
  final description = 'Show the secrets this app uses and whether each is available (never their values).';
  @override
  Future<int> run() async {
    noPositional();
    Output.json = args.flag('json');
    return secretsList(findConfig(), json: Output.json);
  }
}

class SecretsCiEnvCommand extends FrkCommand {
  SecretsCiEnvCommand() {
    argParser.addFlag('json', negatable: false, help: 'Print as JSON.');
  }
  @override
  final name = 'ci-env';
  @override
  final description = 'Print the environment variable names a CI job sets for this app (names only).';
  @override
  Future<int> run() async {
    noPositional();
    Output.json = args.flag('json');
    return secretsCiEnv(findConfig(), json: Output.json);
  }
}

class MigrateCommand extends FrkCommand {
  MigrateCommand() {
    argParser
      ..addFlag('dry-run', negatable: false, help: 'Show what would be copied; change nothing.')
      ..addFlag('yes', abbr: 'y', negatable: false, help: 'Do not ask for confirmation.')
      ..addFlag('cleanup',
          negatable: false, help: 'Delete old settings folders that were already migrated (never keystores).');
  }
  @override
  final name = 'migrate';
  @override
  final description = 'Copy settings made by frk 0.2 (~/.config/flutter-release) into the frk store, '
      'checking every copy. Nothing is moved or deleted.';
  @override
  final category = 'Set up';
  @override
  Future<int> run() async {
    noPositional();
    if (args.flag('cleanup')) {
      if (args.flag('dry-run')) usageException('--cleanup and --dry-run cannot be combined.');
      return migrateCleanup(yes: args.flag('yes'));
    }
    return migrate(dryRun: args.flag('dry-run'), yes: args.flag('yes'));
  }
}

class KeysStatusCommand extends FrkCommand {
  KeysStatusCommand() {
    argParser.addFlag('json', negatable: false, help: 'Print as JSON.');
  }
  @override
  final name = 'status';
  @override
  final description = 'List every key, certificate, profile and credential in the frk store, with expiry dates.';
  @override
  Future<int> run() async {
    noPositional();
    Output.json = args.flag('json');
    return keysStatus(json: Output.json);
  }
}

class KeysImportCommand extends FrkCommand {
  KeysImportCommand() {
    argParser
      ..addOption('team', valueHelp: 'id', help: 'The team the files belong to, e.g. your Apple team ID (required).')
      ..addFlag('dry-run', negatable: false, help: 'Show what would be copied; change nothing.')
      ..addFlag('yes', abbr: 'y', negatable: false, help: 'Do not ask for confirmation.');
  }
  @override
  final name = 'import';
  @override
  final description = 'Copy existing Apple certificates and profiles, or a Google Play service-account key, into the '
      'frk store (the originals stay).';
  @override
  String get invocation => 'frk keys import apple|google --team <id> <file>... [--dry-run] [--yes]';
  @override
  Future<int> run() async {
    if (rest.isEmpty || !importExtensions.containsKey(rest.first)) usageException('use: $invocation');
    final team = args.option('team') ?? (throw UsageException('--team is required.', usage));
    return keysImport(rest.first, team, rest.sublist(1), dryRun: args.flag('dry-run'), yes: args.flag('yes'));
  }
}

class PublishCommand extends FrkCommand {
  PublishCommand() {
    addSubcommand(PublishGoogleCommand());
    addSubcommand(PublishAppleCommand());
  }
  @override
  final name = 'publish';
  @override
  final description = 'Take a release to an online store (only when you ask; build and release never do).';
  @override
  final category = 'Publish';
}

class PublishGoogleCommand extends FrkCommand {
  PublishGoogleCommand() {
    addSubcommand(PublishGoogleAuthCommand());
    addSubcommand(PublishGoogleTracksCommand());
    addSubcommand(PublishGoogleUploadCommand());
    addSubcommand(PublishGooglePromoteCommand());
    addSubcommand(PublishGoogleRolloutCommand());
    addSubcommand(PublishGoogleListingCommand());
    addSubcommand(PublishGoogleCheckCommand());
  }
  @override
  final name = 'google';
  @override
  final description = 'Google Play.';
}

class PublishGoogleAuthCommand extends FrkCommand {
  PublishGoogleAuthCommand() {
    addSubcommand(PublishGoogleAuthValidateCommand());
  }
  @override
  final name = 'auth';
  @override
  final description = 'Google Play credentials.';
}

class PublishGoogleAuthValidateCommand extends FrkCommand {
  PublishGoogleAuthValidateCommand() {
    argParser
      ..addOption('credentials',
          valueHelp: 'key.json',
          help: 'Service-account key to use (default: FRK_PLAY_SERVICE_ACCOUNT, then android.play in release.yaml).')
      ..addFlag('json', negatable: false, help: 'Print as JSON.');
  }
  @override
  final name = 'validate';
  @override
  final description = 'Sign in with the service account and check it can read this app. Changes nothing.';
  @override
  Future<int> run() async {
    noPositional();
    Output.json = args.flag('json');
    return publishGoogleAuthValidate(credentials: args.option('credentials'), json: Output.json);
  }
}

class PublishGoogleTracksCommand extends FrkCommand {
  PublishGoogleTracksCommand() {
    argParser
      ..addOption('credentials',
          valueHelp: 'key.json',
          help: 'Service-account key to use (default: FRK_PLAY_SERVICE_ACCOUNT, then android.play in release.yaml).')
      ..addMultiOption('track', valueHelp: 'name', help: 'Also show this custom track (repeatable).')
      ..addFlag('json', negatable: false, help: 'Print as JSON.');
  }
  @override
  final name = 'tracks';
  @override
  final description = 'Show the releases on each Google Play track. Changes nothing.';
  @override
  Future<int> run() async {
    noPositional();
    Output.json = args.flag('json');
    return publishGoogleTracks(
        credentials: args.option('credentials'), extraTracks: args.multiOption('track'), json: Output.json);
  }
}

class PublishGoogleUploadCommand extends FrkCommand {
  PublishGoogleUploadCommand() {
    argParser
      ..addOption('track',
          defaultsTo: 'internal', valueHelp: 'name', help: 'internal, alpha, beta, production or a custom track.')
      ..addOption('rollout',
          valueHelp: 'percent', help: 'Staged rollout to this percentage of users (above 0, below 100).')
      ..addFlag('draft', negatable: false, help: 'Upload as a draft release, to finish in Play Console.')
      ..addOption('release-notes',
          valueHelp: 'file',
          help:
              "What's new: a text file of up to 500 characters (default: every store/google/<language>/release_notes.txt).")
      ..addOption('language', defaultsTo: 'en-US', valueHelp: 'code', help: 'Language of --release-notes.')
      ..addFlag('changes-not-sent-for-review',
          negatable: false, help: 'Commit without sending for review (when Play Console asks for it).')
      ..addFlag('cancel-in-review',
          negatable: false, help: 'If other changes are in review, cancel that review and resubmit them with these.')
      ..addOption('credentials', valueHelp: 'key.json', help: 'Service-account key to use.')
      ..addFlag('dry-run', negatable: false, help: 'Check and show the plan; upload nothing.')
      ..addFlag('yes', abbr: 'y', negatable: false, help: 'Do not ask before uploading (not enough for production).')
      ..addOption('confirm-production',
          valueHelp: 'application-id', help: 'Confirm a production change without being asked (the app\'s ID).');
  }
  @override
  final name = 'upload';
  @override
  final description = "Upload the release's app bundle to a Google Play track.\n\n"
      'Safe to run again: a version already on the track is reported, not sent twice. Each run keeps a record '
      'in dist/vX.Y.Z/publish/.';
  @override
  String get invocation => 'frk publish google upload [vX.Y.Z] [options]';
  @override
  Future<int> run() async {
    final rest = args.rest;
    if (rest.length > 1) throw UsageException('only one version may be given.', usage);
    final rollout = args.option('rollout');
    final pct = rollout == null ? null : double.tryParse(rollout.replaceAll('%', ''));
    if (rollout != null && pct == null) throw UsageException('--rollout must be a number, e.g. 10.', usage);
    return publishGoogleUpload(
      PlayUploadRequest(
        track: args.option('track')!,
        versionArg: rest.firstOrNull,
        rolloutPercent: pct,
        draft: args.flag('draft'),
        releaseNotesFile: args.option('release-notes'),
        language: args.option('language')!,
        changesNotSentForReview: args.flag('changes-not-sent-for-review'),
        cancelInReview: args.flag('cancel-in-review'),
      ),
      credentials: args.option('credentials'),
      dryRun: args.flag('dry-run'),
      yes: args.flag('yes'),
      confirmProduction: args.option('confirm-production'),
    );
  }
}

void _addTrackChangeOptions(ArgParser parser) => parser
  ..addOption('credentials', valueHelp: 'key.json', help: 'Service-account key to use.')
  ..addFlag('cancel-in-review',
      negatable: false, help: 'If other changes are in review, cancel that review and resubmit them with these.')
  ..addFlag('dry-run', negatable: false, help: 'Show the change; make none.')
  ..addFlag('yes', abbr: 'y', negatable: false, help: 'Do not ask (not enough for production).')
  ..addOption('confirm-production',
      valueHelp: 'application-id', help: "Confirm a production change without being asked (the app's ID).");

double? _percentOption(ArgResults args, String name, String usage) {
  final value = args.option(name);
  if (value == null) return null;
  return double.tryParse(value.replaceAll('%', '')) ??
      (throw UsageException('--$name must be a number, e.g. 10.', usage));
}

class PublishGooglePromoteCommand extends FrkCommand {
  PublishGooglePromoteCommand() {
    argParser
      ..addOption('from',
          valueHelp: 'track', mandatory: true, help: 'Track whose newest completed release is promoted.')
      ..addOption('to', valueHelp: 'track', mandatory: true, help: 'Track it goes to.')
      ..addOption('rollout', valueHelp: 'percent', help: 'Staged rollout to this percentage of users.')
      ..addFlag('draft', negatable: false, help: 'As a draft, to finish in Play Console.');
    _addTrackChangeOptions(argParser);
  }
  @override
  final name = 'promote';
  @override
  final description = "Promote a track's newest completed release to another track (e.g. internal to production).";
  @override
  Future<int> run() async {
    noPositional();
    return publishGooglePromote(args.option('from')!, args.option('to')!,
        percent: _percentOption(args, 'rollout', usage),
        draft: args.flag('draft'),
        credentials: args.option('credentials'),
        dryRun: args.flag('dry-run'),
        yes: args.flag('yes'),
        confirmProduction: args.option('confirm-production'),
        cancelInReview: args.flag('cancel-in-review'));
  }
}

class PublishGoogleRolloutCommand extends FrkCommand {
  PublishGoogleRolloutCommand() {
    argParser
      ..addOption('percent', valueHelp: 'percent', help: 'Raise the staged rollout to this percentage.')
      ..addFlag('halt', negatable: false, help: 'Stop the rollout reaching more users.')
      ..addFlag('resume', negatable: false, help: 'Resume a halted rollout.')
      ..addFlag('complete', negatable: false, help: 'Release to everyone.');
    _addTrackChangeOptions(argParser);
  }
  @override
  final name = 'rollout';
  @override
  final description = 'Change the staged rollout on a track: raise it, halt, resume or complete it.';
  @override
  String get invocation => 'frk publish google rollout [track] (--percent <n> | --halt | --resume | --complete)';
  @override
  Future<int> run() async {
    final rest = args.rest;
    if (rest.length > 1) throw UsageException('give one track.', usage);
    final percent = _percentOption(args, 'percent', usage);
    final actions = [
      if (percent != null) RolloutAction.percent,
      if (args.flag('halt')) RolloutAction.halt,
      if (args.flag('resume')) RolloutAction.resume,
      if (args.flag('complete')) RolloutAction.complete,
    ];
    if (actions.length != 1) throw UsageException('give one of --percent, --halt, --resume or --complete.', usage);
    return publishGoogleRollout(rest.firstOrNull ?? 'production', actions.single,
        percent: percent,
        credentials: args.option('credentials'),
        dryRun: args.flag('dry-run'),
        yes: args.flag('yes'),
        confirmProduction: args.option('confirm-production'),
        cancelInReview: args.flag('cancel-in-review'));
  }
}

class PublishGoogleListingCommand extends FrkCommand {
  PublishGoogleListingCommand() {
    addSubcommand(PublishGoogleListingPullCommand());
    addSubcommand(PublishGoogleListingDiffCommand());
    addSubcommand(PublishGoogleListingApplyCommand());
  }
  @override
  final name = 'listing';
  @override
  final description = 'Store listing text (titles, descriptions, contact details) kept in store/.';
}

class PublishGoogleListingPullCommand extends FrkCommand {
  PublishGoogleListingPullCommand() {
    argParser
      ..addOption('credentials', valueHelp: 'key.json', help: 'Service-account key to use.')
      ..addFlag('dry-run', negatable: false, help: 'Show what would be written.')
      ..addFlag('force', negatable: false, help: 'Overwrite local files that differ from Google Play.');
  }
  @override
  final name = 'pull';
  @override
  final description = "Copy Google Play's listing into store/ (changes only local files).";
  @override
  Future<int> run() {
    noPositional();
    return publishGoogleListingPull(
        credentials: args.option('credentials'), dryRun: args.flag('dry-run'), force: args.flag('force'));
  }
}

class PublishGoogleListingDiffCommand extends FrkCommand {
  PublishGoogleListingDiffCommand() {
    argParser
      ..addOption('credentials', valueHelp: 'key.json', help: 'Service-account key to use.')
      ..addFlag('json', negatable: false, help: 'Print as JSON.');
  }
  @override
  final name = 'diff';
  @override
  final description = 'Compare store/ with Google Play. Changes nothing.';
  @override
  Future<int> run() {
    noPositional();
    Output.json = args.flag('json');
    return publishGoogleListingDiff(credentials: args.option('credentials'), json: Output.json);
  }
}

class PublishGoogleListingApplyCommand extends FrkCommand {
  PublishGoogleListingApplyCommand() {
    argParser
      ..addOption('credentials', valueHelp: 'key.json', help: 'Service-account key to use.')
      ..addFlag('dry-run', negatable: false, help: 'Show the changes; make none.')
      ..addFlag('force',
          negatable: false,
          help: "Also send values changed in Google Play since the last pull (store/'s version wins).")
      ..addOption('confirm-production',
          valueHelp: 'application-id', help: "Confirm without being asked (the app's ID); listings are public.");
  }
  @override
  final name = 'apply';
  @override
  final description = "Send store/'s listing changes to Google Play (confirmed like a production change).";
  @override
  Future<int> run() {
    noPositional();
    return publishGoogleListingApply(
        credentials: args.option('credentials'),
        dryRun: args.flag('dry-run'),
        confirmProduction: args.option('confirm-production'),
        force: args.flag('force'));
  }
}

class PublishGoogleCheckCommand extends FrkCommand {
  PublishGoogleCheckCommand() {
    argParser
      ..addOption('credentials', valueHelp: 'key.json', help: 'Service-account key to check for.')
      ..addFlag('json', negatable: false, help: 'Print as JSON.');
  }
  @override
  final name = 'check';
  @override
  final description = 'What is still needed to release on Google Play, including Play Console tasks. Offline.';
  @override
  Future<int> run() async {
    noPositional();
    Output.json = args.flag('json');
    return publishGoogleCheck(credentials: args.option('credentials'), json: Output.json);
  }
}

class PublishAppleCommand extends FrkCommand {
  PublishAppleCommand() {
    addSubcommand(PublishAppleAuthCommand());
  }
  @override
  final name = 'apple';
  @override
  final description = 'App Store Connect (iOS and macOS). Uploads and submissions arrive in 0.4.0.';
}

class PublishAppleAuthCommand extends FrkCommand {
  PublishAppleAuthCommand() {
    addSubcommand(PublishAppleAuthValidateCommand());
  }
  @override
  final name = 'auth';
  @override
  final description = 'App Store Connect API key.';
}

class PublishAppleAuthValidateCommand extends FrkCommand {
  PublishAppleAuthValidateCommand() {
    argParser
      ..addOption('team', valueHelp: 'name', help: 'frk store team (default: app_store.team in release.yaml).')
      ..addFlag('json', negatable: false, help: 'Print as JSON.');
  }
  @override
  final name = 'validate';
  @override
  final description = 'Sign a token with the App Store Connect key and check it can read the app. Changes nothing.';
  @override
  Future<int> run() async {
    noPositional();
    Output.json = args.flag('json');
    return publishAppleAuthValidate(team: args.option('team'), json: Output.json);
  }
}

class DevicesCommand extends FrkCommand {
  DevicesCommand() {
    argParser.addFlag('json', negatable: false, help: 'Print as JSON.');
  }
  @override
  final name = 'devices';
  @override
  final description = 'List phones, emulators and simulators you can run on.';
  @override
  final category = 'Develop';

  @override
  Future<int> run() async {
    noPositional();
    if (args.flag('json')) {
      printJson(targetsJson());
    } else {
      printTargets();
    }
    return 0;
  }
}

class RunCommand extends FrkCommand {
  RunCommand() {
    argParser
      ..addFlag('release', negatable: false, help: 'Run a release-mode build (not on iOS simulators).')
      ..addFlag('profile', negatable: false, help: 'Run a profile-mode build.')
      ..addFlag('prod', negatable: false, help: 'Use the release flavour, entrypoint and arguments instead of dev:.');
  }
  @override
  final name = 'run';
  @override
  final description = 'Run with hot reload, booting the emulator or simulator if needed (no device: list them).';
  @override
  final category = 'Develop';
  @override
  String get invocation => 'frk run [device] [--release|--profile] [--prod] [-- flutter run arguments]';

  @override
  Future<int> run() async {
    final cfg = loadConfig();
    if (rest.isEmpty) {
      printTargets();
      return 0;
    }
    if (rest.length > 1) usageException('quote device names with spaces: frk run "iPhone 17"');
    final device = await resolveDevice(rest.single);
    final mode = args.flag('release')
        ? 'release'
        : args.flag('profile')
            ? 'profile'
            : 'debug';
    info('Running on ${device.name} (${device.platform?.name}, $mode)');
    await runOnDevice(cfg, device,
        mode: mode, prod: args.flag('prod'), resident: true, extra: (runner as FrkRunner).passthrough);
    return 0;
  }
}

class BuildCommand extends FrkCommand {
  BuildCommand() {
    argParser
      ..addOption('deploy', valueHelp: 'device', help: 'Build, install and launch on this device instead.')
      ..addFlag('debug', negatable: false, help: 'Debug mode (default: release mode, debug-signed).')
      ..addFlag('prod', negatable: false, help: 'Use the release flavour, entrypoint and arguments instead of dev:.')
      ..addFlag('bump', defaultsTo: true, help: 'Raise the build number in pubspec.yaml first (not committed).');
    addTreeShakeFlag();
  }
  @override
  final name = 'build';
  @override
  final description = 'Quick debug-signed build for testing; raises the build number (not committed).';
  @override
  final category = 'Develop';
  @override
  String get invocation => 'frk build <targets|all> [options]\n       frk build --deploy <device> [options]';

  @override
  Future<int> run() async {
    await build(loadConfig(),
        targetNames: rest,
        debug: args.flag('debug'),
        prod: args.flag('prod'),
        deploy: args.option('deploy'),
        bump: args.flag('bump'),
        extraArgs: treeShakeArgs);
    return 0;
  }
}

class ReleaseCommand extends FrkCommand {
  ReleaseCommand() {
    argParser
      ..addFlag('all', negatable: false, help: 'Release every target in release.yaml.')
      ..addFlag('dry-run', negatable: false, help: 'Run every check and change nothing.')
      ..addFlag('skip-checks', negatable: false, help: 'Skip flutter analyze and flutter test.')
      ..addFlag('skip-unavailable', negatable: false, help: 'With --all, leave out targets this machine cannot build.')
      ..addFlag('offline', negatable: false, help: 'Do not fetch tags from origin first.')
      ..addFlag('bump', defaultsTo: true, help: 'Raise the build number; --no-bump keeps the one in pubspec.yaml.')
      ..addFlag('abort',
          negatable: false, help: 'Undo the version commit of an interrupted release (with --dry-run: only show it).');
    addTreeShakeFlag();
  }
  @override
  final name = 'release';
  @override
  final description = 'Signed release: checks, version commit, build, verify, dist/, tag. Never pushes.';
  @override
  final category = 'Release';
  @override
  String get invocation => 'frk release <vX.Y.Z|patch|minor|major> <targets|--all> [options]\n'
      '       frk release --abort [--dry-run]';

  @override
  Future<int> run() async {
    if (args.flag('abort')) {
      noPositional();
      final ignored = ['all', 'skip-checks', 'skip-unavailable', 'offline', 'bump', 'tree-shake-icons']
          .where(args.wasParsed)
          .map((o) => '--$o');
      if (ignored.isNotEmpty) {
        usageException('--abort only undoes a commit; ${ignored.join(', ')} has no effect with it.');
      }
      abortRelease(loadConfig(), dryRun: args.flag('dry-run'));
      return 0;
    }
    if (rest.isEmpty) usageException('give the version first: frk release v1.2.0 android (or patch, minor, major)');
    await release(loadConfig(),
        versionArg: rest.first,
        targetNames: rest.sublist(1),
        all: args.flag('all'),
        dryRun: args.flag('dry-run'),
        skipChecks: args.flag('skip-checks'),
        skipUnavailable: args.flag('skip-unavailable'),
        offline: args.flag('offline'),
        bumpBuild: args.flag('bump'),
        extraArgs: treeShakeArgs);
    return 0;
  }
}

class InstallCommand extends FrkCommand {
  InstallCommand() {
    argParser
      ..addFlag('launch', negatable: false, help: 'Start the app after installing it.')
      ..addFlag('apk', negatable: false, help: 'Install the release .apk instead of the .aab when both exist.')
      ..addFlag('force', negatable: false, help: 'Allow installing an older build than the one on the device.');
  }
  @override
  final name = 'install';
  @override
  final description = 'Install a released Android build from dist/ on a device, keeping the app\'s data.';
  @override
  final category = 'Release';
  @override
  String get invocation => 'frk install <vX.Y.Z[+N]|file.aab|file.apk> <device> [options]';

  @override
  Future<int> run() async {
    if (rest.length != 2) usageException('use: frk install vX.Y.Z <device>  (quote names with spaces)');
    await install(loadConfig(),
        what: rest[0],
        deviceQuery: rest[1],
        force: args.flag('force'),
        launch: args.flag('launch'),
        preferApk: args.flag('apk'));
    return 0;
  }
}

class VerifyCommand extends FrkCommand {
  @override
  final name = 'verify';
  @override
  final description = 'Check a release in dist/: checksums, manifest, Android signer and application ID.';
  @override
  final category = 'Release';
  @override
  String get invocation => 'frk verify [vX.Y.Z]   (default: the last release tag)';

  @override
  Future<int> run() async {
    if (rest.length > 1) usageException('use: frk verify [vX.Y.Z]');
    return verify(loadConfig(), versionArg: rest.firstOrNull);
  }
}

class ChangelogCommand extends FrkCommand {
  @override
  final name = 'changelog';
  @override
  final description = 'Print the CHANGELOG.md section for a version (default: the pubspec version), '
      'e.g. for store release notes.';
  @override
  final category = 'Release';
  @override
  String get invocation => 'frk changelog [vX.Y.Z]';

  @override
  Future<int> run() async {
    if (rest.length > 1) usageException('use: frk changelog [vX.Y.Z]');
    final cfg = loadConfig();
    final version = rest.isEmpty
        ? '${readPubspecVersion(File(cfg.pubspecPath).readAsStringSync()).name}'
        : '${parseReleaseTag(rest.single.startsWith('v') ? rest.single : 'v${rest.single}')}';
    final file = File('${cfg.root}${Platform.pathSeparator}CHANGELOG.md');
    if (!file.existsSync()) throw FrkException('${file.path} does not exist.');
    final section = changelogSection(file.readAsStringSync(), version);
    if (section == null) throw FrkException('CHANGELOG.md has no "## [$version]" section.');
    stdout.writeln(section);
    return 0;
  }
}
