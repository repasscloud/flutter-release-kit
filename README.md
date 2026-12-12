# Flutter Release Kit (`frk`)

[![pub package](https://img.shields.io/pub/v/flutter_release_kit.svg)](https://pub.dev/packages/flutter_release_kit)

`frk` is a command-line tool that builds, deploys and releases Flutter apps, the
same way in every app. It runs entirely on your own machine: no CI service, no
cloud account, and it never pushes or uploads for you.

```sh
frk devices                          # phones, emulators and simulators you can run on
frk run "iPhone 17"                  # boots the simulator, runs with hot reload
frk build --deploy "Pixel 9"         # quick build, install and launch on a device
frk release v1.4.0 android web       # checked, signed, verified, committed and tagged
```

## Why

Release steps tend to be different in every repository: a shell script here,
a `key.properties` file there, build numbers bumped by hand. Signing passwords
sometimes end up inside the project folder. `frk` gives every app the same
commands and the same rules:

- **Versions only go up.** `frk release vX.Y.Z` refuses any version that isn't
  higher than the last `vX.Y.Z` git tag, and it fetches tags first. The build
  number goes up by itself on every build and release, so a store never sees
  the same one twice.
- **Signing is verified, not assumed.**
  - The key is opened before the slow build starts.
  - Every Android `.aab` and `.apk` is rejected if it is debug-signed, signed
    by the wrong key, or built for the wrong application ID.
  - You can pin each app's certificate fingerprint in `release.yaml`.
- **Secrets stay out of repositories:**
  - one key per app, in `~/.android-keys/<app>/`;
  - its settings in `~/.config/flutter-release/<app>/android-signing.env`;
  - folders mode 700 and files 600. `frk doctor` checks this and `--fix`
    corrects it.
- **Releases are reproducible.**
  - Each release builds from its own commit and writes `dist/vX.Y.Z/` with a
    `SHA256SUMS` file and a release record (commit, signer, Flutter version).
  - If anything fails, frk undoes the version commit and creates no tag.
- **Devices are one command away.** frk lists, boots and launches Android
  emulators and iOS simulators by name.

## Install

```sh
dart pub global activate flutter_release_kit
```

Make sure `~/.pub-cache/bin` is on your `PATH`; Dart prints the exact line to
add. Then run `frk --help`.

You also need:

- Flutter;
- a JDK 17+ for `keytool`;
- Android SDK build-tools and platform-tools, for Android;
- Xcode, for iOS and macOS.

## Set up an app

```sh
cd my_app
frk init               # writes release.yaml from your app; adds /dist/ to .gitignore
frk init --gradle      # prints the snippet to paste into android/app/build.gradle.kts
frk keys init android  # creates this app's upload key (or register an existing key)
frk doctor             # every line should be ✓
```

`release.yaml` is committed and holds no secrets:

```yaml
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

## Commands

| Command | What it does |
|---|---|
| `frk init [--gradle]` | Create `release.yaml` for this app, or print the Gradle signing snippet |
| `frk doctor [--fix]` | Check tools, config, the signing key and file permissions |
| `frk keys init android` | Create a new per-app upload key and its private settings file |
| `frk devices` | List devices, emulators and simulators |
| `frk run [device]` | Run with hot reload, booting the device if needed |
| `frk build <targets\|all>` | Quick debug-signed build; the build number goes up (not committed) |
| `frk build --deploy <device>` | Quick build, install and launch |
| `frk version` | Current version, last release and next build number |
| `frk release vX.Y.Z <targets\|--all>` | Checks, version commit, signed build, verification, `dist/`, tag |

Release options:

- `--dry-run` checks everything and changes nothing;
- `--skip-checks` skips analyze and test;
- `--skip-unavailable` makes `--all` leave out targets this machine can't build;
- `--offline` skips fetching tags.

## What each target can do

| Target | Quick build / deploy | Release |
|---|---|---|
| android | ✓ | ✓ signed `.aab` (Google Play) and/or `.apk`, verified |
| web | ✓ | ✓ `.zip` of `build/web` |
| linux | ✓ (on Linux) | ✓ `.tar.gz` (on Linux) |
| ios | ✓ (on macOS) | planned |
| macos | ✓ (on macOS) | planned |
| windows | ✓ (on Windows) | planned |

Flutter can't cross-compile desktop or Apple targets. frk says so instead of
silently skipping a target.

## Documentation

The full guide, [doc/RELEASING.md](https://github.com/repasscloud/flutter-release-kit/blob/main/doc/RELEASING.md),
covers:

- version and build numbers;
- the debug, upload and app signing keys;
- machine setup and key backups;
- adding frk to an app;
- day-to-day device work;
- a release explained line by line;
- uploading to Google Play, step by step;
- troubleshooting.

## Contributing

Issues and pull requests are welcome at
https://github.com/repasscloud/flutter-release-kit. Run `dart analyze` and
`dart test` before sending changes.

## License

MIT. See [LICENSE](LICENSE).
