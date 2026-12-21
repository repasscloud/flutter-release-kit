import 'dart:convert';
import 'dart:io';

import 'secrets.dart';
import 'shell.dart';

/// Where a secret is kept. Written `<backend>:<name>`, for example
/// `keychain:apple:developer-id-p12`, `env:FRK_ANDROID_STORE_PASSWORD` or
/// `file:~/secrets/play.txt`.
///
/// - `keychain`: the macOS login keychain, a generic password whose service is
///   `<name>` and whose account is the current user (or `<name>@<account>`).
///   Items made with `security add-generic-password -a "$USER" -s <name>`
///   work as they are.
/// - `secret-service`: the Linux Secret Service (GNOME Keyring, KWallet) via
///   `secret-tool`. frk stores items with attributes `application=frk`,
///   `service=<name>` and `account=<user>`, labelled `frk: <name>`. Reads and
///   deletes match on `service` and `account` only, so items saved by frk 0.2
///   (without `application`) or by hand still work.
/// - `wincred`: Windows Credential Manager (planned for 0.5.0; see #75).
/// - `env`: an environment variable, for CI.
/// - `file`: the whole content of a private (600) file, without a final line
///   break.
class SecretRef {
  SecretRef._(this.backend, this.name, this.account);

  final SecretBackend backend;
  final String name;

  /// The keychain or Secret Service account; null means the current user.
  final String? account;

  static SecretRef parse(String text) {
    final colon = text.indexOf(':');
    if (colon <= 0 || colon == text.length - 1) {
      throw FrkException("'$text' is not a secret reference. Use <backend>:<name>, where backend is one of "
          '${SecretBackend.values.map((b) => b.label).join(', ')}.');
    }
    final label = text.substring(0, colon);
    final backend = SecretBackend.values.where((b) => b.label == label).firstOrNull ??
        (throw FrkException("unknown secret backend '$label' in '$text'. Use one of "
            '${SecretBackend.values.map((b) => b.label).join(', ')}.'));
    var name = text.substring(colon + 1);
    String? account;
    if (backend == SecretBackend.keychain || backend == SecretBackend.secretService) {
      final at = name.lastIndexOf('@');
      if (at > 0 && at < name.length - 1) {
        account = name.substring(at + 1);
        name = name.substring(0, at);
      }
    }
    if (backend == SecretBackend.env && !RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(name)) {
      throw FrkException("'$name' is not a valid environment variable name.");
    }
    if (RegExp(r'[\x00-\x1f]').hasMatch(name)) throw FrkException('a secret name cannot contain control characters.');
    return SecretRef._(backend, name, account);
  }

  String get effectiveAccount => account ?? currentUser();

  @override
  String toString() => '${backend.label}:$name${account == null ? '' : '@$account'}';
}

enum SecretBackend {
  keychain('keychain'),
  secretService('secret-service'),
  wincred('wincred'),
  env('env'),
  file('file');

  const SecretBackend(this.label);
  final String label;

  /// The backend for this OS's own secret store.
  static SecretBackend get native => Platform.isMacOS
      ? keychain
      : Platform.isWindows
          ? wincred
          : secretService;
}

String currentUser() =>
    Platform.environment['USER'] ?? Platform.environment['USERNAME'] ?? Platform.environment['LOGNAME'] ?? 'frk';

/// Reads and writes secrets. Values are never put on a command line: they
/// come back on a child's stdout and go in on its stdin.
class SecretStore {
  const SecretStore();

  /// The value of [ref]. Throws [FrkException] with a fix when it is missing.
  String read(SecretRef ref) {
    final value = tryRead(ref);
    if (value == null) throw FrkException(missingMessage(ref));
    return value;
  }

