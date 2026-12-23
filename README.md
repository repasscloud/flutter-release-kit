<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/repasscloud/flutter-release-kit/main/assets/branding/frk-logo-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="https://raw.githubusercontent.com/repasscloud/flutter-release-kit/main/assets/branding/frk-logo.svg">
    <img alt="frk" src="https://raw.githubusercontent.com/repasscloud/flutter-release-kit/main/assets/branding/frk-tag.svg" height="96">
  </picture>
</p>

<h3 align="center">Predictable, verified releases for Flutter apps — from your own machine.</h3>

<p align="center">
  <a href="https://pub.dev/packages/flutter_release_kit"><img alt="pub package" src="https://img.shields.io/pub/v/flutter_release_kit.svg"></a>
  <a href="https://github.com/repasscloud/flutter-release-kit/actions/workflows/ci.yml"><img alt="CI" src="https://github.com/repasscloud/flutter-release-kit/actions/workflows/ci.yml/badge.svg"></a>
  <a href="https://github.com/repasscloud/flutter-release-kit/blob/main/LICENSE"><img alt="MIT licence" src="https://img.shields.io/badge/licence-MIT-blue.svg"></a>
  <a href="https://dart.dev"><img alt="Dart SDK" src="https://img.shields.io/badge/dart-%3E%3D3.6-0175C2.svg"></a>
</p>

<p align="center">
  <a href="#install">Install</a> ·
  <a href="#quick-start">Quick start</a> ·
  <a href="https://github.com/repasscloud/flutter-release-kit/blob/main/doc/commands.md">Commands</a> ·
  <a href="https://github.com/repasscloud/flutter-release-kit/blob/main/doc/RELEASING.md">Full guide</a> ·
  <a href="https://github.com/repasscloud/flutter-release-kit/blob/main/CHANGELOG.md">Changelog</a>
</p>

---

**frk** is a command-line tool that builds, deploys and releases Flutter apps,
the same way in every app. It runs on your own machine: no CI service, no cloud
account, no telemetry. Building and releasing are offline; getting a release
into a store is a separate step you ask for.

```console
$ frk release patch web
==> Checking the repository
Branch main, commit cb5077f68f25

==> Checking the version
Next patch version after v1.3.2: v1.3.3
Last release: v1.3.2
pubspec.yaml: 1.3.2+13  ->  1.3.3+14
CHANGELOG.md has a [1.3.3] section.

==> flutter analyze
==> flutter test
==> Committing version 1.3.3+14
==> Building web
$ flutter build web --release

==> Released my-app v1.3.3 (build 14)
  dist/v1.3.3/my-app-1.3.3+14-web.zip
  dist/v1.3.3/SHA256SUMS
  dist/v1.3.3/release-record.txt
  dist/v1.3.3/release-manifest.json

Nothing has been pushed. Next:
  1. Push the release commit and tag:
       git push origin main v1.3.3
  2. Publish dist/v1.3.3/my-app-1.3.3+14-web.zip to your web host.
```

For Android, frk also opens the signing key before building, and checks every
`.aab` and `.apk` for its signer and application ID before tagging.

## Why frk

| Without frk | With frk |
| --- | --- |
| A different release script, or none, in every repository | The same commands and rules in every app |
| Build numbers bumped by hand; Play rejects a reused one | Build numbers go up on every build; versions must beat the last tag |
| `key.properties` and passwords inside the project folder | One key per app, outside the repository, permissions checked |
| "Is this the upload key or the debug key?" | Every `.aab`/`.apk` is checked for signer and application ID before it's tagged |
| A failed build leaves a half-made version commit | Any failure, or Ctrl+C, undoes the commit; nothing is tagged |
| "Which commit was this build?" | `dist/vX.Y.Z/` with checksums, a release record and a JSON manifest |

## Install

On a Mac with Apple silicon, Homebrew installs a signed, notarised frk that
needs no Dart SDK:

```sh
brew install repasscloud/tap/frk
```

