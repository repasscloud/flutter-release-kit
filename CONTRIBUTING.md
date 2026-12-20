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

### Live tests

`test/live/` checks frk against the real store APIs with your own
credentials. Every live test is skipped unless its `FRK_LIVE_*` variable is
set, CI never sets them, and they only read unless the test's comment says
otherwise:

```sh
FRK_LIVE_ASC=1 FRK_LIVE_ASC_TEAM=acme FRK_LIVE_ASC_BUNDLE_ID=com.example.app \
  dart test test/live/app_store_live_test.dart

FRK_LIVE_PLAY=1 FRK_PLAY_SERVICE_ACCOUNT=~/key.json FRK_LIVE_PLAY_PACKAGE=com.example.app \
  dart test test/live/google_play_live_test.dart
```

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
Dart SDK. `tool/release-macos-binary.sh` builds frk from this checkout, signs
it, has Apple notarise it and checks Gatekeeper accepts it:

```sh
tool/release-macos-binary.sh --dry-run   # build and sign everything; nothing sent to Apple
tool/release-macos-binary.sh             # the release: also notarise, staple and check
```

It writes `dist/frk-<version>-aarch64-apple-darwin/`:

| File | What it is |
| --- | --- |
| `frk` | The binary: Developer ID signed, hardened runtime, notarised |
| `frk-<version>-aarch64-apple-darwin.tar.gz` | The same binary, alone at the top of the tarball (for Homebrew and downloads) |
| `frk-<version>-aarch64-apple-darwin.dmg` | A laid-out window (drag frk to `bin`, which links to `/usr/local/bin`); signed, notarised and stapled |
| `SHA256SUMS` | Checksums of the three |

The version comes from the new binary's own `frk --version` and must match
`pubspec.yaml`. frk's macOS binary is for Apple silicon only, so the script
runs on an Apple silicon Mac and refuses an Intel one (Dart can't
cross-compile for Intel Macs). Intel Macs install frk with `dart pub global
activate flutter_release_kit`.

You need, once per Mac:

- a **Developer ID Application** certificate in the login keychain. Pass
  `--identity` (or set `FRK_SIGN_IDENTITY`) when more than one matches;
- a notarytool keychain profile: `xcrun notarytool store-credentials <profile>`.
  The default is `repasscloud-notary`; pass `--notary-profile` (or set
  `FRK_NOTARY_PROFILE`) for another. The script never reads or prints the
  credentials;
- Python 3.11 or newer for the DMG tools (`tool/macos/dmg/requirements.txt`,
  pinned), which are installed into `build/dmg-venv` on first use. Apple's
  `/usr/bin/python3` is too old: `brew install python`, or point `FRK_PYTHON`
  at one. The script checks this before it builds anything.

What it does, in order: `dart compile exe`; `codesign --options runtime
--timestamp` with `tool/macos/frk.entitlements`; checks the signature and runs
the binary; packs it into a tarball; builds the DMG with dmgbuild (`tool/macos/dmg/`) and
signs it; `notarytool submit --wait`; `stapler staple`; `spctl` on the DMG and
on a quarantined copy of the binary from the tarball; mounts the DMG and runs frk from
it; writes `SHA256SUMS`.

Notes:

- `tool/macos/frk.entitlements` grants only
  `com.apple.security.cs.allow-unsigned-executable-memory`. Notarisation
  requires the hardened runtime, and under it the Dart AOT runtime is killed
  at launch (exit 137) without this entitlement. `allow-jit` is not enough.
- One notarisation covers all three files: Apple's ticket is for the binary's
  code hash, and the DMG holds the same binary as the tarball.
- Only the DMG can be stapled. Gatekeeper checks the binary from the tarball online
  the first time a quarantined copy runs. Homebrew doesn't quarantine what it
  installs.
- `spctl --type execute` rejects any command-line tool as "not an app"; assess
  it with `--type install`.
- Homebrew: the formula in [repasscloud/homebrew-tap](https://github.com/repasscloud/homebrew-tap)
  installs `frk` from the tarball attached to the GitHub release. After each
  release, update its `url` and `sha256` (from `SHA256SUMS`) in that repo.
- To change the DMG's look, edit `tool/macos/dmg/background.py` and
  `settings.py` together (icon positions must match), then check with
  `--dry-run`.
