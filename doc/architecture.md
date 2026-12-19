# How frk is built

This is a contributor's map of the code. For using frk, read the
[guide](RELEASING.md).

## Principles

- **Local first, publish on request.** frk runs on the developer's machine.
  `frk build` and `frk release` are offline: they never contact a store and
  never push. Getting a release into a store is a separate, explicit step,
  `frk publish <provider>`, which only runs when asked, supports `--dry-run`
  on every write and asks again before production changes. frk needs no frk
  account and sends no telemetry.
- **Refuse rather than guess.** Wrong config, a lower version, a dirty tree or
  a wrong signer stop the command with a message that says what to do. A
  target this machine can't build is refused, not skipped.
- **Verify, don't assume.** Signing keys are opened before the build, and every
  artefact is checked after it.
- **Secrets never reach a command line or the output.** They go through
  environment variables or private (0600) temporary files deleted in `finally`.
- **Few dependencies.** `args`, `crypto`, `path`, `pub_semver` and `yaml`,
  plus `http` and `pointycastle` for the store APIs that `frk publish` calls
  (HTTPS, and RS256/ES256 JWT signing in Dart, so no Ruby, Python or
  `openssl` is needed).

## Layout

```
bin/frk.dart                  entry point: exitCode = await runFrk(argv)
lib/flutter_release_kit.dart  public library: config parsing and version rules
lib/src/
  cli.dart                    CommandRunner, global options, every Command class, exit codes
  output.dart                 step/info/warn/error, colour (TTY, NO_COLOR, --no-color), JSON mode
  shell.dart                  exec/capture/which, Windows launch rules, interrupt handling, FrkException
  config.dart                 release.yaml model and strict validation
  version.dart                vX.Y.Z tags, pubspec version line
  git.dart                    the few git operations frk uses
  secrets.dart                Android signing settings (store, frk 0.2 location, FRK_ANDROID_*), permission checks
  store.dart                  the frk store: root per OS, layout, store.yaml schema_version
  secret_store.dart           secret references and backends: keychain, secret-service, env, file
  publish/api_client.dart     HTTPS for store APIs: retries with backoff, Retry-After, timeouts, redacted errors
  publish/jwt.dart            PKCS#8 keys in memory; RS256 (Google) and ES256 (App Store Connect) JWTs
  publish/redact.dart         strips tokens, JWTs, private keys and secret fields from any text frk shows
  android_tools.dart          keytool, apksigner, application ID checks
  apple_tools.dart            Xcode, iOS platform and CocoaPods readiness checks
  zip.dart                    minimal zip reader (AAB manifest check without aapt2)
  flutter_sdk.dart            which flutter to run: FRK_FLUTTER, FVM, PATH
  targets.dart                quick build, run and release build for each target; Artifact
  devices.dart                flutter devices/emulators, simctl
  host.dart                   which targets this OS can build
  manifest.dart               release-manifest.json and SHA256SUMS
  release_lock.dart           one release at a time; interrupted-release detection
  report.dart                 ✓/✗/! check lists for doctor and verify (text or JSON)
  links.dart                  guide URL and package version
  commands/                   one file per command's logic
schema/release.schema.json    JSON Schema for release.yaml (kept in step by a test)
templates/                    Gradle snippets and the env example (written by tool/write_templates.dart)
```

`cli.dart` only parses arguments and calls a function in `commands/`. Those
functions take plain values, so tests can call them directly.

## The release flow

`commands/release.dart`:

1. `ReleaseLock.acquire`: refuse a second concurrent release.
2. Refuse when an interrupted release is present (an untagged `release vX.Y.Z`
   HEAD), and point at `--abort`.
3. Check the branch, the clean tree and the tags; resolve `patch|minor|major`;
   check that the version goes up; check the changelog.
4. Open the signing key with keytool. This is the first point where a mistake
   costs no build time.
5. `flutter analyze` and `flutter test`, inside `guardInterrupts`.
6. Commit `pubspec.yaml`, build, verify, write `dist/`, tag. All of this runs
   inside `guardInterrupts` and a `try`. On any failure or signal: kill the
   running child, `git reset --keep HEAD~1`, delete `dist/vX.Y.Z/`, and exit
   (130 for a signal).

`guardInterrupts` watches SIGINT, and SIGTERM where available. A signal kills
the running child process, so the awaited `exec` fails and the normal `catch`
path does the rollback. frk never calls `exit()` from a signal handler.

## Running processes

- `exec` streams output (inheritStdio); `capture` collects it. A missing
  executable becomes `FrkException(exitCode: 127)` with an install hint.
- On Windows, executables are resolved with `where`. `.exe` files run directly.
  `.bat` and `.cmd` need `cmd.exe`, so frk refuses arguments containing
  `& | < > ^ % "` there instead of letting `cmd.exe` reinterpret them.
- Android signing values reach Gradle only in the release build environment.
  `childEnvironment` strips `FRK_*` from every other build.

## Tests

- `test/unit/` covers pure functions: parsing, version rules, keytool output,
  launch rules and the schema/parser agreement.
- `test/e2e/` covers the compiled `frk` (built once into
  `.dart_tool/frk-test/`). It runs against throwaway git repositories, with
  fake `flutter`, `adb` and `bundletool` scripts on `PATH`. See
  `test/support/harness.dart`. These tests include a real SIGINT during a
  build, and a check that passwords never appear on a command line.
- The end-to-end tests use POSIX shell scripts as fakes, so they run on macOS
  and Linux. They also run on Windows, but only the unit and CLI tests do
  anything there. CI runs on Linux only for now, on several Dart releases
  (see `CONTRIBUTING.md`).

## Adding a command

1. Put its logic in `lib/src/commands/<name>.dart` as a function that takes
   plain values.
2. Add a `FrkCommand` subclass in `cli.dart`, with a one-line description, a
   `category` and an `invocation`. Shell completion picks it up from the
   command tree.
3. Add tests (unit and e2e), a section in `doc/commands.md`, and a changelog
   entry.