Each [GitHub release](https://github.com/repasscloud/flutter-release-kit/releases)
also has standalone binaries, with `SHA256SUMS`:
- a signed, notarised DMG for Apple silicon Macs;
- Linux tarballs for x86_64 and arm64 (glibc 2.35 or newer: Ubuntu 22.04,
  Debian 12, Fedora 36 and later).

For example, on Linux:

```sh
v=0.3.0 arch=x86_64        # or aarch64
curl -fsSLO "https://github.com/repasscloud/flutter-release-kit/releases/download/v$v/frk-$v-$arch-unknown-linux-gnu.tar.gz"
tar -xzf "frk-$v-$arch-unknown-linux-gnu.tar.gz" && install -D -m 755 frk ~/.local/bin/frk   # creates ~/.local/bin if needed
export PATH="$HOME/.local/bin:$PATH"   # if it isn't on PATH yet; add to ~/.bashrc to keep it
```

Anywhere else (Windows, Intel Macs), or to run frk from source, install it
with Dart:

```sh
dart pub global activate flutter_release_kit
```

Make sure `~/.pub-cache/bin` is on your `PATH` (Dart prints the line to add),
then run `frk --help`.

Step-by-step setup for a new computer, the same for every developer:
[macOS](https://github.com/repasscloud/flutter-release-kit/blob/main/doc/setup/macos.md) ·
[Linux](https://github.com/repasscloud/flutter-release-kit/blob/main/doc/setup/linux.md) ·
[Windows](https://github.com/repasscloud/flutter-release-kit/blob/main/doc/setup/windows.md).

You also need:
- Flutter;
- a JDK 17+ (for `keytool`);
- for Android: Android SDK build-tools and platform-tools;
- for iOS and macOS: Xcode.

`frk install` also needs [bundletool](https://github.com/google/bundletool).
frk uses the project's [FVM](https://fvm.app)-pinned Flutter when there is one.

## Quick start

```sh
cd my_app
frk init                    # writes release.yaml from your app; adds /dist/ to .gitignore
frk init --gradle           # the signing snippet for android/app/build.gradle(.kts)
frk keys init android       # this app's upload key (or register an existing one)
frk doctor                  # every line should be ✓

frk release v1.0.0 android --dry-run   # rehearse: every check, no changes
frk release v1.0.0 android             # the real thing
frk verify                             # re-check dist/v1.0.0 before uploading
git push origin main v1.0.0
```

Day to day:

```sh
frk devices                  # phones, emulators and simulators
frk run "iPhone 17"          # boots the simulator, runs with hot reload
frk build --deploy "Pixel 9" # quick build, install and launch
frk install v1.0.0 "Pixel 9" # install the exact release bundle, keeping app data
```

## How a release works

```mermaid
flowchart LR
  A[Clean branch,<br/>tags fetched] --> B[Version higher<br/>than last tag?]
  B --> C[Changelog<br/>section?]
  C --> D[Signing key<br/>opens?]
  D --> E[analyze<br/>+ test]
  E --> F[Commit<br/>version]
  F --> G[Build each<br/>target]
  G --> H[Verify signer<br/>+ application ID]
  H --> I[dist/vX.Y.Z<br/>checksums + manifest]
  I --> J[Tag vX.Y.Z]
  F -. failure or Ctrl+C .-> R[Undo commit,<br/>remove dist,<br/>no tag]
  G -.-> R
  H -.-> R
```

frk stops at the first problem, with a message that says what to do. Every step
before the commit changes nothing. The guide explains
[each step](https://github.com/repasscloud/flutter-release-kit/blob/main/doc/RELEASING.md#54-what-frk-does-step-by-step).

## Commands

| Command | What it does |
| --- | --- |
| `frk init` | Create `release.yaml` for this app (`--gradle`: print the signing snippet) |
| `frk doctor` | Check tools, config, the signing key, certificate expiry and permissions |
| `frk keys init android` | Create a per-app upload key and its private settings file |
| `frk keys status` / `frk keys import` | List every key, certificate and profile in the frk store with its expiry; copy existing files in |
| `frk secrets set\|exists\|delete\|list\|ci-env` | Store and check passwords in the keychain or Secret Service, never printing them |
| `frk migrate` | Copy frk 0.2 settings and keystores into the frk store, checking every copy |
| `frk devices` | List devices, emulators and simulators |
| `frk run [device]` | Run with hot reload, booting the device if needed |
| `frk build <targets\|all>` | Quick debug-signed build (`--deploy <device>`: install and launch) |
| `frk version` | Current version, last release, next build and next versions |
| `frk release <vX.Y.Z\|patch\|minor\|major> <targets\|--all>` | Checks, version commit, signed build, verification, `dist/`, tag |
| `frk release --abort` | Undo a release that was killed before it could clean up |
| `frk verify [vX.Y.Z]` | Re-check a release's checksums, manifest, signer and application ID |
| `frk install <vX.Y.Z> <device>` | Install a released Android build on a device |
| `frk changelog [vX.Y.Z]` | Print a version's release notes from `CHANGELOG.md` |
| `frk completion <shell>` | Shell completion for bash, zsh, fish and PowerShell |
| `frk publish google auth validate` | Check a Play service account can read the app, changing nothing |
| `frk publish google upload` | Send a verified release's `.aab` to a Play track (`--dry-run`, staged rollouts, release notes) |
| `frk publish google promote` / `rollout` | Move a release between tracks; raise, halt, resume or complete a staged rollout |
| `frk publish google listing pull\|diff\|apply` | Keep the Play store listing and release notes in `store/` |
| `frk publish google tracks` / `check` | What is on each track; what is still needed before Play accepts a release |
| `frk publish apple auth validate` | Check an App Store Connect API key, read-only |

Every command has `--help`. `--json` works for `version`, `devices`, `doctor`,
`keys status`, `secrets list` and `ci-env`, and the read-only `publish`
commands (`auth validate`, `tracks`, `listing diff`, `check`). `-C <path>` runs
frk in another folder. The
[command reference](https://github.com/repasscloud/flutter-release-kit/blob/main/doc/commands.md)
covers every option, the JSON shapes and the exit codes.

## Platform support

What each **target** produces:

| Target | Quick build / deploy | Release |
| --- | --- | --- |
| android | ✓ | ✓ signed `.aab` (Google Play) and/or `.apk`, verified |
| web | ✓ | ✓ `.zip` of `build/web` |
| linux | ✓ | ✓ `.tar.gz` |
| ios | ✓ | not yet ([#11](https://github.com/repasscloud/flutter-release-kit/issues/11)) |
| macos | ✓ | not yet ([#4](https://github.com/repasscloud/flutter-release-kit/issues/4)) |
| windows | ✓ | not yet ([#13](https://github.com/repasscloud/flutter-release-kit/issues/13)) |

Where frk **runs** (the host):

| Host | frk itself | Can build |
| --- | --- | --- |
| macOS | ✓ standalone binary (Apple silicon) | android, web, ios, macos |
| Linux | ✓ tested in CI; standalone binaries (x86_64, arm64) | android, web, linux |
| Windows | ✓ through `dart pub global activate`; release flow not yet tested end to end | android, web, windows |

Flutter can't cross-compile desktop or Apple targets. frk says so instead of
silently skipping a target.

## Configuration

`release.yaml` is committed and holds no secrets:

```yaml
# yaml-language-server: $schema=https://raw.githubusercontent.com/repasscloud/flutter-release-kit/main/schema/release.schema.json
app: my-app
branch: main
changelog: required          # needs "## [X.Y.Z] - date" in CHANGELOG.md
checks: [analyze, test]
targets: [android, ios, web]
android:
  application_id: com.example.myapp
  release_artifacts: [aab]   # add apk for sideloading
  upload_cert_sha256: AB:CD:...
```

The first line gives editors completion and validation. Every setting is in the
[configuration reference](https://github.com/repasscloud/flutter-release-kit/blob/main/doc/configuration.md).

## Signing and secrets

- **One key per app**, in the frk store at `~/.config/frk/apps/<app>/android/`,
  with its settings file next to it. Both are outside the repository, with
  folders 700 and files 600. `frk doctor --fix` corrects permissions.
  Passwords can stay in the macOS keychain or the Linux Secret Service
  ([`frk secrets`](https://github.com/repasscloud/flutter-release-kit/blob/main/doc/commands.md#frk-secrets)).
  Setups made with frk 0.2 keep working, and `frk migrate` copies them into the store.
- **Checked before and after the build.** frk opens the key before building,
  and pins its fingerprint if you set `upload_cert_sha256`. After the build,
  it rejects any artefact that is debug-signed, signed by another key or built
  for another application ID.
- **Never exposed.** Passwords reach keytool and Gradle through environment
  variables, and bundletool through private temporary files. They never
  appear on a command line, in the output or in a release record.
- **Never published by accident.** `frk build` and `frk release` never push,
  upload or contact any service except `git fetch --tags` (skip it with
  `--offline`). Store uploads only happen in an explicit `frk publish` command.

## Versioning rules

- A release version must be higher than the last `vX.Y.Z` tag. Tags are
  fetched first.
- `patch`, `minor` and `major` work it out for you.
- The build number (`+N`) goes up on every build and release, so a store never
  sees the same one twice. `--no-bump` keeps it.
- Releases are made only from the configured branch, with a clean tree.
- Prerelease versions (`v1.2.0-rc.1`) are not supported.

## More

- [Full guide](https://github.com/repasscloud/flutter-release-kit/blob/main/doc/RELEASING.md):
  concepts, machine setup, key backups, Google Play step by step,
  troubleshooting.
- [Using frk in CI](https://github.com/repasscloud/flutter-release-kit/blob/main/doc/ci.md).
- [Architecture](https://github.com/repasscloud/flutter-release-kit/blob/main/doc/architecture.md)
  and [contributing](https://github.com/repasscloud/flutter-release-kit/blob/main/CONTRIBUTING.md).
- [Security policy](https://github.com/repasscloud/flutter-release-kit/blob/main/SECURITY.md).

<details>
<summary><b>FAQ</b></summary>

**Does frk upload to Google Play or the App Store?** (see [publishing](https://github.com/repasscloud/flutter-release-kit/blob/main/doc/publishing.md))
Not from `frk build` or `frk release`: they produce verified, signed files and
never contact a store. Uploading is a separate, opt-in step, `frk publish
<provider>`. Google Play is supported from 0.3.0: upload, promote, staged
rollout, store listing text and release notes, and a readiness check. App
Store Connect uploads follow in 0.4.0. Every change can be previewed with
`--dry-run`, and frk asks again before touching production. Pushing the
release commit and tag stays yours to do.

**Can I use my existing upload key?**
Yes. Register it instead of running `frk keys init android`
([guide part 3.3](https://github.com/repasscloud/flutter-release-kit/blob/main/doc/RELEASING.md#33-create-the-key-or-register-an-existing-one)).

**My app builds icon names at run time and icons are missing.**
Use `--no-tree-shake-icons`, or `build_args: [--no-tree-shake-icons]` in
`release.yaml`
([guide 8.9](https://github.com/repasscloud/flutter-release-kit/blob/main/doc/RELEASING.md#89-icons-are-missing-or-this-application-cannot-tree-shake-icons-fonts)).

**I pressed Ctrl+C during a release.**
frk undoes the version commit before it exits. If it was killed outright,
`frk release --abort` cleans up.

**Is my Gradle file Kotlin or Groovy?**
Either works. `frk init --gradle` prints the right snippet.

</details>

## Contributing

Issues and pull requests are welcome. See
[CONTRIBUTING.md](https://github.com/repasscloud/flutter-release-kit/blob/main/CONTRIBUTING.md).

## Licence

MIT. See [LICENSE](https://github.com/repasscloud/flutter-release-kit/blob/main/LICENSE).

Flutter and Dart are trademarks of Google LLC. frk is not endorsed by or
affiliated with Google LLC.
