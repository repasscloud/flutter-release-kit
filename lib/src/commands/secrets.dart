import 'dart:convert';
import 'dart:io';

import '../config.dart';
import '../output.dart';
import '../secret_store.dart';
import '../secrets.dart';
import '../shell.dart';
import '../store.dart';

/// `frk secrets set <ref>`: asks for the value twice without echoing it (or
/// reads it from stdin with [fromStdin]) and stores it.
Future<void> secretsSet(String text, {required bool fromStdin, SecretStore store = const SecretStore()}) async {
  final ref = SecretRef.parse(text);
  store.checkWritable(ref);
  final String value;
  if (fromStdin) {
    final input = await stdin.transform(utf8.decoder).join();
    value = input.endsWith('\r\n')
        ? input.substring(0, input.length - 2)
        : input.endsWith('\n')
            ? input.substring(0, input.length - 1)
            : input;
  } else {
    value = readSecret('Value for $ref: ');
    if (readSecret('Type it again: ') != value) throw FrkException('the values did not match; nothing was saved.');
  }
  await store.write(ref, value);
  info('Saved $ref.');
}

/// `frk secrets exists <ref>`: 0 when stored, 1 when not. Never prints the value.
int secretsExists(String text, {SecretStore store = const SecretStore()}) {
  final ref = SecretRef.parse(text);
  if (store.exists(ref)) {
    info('$ref is stored.');
    return 0;
  }
  info('$ref is not stored.');
  return 1;
}

/// `frk secrets delete <ref>`.
int secretsDelete(String text, {required bool yes, SecretStore store = const SecretStore()}) {
  final ref = SecretRef.parse(text);
  if (!yes) {
    final answer = prompt('Delete $ref? This cannot be undone. [y/N]', defaultValue: 'n');
    if (answer.toLowerCase() != 'y' && answer.toLowerCase() != 'yes') {
      info('Nothing deleted.');
      return 1;
    }
  }
  if (!store.delete(ref)) {
    info('$ref was not stored.');
    return 1;
  }
  info('Deleted $ref.');
  return 0;
}

/// One secret this app needs, and whether it is available.
class SecretUse {
  SecretUse(this.purpose, this.where, this.ref, this.available, [this.problem]);
  final String purpose;
  final String where;
  final String? ref;
  final bool available;
  final String? problem;

  Map<String, Object?> toJson() =>
      {'purpose': purpose, 'where': where, 'ref': ref, 'available': available, if (problem != null) 'problem': problem};
}

/// The secrets [cfg] uses, from its Android settings.
List<SecretUse> secretsInUse(AppConfig? cfg, {SecretStore store = const SecretStore()}) {
  final uses = <SecretUse>[];
  final android = cfg?.android;
  if (android == null) return uses;
  final located = AndroidSigning.locateFile(android.secrets);
  if (located == null) {
    if (AndroidSigning.environmentProvided) {
      for (final key in AndroidSigning.environmentKeys) {
        final ok = (Platform.environment[key] ?? '').isNotEmpty;
        uses.add(SecretUse('Android signing', 'environment', 'env:$key', ok));
      }
    } else {
      uses.add(SecretUse('Android signing', AndroidSigning.pathFor(android.secrets), null, false, 'not found'));
    }
    return uses;
  }
  final Map<String, String> values;
  try {
    values = parseEnvFile(File(located.path).readAsStringSync(),
        name: located.path,
        allowed: {...AndroidSigning.keys, 'ANDROID_STORE_PASSWORD_REF', 'ANDROID_KEY_PASSWORD_REF'});
  } on FrkException catch (e) {
    return [SecretUse('Android signing', located.path, null, false, e.message)];
  }
  for (final key in ['ANDROID_STORE_PASSWORD', 'ANDROID_KEY_PASSWORD']) {
    final refText = values['${key}_REF'];
    if (refText != null && refText.isNotEmpty) {
      try {
        final ref = SecretRef.parse(refText);
        uses.add(SecretUse('Android $key', located.path, '$ref', store.exists(ref)));
      } on FrkException catch (e) {
        uses.add(SecretUse('Android $key', located.path, refText, false, e.message));
      }
    } else {
      uses.add(SecretUse('Android $key', located.path, null, (values[key] ?? '').isNotEmpty,
          (values[key] ?? '').isEmpty ? 'missing' : null));
    }
  }
  return uses;
}

/// `frk secrets list`.
int secretsList(AppConfig? cfg, {required bool json}) {
  final uses = secretsInUse(cfg);
  if (json) {
    printJson({
      'schema': 1,
      'store': FrkStore.root,
      'native_backend': SecretBackend.native.label,
      'secrets': [for (final u in uses) u.toJson()],
    });
  } else {
    info('frk store: ${FrkStore.root}');
    info("This computer's secret store: ${SecretBackend.native.label}:");
    if (cfg == null) {
      info('\nRun inside an app repository to list the secrets that app uses.');
    } else if (uses.isEmpty) {
      info('\n${cfg.app} uses no secrets.');
    } else {
      info('\nSecrets ${cfg.app} uses:');
      for (final u in uses) {
        final how = u.ref ?? 'written in the settings file';
        final state = u.available ? 'ok' : (u.problem ?? 'not stored');
        info('  ${u.purpose}: $how ($state)');
      }
    }
  }
  return uses.every((u) => u.available) ? 0 : 1;
}

/// The environment variables a CI job sets instead of local settings.
/// Names only; frk never prints values.
List<({String name, String purpose})> ciEnvironment(AppConfig? cfg) => [
      if (cfg == null || cfg.android != null) ...[
        (name: 'FRK_ANDROID_KEYSTORE', purpose: 'absolute path of the upload keystore, written by the job'),
        (name: 'FRK_ANDROID_STORE_PASSWORD', purpose: 'keystore password'),
        (name: 'FRK_ANDROID_KEY_ALIAS', purpose: 'key alias'),
        (name: 'FRK_ANDROID_KEY_PASSWORD', purpose: 'key password'),
      ],
    ];

/// `frk secrets ci-env`.
int secretsCiEnv(AppConfig? cfg, {required bool json}) {
  final vars = ciEnvironment(cfg);
  if (json) {
    printJson({
      'schema': 1,
      'variables': [
        for (final v in vars) {'name': v.name, 'purpose': v.purpose}
      ],
    });
    return 0;
  }
  if (vars.isEmpty) {
    info('This app needs no secrets on CI.');
    return 0;
  }
  info('Set these in your CI secrets (frk reads them when no settings file exists):');
  for (final v in vars) {
    info('  ${v.name.padRight(28)} ${v.purpose}');
  }
  return 0;
}
