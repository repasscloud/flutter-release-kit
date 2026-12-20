# Contributing to frk

Thanks for helping. Bug reports, documentation fixes and pull requests are all
welcome.

## Before you start

- **Bugs:** open an issue with the bug template. Include `frk --version`, your
  OS, the command you ran and its output. Never include real keystores or
  passwords.
- **Features:** open an issue first, so we can agree on the scope before you
  write code. frk deliberately stays local by default:
  - `frk build` and `frk release` never push, upload or contact a service
    (apart from `git fetch`);
  - store access lives only in explicit `frk publish <provider>` commands,
    with `--dry-run` for every write and a second confirmation for production;
  - it never pushes git, needs no frk account and sends no telemetry.

  Proposals that change that need a strong case.
- **Security problems:** report them privately, as described in
  [SECURITY.md](SECURITY.md).

## Set up

You need the Dart SDK (3.6 or later). Flutter is only needed to try frk on a
real app; the tests use a fake `flutter`.

```sh
git clone https://github.com/repasscloud/flutter-release-kit.git
cd flutter-release-kit
dart pub get
dart run bin/frk.dart --help
```

To use your checkout as `frk` everywhere:

```sh
dart pub global activate --source path .
```

## Checks

CI runs these on Linux only, to save runner minutes: pull requests get one
quick job on the latest stable Dart, and the slower checks run after a merge to
main. Those test on Dart stable, beta (allowed to fail), the three stable
releases before the current one, and the lowest SDK `pubspec.yaml` allows. The
list of releases is worked out on each run, so it never needs updating. macOS
and Windows are commented out in `.github/workflows/ci.yml`. Run the checks
before you push, on macOS too if you changed anything Apple-specific:

```sh
dart format lib bin test tool
dart analyze --fatal-infos
dart test
```

The first `dart test` compiles frk into `.dart_tool/frk-test/` for the
end-to-end tests. Later runs recompile only when a source file changed.

## Making a change

- Read [doc/architecture.md](doc/architecture.md) for the layout and the rules
  the code follows.
- Every fixed bug needs a regression test. Every new option needs a test and a
  line in its command's help.
- For user-visible changes, update:
  - `CHANGELOG.md`, under the next version's `## [X.Y.Z] - Unreleased`
    heading (add one if there isn't one yet);
  - [doc/commands.md](doc/commands.md) or
    [doc/configuration.md](doc/configuration.md);
  - the [guide](doc/RELEASING.md), if it describes the behaviour.
- A new `release.yaml` key goes in `lib/src/config.dart`, in
  `schema/release.schema.json` and in `example/release.yaml`. A test keeps the
  first two in step.
- The Gradle templates come from `lib/src/commands/init.dart`. After changing
  a snippet, run `dart run tool/write_templates.dart`.
- Never print, log or pass a signing password on a command line.
- Prose is in Australian English. Commands, flags and third-party names stay as
  they are.
- Keep pull requests focused, and describe what you tested.

## Releasing frk (maintainers)

1. Make sure `main` is green.
2. Set the new version in `pubspec.yaml` and in `packageVersion` in
   `lib/src/links.dart` (a test checks they match).
3. In `CHANGELOG.md`, replace `Unreleased` in `## [X.Y.Z] - Unreleased` with
   the release date (`YYYY-MM-DD`).
4. Run `dart pub publish --dry-run`. It must report 0 warnings.
5. Commit, tag `vX.Y.Z` and push the tag.
   - If automated publishing is enabled on pub.dev,
     `.github/workflows/publish.yml` publishes the tag.
   - Otherwise run `dart pub publish`.
6. Create a GitHub release from the tag with that version's changelog
   section.

### macOS binary

frk is pure Dart, so it also ships as a standalone macOS binary that needs no
Dart SDK. `tool/release-macos-binary.sh` builds, signs and notarises it:

```sh
tool/release-macos-binary.sh --dry-run   # build, sign and check; nothing sent to Apple
tool/release-macos-binary.sh             # also notarise and check Gatekeeper
```

It writes `build/macos-binary/frk-<version>-macos-<arch>.zip` and a `.sha256`
file next to it. The binary is built for the Mac's own CPU (arm64 or x64).

You need:

- a **Developer ID Application** certificate in the login keychain. Pass
  `--identity` (or set `FRK_SIGN_IDENTITY`) when more than one matches;
- a notarytool keychain profile, made once with
  `xcrun notarytool store-credentials <profile>`. The default is
  `repasscloud-notary`; pass `--notary-profile` (or set `FRK_NOTARY_PROFILE`)
  for another. The script never reads or prints the credentials.

The steps, if you need to run them by hand:

```sh
dart compile exe bin/frk.dart -o frk
codesign --force --timestamp --options runtime \
  --entitlements tool/macos/frk.entitlements \
  --sign "Developer ID Application" frk
codesign --verify --strict --verbose=2 frk
./frk --version
ditto -c -k --keepParent frk frk-macos-arm64.zip
xcrun notarytool submit frk-macos-arm64.zip --keychain-profile repasscloud-notary --wait
spctl --assess --type install --verbose=4 frk   # source=Notarized Developer ID
```

Notes:

- `tool/macos/frk.entitlements` grants only
  `com.apple.security.cs.allow-unsigned-executable-memory`. Notarisation
  requires the hardened runtime, and under it the Dart AOT runtime is killed
  at launch (exit 137) without this entitlement. `allow-jit` is not enough.
- A bare binary or zip can't be stapled, so Gatekeeper checks the
  notarisation online the first time a quarantined copy runs. Homebrew doesn't
  quarantine what it installs.
- `spctl --type execute` rejects any command-line tool as "not an app"; assess
  it with `--type install`.
