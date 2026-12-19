# `release.yaml` reference

`release.yaml` sits at the root of the app repository, next to `pubspec.yaml`.
Commit it: it holds no secrets. `frk init` writes one from your app, and
[`example/release.yaml`](https://github.com/repasscloud/flutter-release-kit/blob/main/example/release.yaml)
has every setting with comments.

frk is strict on purpose: an unknown key, a wrong type or a section for a
target that isn't in `targets` is an error, not a silent no-op.

## Editor completion and validation

The first line that `frk init` writes connects editors that use the YAML
language server to the JSON Schema. These include VS Code with the Red Hat
YAML extension, IntelliJ, Neovim and Helix:

```yaml
# yaml-language-server: $schema=https://raw.githubusercontent.com/repasscloud/flutter-release-kit/main/schema/release.schema.json
```

For an existing file, add that line at the top.
[`schema/release.schema.json`](https://github.com/repasscloud/flutter-release-kit/blob/main/schema/release.schema.json)
is tested to allow exactly the keys frk accepts.

## Top level

| Key | Type | Default | Meaning |
| --- | --- | --- | --- |
| `app` | string, required | — | Short name: lower-case letters, digits and `-`. Used in artefact names (`dist/vX.Y.Z/<app>-X.Y.Z+N.aab`) and as the default secrets folder. |
| `branch` | string | `main` | Releases are only made from this branch. |
| `changelog` | `required` \| `optional` | `optional` | `required`: a release stops unless `CHANGELOG.md` has a `## [X.Y.Z]` section for it. |
| `checks` | list of `analyze`, `test` | `[analyze, test]` | Run before every release build. `[]` runs none. |
| `targets` | list, required | — | Every target the app ships: `android`, `ios`, `macos`, `windows`, `linux`, `web`. `--all` means these. |
| `android`, `ios`, `macos`, `windows`, `linux`, `web` | map | — | Release settings for that target (below). |
| `dev` | map | — | Settings for quick builds, deploys and `frk run` (below). |

## Target sections

Every target section (`android:`, `web:`, …) accepts:

| Key | Type | Meaning |
| --- | --- | --- |
| `flavor` | string | `--flavor` for release builds. |
| `entrypoint` | string | `-t`, when it isn't `lib/main.dart`. |
| `build_args` | list of strings | Extra `flutter build` arguments, such as `[--wasm]`, `[--dart-define=KEY=value]` or `[--no-tree-shake-icons]`. |
| `pre` | list of strings | A command and its arguments, run before building or running this target. It runs directly, not through a shell: `[dart, run, tool/fetch_assets.dart]`. |

`android:` is required when `android` is a target, and also accepts:

| Key | Type | Default | Meaning |
| --- | --- | --- | --- |
| `application_id` | string, required | — | Must match `applicationId` in `android/app/build.gradle(.kts)`. Every release artefact is checked against it. |
| `release_artifacts` | list of `aab`, `apk` | `[aab]` | `aab` for Google Play, `apk` for sideloading. Both are signed with the same key. |
| `secrets` | string | the `app` value | The app's folder in the frk store, `~/.config/frk/apps/<secrets>/` (and, for older setups, `~/.config/flutter-release/<secrets>/`). |
| `play` | mapping | — | Google Play publishing: `team` (required) names the frk store folder `teams/<team>/google/` that holds the service-account key; `service_account` picks the key's file name when that folder holds several. See [publishing.md](publishing.md#google-play). |
| `upload_cert_sha256` | string | — | SHA-256 fingerprint of the upload certificate. It is public, not a secret. `frk doctor` prints it. Once it is pinned, a wrong keystore is caught before the build. |

`ios:` and `macos:` also accept `app_store`, a mapping for App Store Connect:

| Key | Type | Meaning |
| --- | --- | --- |
| `team` | string | The frk store folder `teams/<team>/apple/`, whose `asc.yaml` holds the API key and issuer IDs. Not needed when the `APP_STORE_CONNECT_*` variables are set. |
| `bundle_id` | string | The app's bundle ID, such as `com.example.app`. `frk publish apple auth validate` checks the key can see it. |

See [publishing.md](publishing.md#app-store-connect).

## `dev:`

Quick builds (`frk build`), deploys (`frk build --deploy`) and `frk run` use
`dev.<target>` when present. Otherwise they use the release settings. `--prod`
forces the release settings.

| Key | Type | Meaning |
| --- | --- | --- |
| `flavor` | string | `--flavor` for quick builds and runs. |
| `entrypoint` | string | `-t` for quick builds and runs. |
| `args` | list of strings | Extra arguments for quick builds and runs. |
| `guard_component` | string, Android only | An activity, such as `.ReviewEntry`. frk refuses to install a quick build over an installed app that lacks it, which protects a phone running the real app. |

## Outside the repository

Per-app secrets never live in the repository. They are in the frk store
([storage.md](storage.md)), with folders 700 and files 600:

| Path | Holds |
| --- | --- |
| `~/.config/frk/apps/<app>/android/upload.p12` | The upload key made by `frk keys init android`. |
| `~/.config/frk/apps/<app>/android/signing.env` | Keystore path, alias, and passwords or references to them. |
| `~/.config/flutter-release/<app>/android-signing.env` | The frk 0.2 location, still read when the store has no settings for the app. |

In `signing.env`, `ANDROID_STORE_PASSWORD_REF` and `ANDROID_KEY_PASSWORD_REF`
can name a secret instead of holding the password, for example
`ANDROID_STORE_PASSWORD_REF=keychain:frk:my-app:android-store-password` (see
[`frk secrets`](commands.md#frk-secrets)).

[`templates/android-signing.env.example`](https://github.com/repasscloud/flutter-release-kit/blob/main/templates/android-signing.env.example)
shows the settings file format.