  /// The value of [ref], or null when it does not exist.
  String? tryRead(SecretRef ref) {
    switch (ref.backend) {
      case SecretBackend.env:
        final value = Platform.environment[ref.name];
        return value == null || value.isEmpty ? null : value;
      case SecretBackend.file:
        final path = expandHome(ref.name);
        if (!File(path).existsSync()) return null;
        if (!isPrivate(path)) {
          throw FrkException('$path can be read by other users (mode ${octal(permissionBits(path)!)}). '
              'Run: chmod 600 $path');
        }
        final text = File(path).readAsStringSync();
        return text.endsWith('\r\n')
            ? text.substring(0, text.length - 2)
            : text.endsWith('\n')
                ? text.substring(0, text.length - 1)
                : text;
      case SecretBackend.keychain:
        _requireOs(ref, Platform.isMacOS, 'macOS');
        final r = capture('security', ['find-generic-password', '-a', ref.effectiveAccount, '-s', ref.name, '-w']);
        _requireTool(r, 'security');
        if (r.exitCode != 0) return null;
        return _chomp('${r.stdout}');
      case SecretBackend.secretService:
        final r = capture('secret-tool', ['lookup', 'service', ref.name, 'account', ref.effectiveAccount]);
        _requireTool(r, 'secret-tool', hint: _secretToolInstall);
        // secret-tool exits 1 quietly when nothing matches. Anything on
        // stderr means the Secret Service itself failed: not running (SSH,
        // CI, a container), or a locked keyring whose prompt was dismissed.
        if (r.exitCode != 0) {
          final detail = '${r.stderr}'.trim();
          if (detail.isNotEmpty) throw FrkException(_secretServiceUnavailable(ref, detail));
          // A locked keyring whose unlock prompt can't be shown (no display)
          // or was dismissed also fails quietly. `search --all` lists locked
          // items without unlocking them or loading their values, so an item
          // found here means locked, not missing. Its output is never shown.
          final search =
              capture('secret-tool', ['search', '--all', 'service', ref.name, 'account', ref.effectiveAccount]);
          if (search.exitCode == 0 && '${search.stdout}'.contains(RegExp(r'^label = ', multiLine: true))) {
            throw FrkException(_secretServiceUnavailable(ref, 'the item exists, but its keyring is locked'));
          }
          return null;
        }
        final value = '${r.stdout}';
        return value.isEmpty ? null : value;
      case SecretBackend.wincred:
        throw FrkException(_wincredUnsupported);
    }
  }

  bool exists(SecretRef ref) => tryRead(ref) != null;

  /// Stores [value] under [ref], replacing any earlier value.
  Future<void> write(SecretRef ref, String value) async {
    checkWritable(ref);
    if (value.isEmpty) throw FrkException('an empty secret cannot be stored.');
    switch (ref.backend) {
      case SecretBackend.env:
        throw StateError('unreachable');
      case SecretBackend.file:
        final path = expandHome(ref.name);
        final file = File(path);
        if (!file.parent.existsSync()) ensurePrivateDir(file.parent.path);
        if (!file.existsSync()) file.createSync();
        makePrivate(path);
        file.writeAsStringSync(value);
      case SecretBackend.keychain:
        _requireOs(ref, Platform.isMacOS, 'macOS');
        if (RegExp(r'[^\x20-\x7e]').hasMatch(value)) {
          // `security -w` prints such values as hex, so they would not read back.
          throw FrkException('the macOS keychain backend accepts printable ASCII only.');
        }
        String quote(String s) => '"${s.replaceAll(r'\', r'\\').replaceAll('"', r'\"')}"';
        // `security -i` reads commands on stdin, so the value never reaches a
        // command line or the process list.
        await _runWithStdin(
            'security',
            ['-i'],
            'add-generic-password -U -a ${quote(ref.effectiveAccount)} -s ${quote(ref.name)} '
                '-l ${quote('frk: ${ref.name}')} -w ${quote(value)}\n',
            what: 'could not save ${ref.name} in the keychain');
      case SecretBackend.secretService:
        if (value.contains('\n')) throw FrkException('a secret cannot contain a line break.');
        Future<void> store() => _runWithStdin(
            'secret-tool',
            [
              'store', '--label=frk: ${ref.name}', //
              'application', 'frk', 'service', ref.name, 'account', ref.effectiveAccount,
            ],
            value,
            what: 'could not save ${ref.name} with secret-tool',
            hint: 'install $_secretToolInstall. If it is installed, the keyring may be locked or there is no '
                'Secret Service in this session (SSH, CI, a container): unlock it, or use a file: or env: '
                'reference instead (doc/setup/linux.md)');
        await store();
        // An item saved without application=frk (by frk 0.2 or by hand) is
        // not replaced by that store, and reads may still find it first.
        // Clear every item for this service and account, then store once more.
        if (tryRead(ref) != value) {
          final r = capture('secret-tool', ['clear', 'service', ref.name, 'account', ref.effectiveAccount]);
          final detail = '${r.stderr}'.trim();
          if (r.exitCode != 0 && detail.isNotEmpty) throw FrkException(_secretServiceUnavailable(ref, detail));
          await store();
          if (tryRead(ref) != value) {
            throw FrkException('$ref was saved, but reading it back gives a different value. Check the keyring for '
                'other items with service ${ref.name} (Seahorse: Passwords and Keys), and remove them.');
          }
        }
      case SecretBackend.wincred:
        throw FrkException(_wincredUnsupported);
    }
  }

  /// Throws when frk cannot store secrets in [ref]'s backend, before anything is asked for.
  void checkWritable(SecretRef ref) {
    if (ref.backend == SecretBackend.env) {
      throw FrkException('frk cannot set an environment variable for later runs. '
          'Set ${ref.name} in your CI secrets or shell instead.');
    }
    if (ref.backend == SecretBackend.wincred) throw FrkException(_wincredUnsupported);
  }

