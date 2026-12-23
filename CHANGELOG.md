# Changelog

All notable changes to this package are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/).

## [0.4.0] - Unreleased

### Added

- `frk release --no-bump` keeps the build number in `pubspec.yaml`, for example
  to give Android the build number the App Store already has. When the
  committed version is already the one being released, frk makes no commit and
  tags the current one; if the build then fails, it leaves your commits alone.

## [0.3.0] - 2026-12-22

### Added

- `frk doctor` checks that the machine can build the app's targets:
  - on macOS, for iOS and macOS apps: Xcode (not only the Command Line Tools)
    is selected, its licence is accepted and its first launch is done;
  - for iOS apps: the iOS SDK can be found and the iOS platform that matches
    it is installed;
  - CocoaPods runs, when the app has an `ios/Podfile` or `macos/Podfile`;
  - for Android apps: the Android SDK licence is accepted (a warning, as
    Flutter may be set to use another SDK).

  Each problem names the command that fixes it. `frk doctor` does not run the
  fixes, which need `sudo` or a licence agreement.

- The frk store: one place for signing material and credentials, the same on
  every machine. It is at `~/.config/frk/` (`$XDG_CONFIG_HOME/frk`;
  `%APPDATA%\frk` on Windows; `FRK_HOME` moves it), with a `store.yaml`
  recording its layout version. `frk keys init android` now puts new keys in
  `apps/<app>/android/`. See `doc/storage.md`.
