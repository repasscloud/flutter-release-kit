# flutter-release-kit (`frk`)

One local tool to build, deploy and release every Flutter app the same way.

- **Quick builds and device deploys:**
  - `frk build`, `frk build --deploy <device>` and `frk run`;
  - they boot simulators and emulators for you;
  - the build number goes up automatically.
- **Releases** with `frk release vX.Y.Z <targets|--all>`:
  1. refuses a version that isn't higher than the last `vX.Y.Z` tag;
  2. runs analyze and test;
  3. commits the version;
  4. builds and **verifies the signature**;
  5. writes `dist/vX.Y.Z/` with checksums;
  6. tags the commit.

  It never pushes or uploads.
- **One key per app, kept outside every repository:**
  - keys in `~/.android-keys/<app>/`;
  - settings in `~/.config/flutter-release/<app>/`;
  - folders mode 700 and files 600, checked by `frk doctor`.

```sh
dart pub global activate --source path ~/Developer/flutter-release-kit
export PATH="$PATH:$HOME/.pub-cache/bin"   # add to ~/.zshrc
frk --help
```

- **Read [docs/RELEASING.md](docs/RELEASING.md)**: the full guide, from setting
  up a machine to a Google Play upload.
- `templates/` holds:
  - `release.yaml`;
  - the Gradle signing snippet;
  - an example signing settings file.

Status:

- android, web and linux releases are supported;
- ios, macos and windows support quick builds and deploys only, with release
  signing still to come (RELEASING.md part 9).

Development: `dart analyze && dart test`.
