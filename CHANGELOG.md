# Changelog

All notable changes to this package are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/).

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