  /// Deletes [ref]. Returns false when it did not exist.
  bool delete(SecretRef ref) {
    switch (ref.backend) {
      case SecretBackend.env:
        throw FrkException('frk cannot unset an environment variable. Remove ${ref.name} where it is set.');
      case SecretBackend.file:
        final file = File(expandHome(ref.name));
        if (!file.existsSync()) return false;
        file.deleteSync();
        return true;
      case SecretBackend.keychain:
        _requireOs(ref, Platform.isMacOS, 'macOS');
        final r = capture('security', ['delete-generic-password', '-a', ref.effectiveAccount, '-s', ref.name]);
        _requireTool(r, 'security');
        return r.exitCode == 0;
      case SecretBackend.secretService:
        if (!exists(ref)) return false;
        final r = capture('secret-tool', ['clear', 'service', ref.name, 'account', ref.effectiveAccount]);
        _requireTool(r, 'secret-tool');
        final detail = '${r.stderr}'.trim();
        if (r.exitCode != 0 && detail.isNotEmpty) throw FrkException(_secretServiceUnavailable(ref, detail));
        return r.exitCode == 0;
      case SecretBackend.wincred:
        throw FrkException(_wincredUnsupported);
    }
  }

  /// What to do when [ref] is missing.
  String missingMessage(SecretRef ref) => switch (ref.backend) {
        SecretBackend.env => 'the environment variable ${ref.name} is not set.',
        SecretBackend.file => 'the secret file ${expandHome(ref.name)} does not exist.',
        _ => '$ref is not stored. Save it with: frk secrets set $ref',
      };
}

const _secretToolInstall = 'libsecret-tools (Debian/Ubuntu) or libsecret (Fedora)';

String _secretServiceUnavailable(SecretRef ref, String detail) =>
    'the Secret Service could not be used for $ref: ${detail.split('\n').first}\n'
    'There may be no Secret Service in this session (SSH, CI, a container), or the keyring is locked. Unlock it '
    '(log in to the desktop, or run gnome-keyring-daemon --unlock), or use a file: or env: reference instead '
    '(doc/setup/linux.md).';

/// Which secret store this computer can use, for `frk doctor`. Reads
/// nothing secret: on Linux it looks up an item that never exists, which
/// only shows whether the Secret Service answers.
({bool ok, String message}) nativeBackendStatus() {
  if (Platform.isMacOS) {
    return which('security') == null
        ? (ok: false, message: 'secret store: the macOS keychain, but `security` is not on PATH')
        : (ok: true, message: 'secret store: macOS keychain (keychain:)');
  }
  if (Platform.isWindows) {
    return (
      ok: true,
      message: 'secret store: env: and file: references (Windows Credential Manager is planned for 0.5.0)'
    );
  }
  if (which('secret-tool') == null) {
    return (
      ok: false,
      message: 'secret store: secret-tool not found, so secret-service: references will not work. '
          'Install $_secretToolInstall, or use file: or env: references'
    );
  }
  final r = capture('secret-tool', ['lookup', 'application', 'frk', 'service', 'frk-doctor-probe']);
  final detail = '${r.stderr}'.trim();
  return r.exitCode == 0 || detail.isEmpty
      ? (ok: true, message: 'secret store: Secret Service via secret-tool (secret-service:)')
      : (
          ok: false,
          message: 'secret store: the Secret Service is not available here (${detail.split('\n').first}). '
              'Use file: or env: references, or unlock the keyring (doc/setup/linux.md)'
        );
}

const _wincredUnsupported = 'the Windows Credential Manager backend (wincred:) is planned for frk 0.5.0 '
    '(https://github.com/repasscloud/flutter-release-kit/issues/75). Use env: or file: references on Windows for now.';

void _requireOs(SecretRef ref, bool ok, String os) {
  if (!ok) throw FrkException('$ref uses the ${ref.backend.label} backend, which only works on $os.');
}

void _requireTool(ProcessResult r, String tool, {String? hint}) {
  if (r.exitCode == exitToolMissing && which(tool) == null) {
    throw FrkException('$tool is not on PATH${hint == null ? '' : ' ($hint)'}.', exitCode: exitToolMissing);
  }
}

String _chomp(String s) => s.endsWith('\n') ? s.substring(0, s.length - 1) : s;

Future<void> _runWithStdin(String executable, List<String> args, String input,
    {required String what, String? hint}) async {
  final Process process;
  try {
    process = await Process.start(executable, args);
  } on ProcessException {
    throw FrkException('$executable is not on PATH${hint == null ? '' : ' ($hint)'}.', exitCode: exitToolMissing);
  }
  final out = process.stdout.transform(utf8.decoder).join();
  final err = process.stderr.transform(utf8.decoder).join();
  process.stdin.write(input);
  await process.stdin.close();
  final code = await process.exitCode;
  await out;
  final detail = (await err).trim();
  // `security -i` reports a failed command on stderr but still exits 0.
  if (code != 0 || (executable == 'security' && detail.isNotEmpty)) {
    throw FrkException('$what${detail.isEmpty ? '' : ':\n$detail'}${hint == null ? '' : '\n($hint)'}');
  }
}