- `frk secrets set|exists|delete|list|ci-env` stores and checks secrets in the
  macOS keychain, the Linux Secret Service (`secret-tool`), environment
  variables or private files, without printing them or putting them on a
  command line. Keychain items made with `security add-generic-password -a
  "$USER" -s <name>` work as they are. Secret Service items are tagged
  `application=frk` (items saved without it still work), and a Secret Service
  that is missing or locked (SSH, CI, a container) is reported as such, with
  the `file:` or `env:` fallback, rather than as a missing secret. That
  includes a locked keyring whose unlock prompt can't be shown, where
  `secret-tool` itself fails without a message. `tool/secret-service-check.sh`
  checks the backend against a real Secret Service in a Docker container. `frk doctor`
  shows which secret store is active. The Windows Credential Manager is
  planned for 0.5.0 (#75).
- `frk migrate` copies frk 0.2 settings and keystores into the store, checks
  every copy (SHA-256, then the key opens with the same certificate) and only
  then switches to it. Nothing is moved or deleted; `frk migrate --cleanup`
  removes migrated old settings folders but never a keystore.
- `frk keys status` lists every keystore, certificate, provisioning profile,
  `.p12` and service-account key in the store with its owner, fingerprint and
  expiry. `frk keys import apple|google --team <id>` copies existing files into
  the store (the originals stay; `.p8` keys stay where Apple's tools look).
- `frk doctor` checks the frk store: layout version, private permissions for
  every file (`--fix` corrects them), team certificates and profiles expired
  or expiring within 30 days, and frk 0.2 settings not yet migrated.
- Setup guides for macOS, Linux and Windows (`doc/setup/`), with the same
  steps on each: install, toolchain, secret store, Android upload key, Apple
  certificates (macOS), Play service account, checks, a new machine, coming
  from frk 0.2, and CI. `frk doctor` links the guide for this OS when it finds
  a problem.
- `frk publish google auth validate` signs in with a Google Play service
  account and checks it can read the app, changing nothing (it reads the
  production releases and opens no edit). The access token stays in memory
  and is renewed a minute before it expires. The key comes from
  `--credentials`, `FRK_PLAY_SERVICE_ACCOUNT` or the new `android.play.team`
  setting (the frk store's `teams/<team>/google/`). Errors explain revoked
  keys, clock problems, a disabled API, missing Play Console access and
  unknown apps. Setup guide: `doc/publishing.md`.
- `frk publish google upload` sends a release's app bundle to a Google Play
  track after `frk verify` passes. It supports `--dry-run` (a read-only plan that opens no edit),
  staged rollouts (`--rollout`), drafts and release notes. The bundle's SHA-256
  and version code are checked against what Google received before
  committing, and any failure discards the edit. Production needs the
  application ID typed, or `--confirm-production`; `--yes` alone is not
  enough. Changes already in review are never cancelled unless
  `--cancel-in-review` is given. The bundle goes up in resumable 8 MiB pieces
  (a failed piece resumes from what Google received), an expired edit is
  reopened once, a dropped commit is checked on the track, and running the
  same upload again is safe: a version already on the track is reported, not
  sent twice. Each run keeps a record without secrets in
  `dist/vX.Y.Z/publish/`.
- `frk publish google promote --from <track> --to <track>` moves a tested
  release between tracks, fully, as a staged rollout or as a draft, keeping
  its release notes. `frk publish google rollout` raises, halts, resumes or
  completes a staged rollout. Both support `--dry-run`, and production needs
  the application ID confirmed. After committing, frk reads the track back
  and reports any difference from what it sent (also after a dropped
  connection), and re-running either is safe: what is already done is
  reported as "Nothing to change".
- `frk publish google listing pull | diff | apply` keeps Google Play listing
  text (titles, descriptions, video, contact details, default language) in
  `store/`. `pull` writes only local files and keeps local edits unless
  `--force`. `diff` changes nothing. Both read through a temporary edit
  (Google has no other way to read listings), which they say plainly,
  because a new edit cancels one this account has open elsewhere. `apply` sends only the changes, checks
  Google's length limits first, never removes a field or language left out
  locally, and is confirmed like a production change. `pull` also writes
  each language's newest release notes to `release_notes.txt`, which `upload`
  sends when `--release-notes` isn't given, and records what Google Play had
  in `store/google/.last-pull.json`. With that, a value changed in Play
  Console since the pull is kept rather than undone, and one edited on both
  sides is refused unless `apply --force`. Fields frk doesn't manage are
  reported and kept.
- `frk publish apple auth validate` checks an App Store Connect API key,
  read-only. It signs an ES256 token in memory (never printed) and lists the
  app by `ios.app_store.bundle_id` (or `macos.app_store`). Key IDs come from
  `APP_STORE_CONNECT_KEY_ID` / `APP_STORE_CONNECT_ISSUER_ID`, or from the frk
  store's `teams/<team>/apple/asc.yaml`. The `.p8` stays in
  `~/.appstoreconnect/private_keys/` and must be private (600). It gives
  specific advice for the common mistakes: the Team ID used as the issuer ID,
  half the variables set, or a missing key. It reuses the signed token until a
  minute before it expires, follows App Store Connect's next-page links (to
  Apple's own address only) to find the exact bundle ID, retries rate limits
  and says when the network, not the key, is the problem. This prepares for
  uploads and submissions in 0.4.0.
- `frk publish google check` reports, offline, what is still needed to
  release on Google Play: blocking local inputs, and the Play Console tasks the
  official API can't do (content rating, data safety, ads, target audience and
  more). It reads your own record of those tasks from
  `store/google/answers.yaml`, and marks records made against an older
  capability matrix as stale. frk never answers declarations. The versioned
  matrix, linked to Google's API reference, is `doc/play-capabilities.md`.
  For each task it gives the official API method (if any) and whether it can
  read or write, the scope, when the task applies and where it is in Play
  Console. `check --json` reports the same fields. Each recorded answer shows
  whether it is attested by you or validated locally (a privacy policy URL in
  `value`); no task can be API-confirmed today. An explicit `false`, an
  unknown setting or an `answers.yaml` from a newer frk is refused, never
  guessed at.
- `frk publish google tracks` shows the releases on each Google Play track
  (name, version codes, and state such as in review or published), read-only
  and without opening an edit.
- Android signing settings can name their passwords as secret references
  (`ANDROID_STORE_PASSWORD_REF`, `ANDROID_KEY_PASSWORD_REF`).
- On CI, `FRK_ANDROID_KEYSTORE`, `FRK_ANDROID_STORE_PASSWORD`,
  `FRK_ANDROID_KEY_ALIAS` and `FRK_ANDROID_KEY_PASSWORD` can replace the
  settings file.
- frk for Apple silicon Macs as a standalone binary that needs no Dart SDK:
  `brew install repasscloud/tap/frk`. `tool/release-macos-binary.sh` builds it
  from frk's own source and writes `dist/frk-<version>-aarch64-apple-darwin/`:
  the binary, a tarball (`frk-<version>-aarch64-apple-darwin.tar.gz`, which
  the Homebrew formula installs) and a laid-out DMG, Developer ID signed with
  the hardened runtime, notarised (the DMG stapled) and checked with
  Gatekeeper, plus `SHA256SUMS`. `--dry-run` sends nothing to Apple. It refuses
  to run on an Intel Mac; Intel Macs install frk with `dart pub global
  activate`. See "macOS binary" in `CONTRIBUTING.md`.
- Standalone Linux binaries (x86_64 and aarch64), attached to each GitHub
  release with the macOS tarball and DMG and a `SHA256SUMS`.
- Releases are automated: pushing a `vX.Y.Z` tag on `main` runs
  `.github/workflows/release.yml`. It checks the tag against `pubspec.yaml`
  and the CHANGELOG, tests, and builds the signed, notarised macOS binary and
  the Linux binaries. It then creates the GitHub release, publishes to
  pub.dev, and updates the Homebrew formula on the tap's `dev` branch. A
  failed build publishes nothing, and started by hand the workflow is a
  rehearsal. Setup: "Release automation" in `CONTRIBUTING.md`.

### Changed

- New dependencies: `http` and `pointycastle`, for the store APIs that
  `frk publish` uses (HTTPS with bounded retries, and JWT signing in Dart).
  Error messages from those APIs are redacted, so tokens and keys never reach
  the output.
- Setups made by frk 0.2 keep working: when the store has no settings for an
  app, frk reads `~/.config/flutter-release/<app>/android-signing.env` as
  before, with a one-line reminder to run `frk migrate`.
- frk's release principle now covers publishing. `frk build` and `frk release`
  stay offline and never contact a store. Uploading to a store becomes a
  separate, explicit `frk publish <provider>` step, with `--dry-run` for every
  write and a second confirmation for production. frk still never pushes git,
  needs no frk account and sends no telemetry. README, CONTRIBUTING and the
  architecture and CI guides are updated to match.

## [0.2.0] - 2026-12-13

Every 0.1.0 command and flag still works the same way.

### Added

- `frk install vX.Y.Z[+N] <device>` installs the exact release bundle on an
  Android device through bundletool, signed with the upload key. It refuses a
  downgrade unless `--force` is given. `--apk` installs the release APK with
  adb, and `--launch` starts the app afterwards. Passwords reach bundletool
  only through private temporary files, never on a command line.
- `frk verify [vX.Y.Z]` re-checks a release folder before you upload it:
  - checksums;
  - files missing from `SHA256SUMS`;
  - the manifest;
  - the Android signer and application ID.
- `dist/vX.Y.Z/release-manifest.json` is a machine-readable record of each
  release (schema version 1). It holds no secrets, host names or absolute
  paths.
- `frk release patch|minor|major <targets>` picks the next version after the
  last tag.
- `frk release --abort` safely undoes a release that was interrupted before it
  could clean up.
- `frk changelog vX.Y.Z` prints one version's notes.
- `frk completion bash|zsh|fish|powershell` prints a shell completion script.
- `--help` on every command, `frk help <command>`, and "did you mean"
  suggestions for mistyped commands.
- Global options: `-C/--directory <path>` and `--[no-]color`. Colour is off
  when output is not a terminal or `NO_COLOR` is set.
- `--json` for `frk version`, `frk devices` and `frk doctor`.
- `--no-tree-shake-icons` for `frk build`, `frk release` and `frk run`, for
  apps that build icon names at run time (#1).
- `frk init --dry-run` prints the `release.yaml` it would write.
  Generated files point editors at the new JSON Schema,
  `schema/release.schema.json`, for completion and validation.
- Groovy `android/app/build.gradle` support: `frk init --gradle` prints a Groovy
  snippet for those apps, and `frk doctor` checks for it.
- `frk doctor` warns when the upload certificate expires within 180 days, and
  fails once it has expired.
- frk uses the project's FVM-pinned Flutter (`.fvmrc`) when there is one, or
  the `FRK_FLUTTER` environment variable when set.

### Changed

- `frk release` names the untracked files that will be built but are not part
  of the release commit.
- Documented exit codes:
  - 0 success;
  - 1 failure;
  - 2 usage error;
  - 70 internal error;
  - 127 required tool not found;
  - 130 interrupted.
- On Windows, frk runs tools directly instead of through `cmd.exe`, except for
  `.bat` and `.cmd` scripts. It refuses arguments that `cmd.exe` would
  misread.
- keytool output is read in English, whatever the system language.

### Documentation

- A new README, plus new reference pages:
  - `doc/commands.md`: every option, the JSON shapes and the exit codes;
  - `doc/configuration.md`;
  - `doc/ci.md`;
  - `doc/architecture.md`;
  - `doc/branding.md`.
- The guide covers `frk verify`, `frk install`, `--abort`, Groovy build files
  and missing icons.
- Added `CONTRIBUTING.md` and `SECURITY.md`.
- Links in the guide work on pub.dev.
- The published package no longer includes the logo images.

### Fixed

- A missing tool (such as `flutter`, `zip` or a `pre` command) printed a stack
  trace. It is now a clear error with exit code 127.
- `frk <command> --help` was rejected as an unknown option.
- Pressing Ctrl-C (or a SIGTERM) during a release left the version commit
  behind. frk now undoes it before exiting. A second `frk release` while one is
  running is refused.
- `frk doctor` reported a missing signing snippet for apps that use a Groovy
  `build.gradle`.
- `frk install`: Ctrl-C while bundletool runs still deletes the temporary
  password files (exit 130).
- `frk verify` fails when the release folder holds another release's files,
  even if their checksums agree.
- When a pre-commit hook refused the release commit, `pubspec.yaml` was left
  changed and staged, so the next attempt failed its clean-tree check. frk now
  puts the file and the index back as they were.

## [0.1.0] - 2026-11-30

First public release.

### Added

- `frk init` creates `release.yaml` from the app (its name, platform folders,
  Android application ID and changelog style), adds `/dist/` to `.gitignore`,
  and prints the Gradle signing snippet with `--gradle`.
- `frk doctor [--fix]` checks:
  - the tools;
  - `release.yaml` and the pubspec version;
  - that the Gradle snippet is installed;
  - that the signing key opens and matches its pinned fingerprint;
  - folder (700) and file (600) permissions for keys and settings.
- `frk keys init android` creates a per-app PKCS12 upload key and its private
  settings file. It never overwrites a key.
- `frk devices` lists connected devices, launchable Android emulators and
  shut-down iOS simulators.
- `frk run [device]` boots or starts the device if needed, then runs with hot
  reload.
- `frk build <targets|all>` and `frk build --deploy <device>` are quick
  debug-signed builds. They raise the build number without committing it.
- `frk release vX.Y.Z <targets|--all>`:
  1. requires a clean release branch;
  2. fetches tags and rejects any version not higher than the last `vX.Y.Z`;
  3. optionally requires a CHANGELOG section;
  4. opens the signing key before building;
  5. runs analyze and test;
  6. commits the version;
  7. builds and verifies each Android artifact: not debug-signed, signer
     matches the key, application ID matches;
  8. writes `dist/vX.Y.Z/` with `SHA256SUMS` and a release record;
  9. tags the commit.

  Any failure undoes the commit, and frk never pushes.
- Release targets: android (aab and apk), web (zip) and linux (tar.gz).
  ios, macos and windows support quick builds and deploys; release signing for
  them is planned.
