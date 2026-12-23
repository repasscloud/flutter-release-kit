# Command reference

Every command prints its own help with `frk <command> --help` (or
`frk help <command>`). This page collects them in one place. For the reasons
behind each step, read the [guide](RELEASING.md).

Run frk anywhere inside an app repository that has a `release.yaml`; frk finds
it in the current folder or a parent.

- [Global options](#global-options)
- [Targets](#targets)
- [Exit codes](#exit-codes)
- Set up: [init](#frk-init) · [doctor](#frk-doctor) · [keys init](#frk-keys-init-android) ·
  [version](#frk-version) · [completion](#frk-completion)
- Develop: [devices](#frk-devices) · [run](#frk-run) · [build](#frk-build)
- Release: [release](#frk-release) · [verify](#frk-verify) · [install](#frk-install) ·
  [changelog](#frk-changelog)
- [JSON output](#json-output)
- [Environment variables](#environment-variables)

## Global options

| Option | Meaning |
| --- | --- |
| `-h`, `--help` | Print help. Works after any command: `frk release --help`. |
| `--version` | Print the frk version. |
| `-C`, `--directory <path>` | Run as if frk was started in `<path>`. |
| `--[no-]color` | Colour the output. On by default when the output is a terminal. `NO_COLOR` (any value) turns it off. |

## Targets

`android`, `ios`, `macos`, `windows`, `linux` and `web`. Give several as
`android web` or `android,web`.

## Exit codes

| Code | Meaning |
| --- | --- |
| 0 | Success. |
| 1 | The command failed. The message says why and what to do. |
| 2 | The command line was wrong (unknown command or option, missing argument). |
| 70 | An internal error: a bug in frk. Please report it. |
| 127 | A required tool (such as `flutter`, `adb` or `bundletool`) was not found. |
| 130 | Interrupted with Ctrl+C or SIGTERM. Any release in progress was undone. |

---

## frk init

```
frk init [--dry-run]
frk init --gradle [--[no-]groovy]
```

Creates `release.yaml` from the app. It reads the app's name, its platform
folders, its Android application ID and its changelog style. It also adds
`/dist/` to `.gitignore`. frk refuses to overwrite an existing `release.yaml`.

| Option | Meaning |
| --- | --- |
| `--dry-run` | Print the `release.yaml` that would be written, and change nothing. |
| `--gradle` | Print the Android signing snippet instead. |
| `--groovy` / `--no-groovy` | With `--gradle`: print the Groovy (`build.gradle`) or Kotlin (`build.gradle.kts`) snippet. Default: whichever the app uses. |

## frk doctor

```
frk doctor [--fix] [--json]
```

Checks:
- the tools;
- for Android: that the Android SDK licence is accepted (a warning, since
  Flutter may be set to use another SDK);
- on macOS, for iOS and macOS apps: that Xcode (not only the Command Line
  Tools) is selected, its licence is accepted and its first launch is done; for
  iOS, that the iOS SDK can be found and the iOS platform matching it is
  installed; and, when the app
  has an `ios/Podfile` or `macos/Podfile`, that CocoaPods runs. Each problem
  names the command that fixes it. frk never runs these fixes itself;
- `release.yaml` and the pubspec version;
- the Gradle snippet;
- the frk store: its layout version, that every file is private, team
  certificates and profiles that have expired or expire within 30 days, and
  frk 0.2 settings that `frk migrate` has not copied yet;
- that the signing key opens and matches `upload_cert_sha256`;
- how long the upload certificate is still valid;
- the permissions of key folders (700) and files (600);
- whether a release was interrupted.

It exits with 1 if anything needs fixing.

| Option | Meaning |
| --- | --- |
| `--fix` | Make secret folders 700 and files 600. |
| `--json` | Print the checks as JSON ([shape](#doctor---json)). |

## frk keys init android

```
frk keys init android [--dname "CN=..., O=..., C=AU"]
```

Creates a new upload key for this app in the frk store, at
`~/.config/frk/apps/<app>/android/upload.p12`. It also writes the private
settings file `~/.config/frk/apps/<app>/android/signing.env`. It never
overwrites a key, including one set up by frk 0.2 in
`~/.config/flutter-release/<app>/`. To use a key you already have, see guide
part 3.3. Where the store is: [storage.md](storage.md).

## frk keys status

```
frk keys status [--json]
```

Lists everything in the frk store: each app's Android keystore (opened with
its settings, so a wrong password shows up here), and each team's
certificates, provisioning profiles, `.p12` files and Google Play
service-account keys. For each it shows the owner, SHA-256 fingerprint, expiry
date and the app or team it belongs to. Status is `ok`, `expiring` (within 30
days), `expired`, `problem` or `unknown` (a `.p12` is password-protected, and a
profile can only be read on macOS). It exits 1 when anything is expired or has
a problem. It never shows a private key or password.

## frk keys import

```
frk keys import apple --team <id> <file>... [--dry-run] [--yes]
frk keys import google --team <id> <service-account.json> [--dry-run] [--yes]
```

Copies files you already have into the frk store: Apple certificates (`.p12`,
`.cer`, `.crt`, `.pem`) and provisioning profiles (`.mobileprovision`,
`.provisionprofile`) into `teams/<id>/apple/`, and a Google Play
service-account key into `teams/<id>/google/`. Use your Apple team ID as `<id>`.
Each copy is private (600) and checked by SHA-256; the originals are not moved
or deleted, and a different file already in the store is never overwritten. It
asks first unless you pass `--yes`.

App Store Connect API keys (`.p8`) are refused: they stay in
`~/.appstoreconnect/private_keys/`, where Apple's tools look for them.

## frk secrets

```
frk secrets set <backend>:<name> [--stdin]
frk secrets exists <backend>:<name>
frk secrets delete <backend>:<name> [--yes]
frk secrets list [--json]
frk secrets ci-env [--json]
```

Stores and checks passwords and tokens in this computer's secret store. frk
never prints a secret and never takes one as a command-line argument.

A secret reference is `<backend>:<name>`:

| Backend | Where | Example |
| --- | --- | --- |
| `keychain` | macOS login keychain (generic password; account = your user, or `name@account`) | `keychain:frk:my-app:android-store-password` |
| `secret-service` | Linux Secret Service (GNOME Keyring, KWallet) via `secret-tool` | `secret-service:frk:my-app:android-store-password` |
| `wincred` | Windows Credential Manager. Planned for 0.5.0 ([#75](https://github.com/repasscloud/flutter-release-kit/issues/75)) | |
| `env` | An environment variable (read only), for CI | `env:FRK_ANDROID_STORE_PASSWORD` |
| `file` | The content of a private (600) file | `file:~/secrets/play-token.txt` |

- `set` asks for the value twice without echoing it, or reads it from standard
  input with `--stdin`. It replaces an older value.
- `exists` exits 0 when the secret is stored and 1 when not. A secret store
  frk can't read is an error, not "not stored": for example a session with no
  Secret Service, or a locked keyring whose item frk can see but not open.
- `delete` asks first, unless you pass `--yes`.
- `list` shows the secrets this app uses (from its signing settings) and
  whether each is available. It exits 1 when one is missing.
- `ci-env` prints the environment variable names a CI job sets instead of
  local settings, never values.

Keychain items made with `security add-generic-password -a "$USER" -s <name>`,
for example by your own shell helpers, work as they are.

## frk migrate

```
frk migrate [--dry-run] [--yes]
frk migrate --cleanup [--yes]
```

Copies Android signing settings made by frk 0.2
(`~/.config/flutter-release/<app>/android-signing.env`, moved by
`FRK_CONFIG_HOME`) and their keystores into the frk store. Every copy is
checked by SHA-256, and the copied key must open with the same certificate
before frk switches to it. Nothing is moved or deleted; each old folder gets a
`MIGRATED.txt`. It asks before copying unless you pass `--yes` (needed without
a terminal). `--dry-run` only shows the plan.

`--cleanup` deletes old settings folders that were migrated. It never deletes
a keystore, and keeps a folder that still holds a file the settings use. Details: [storage.md](storage.md#setups-made-by-frk-02).

## frk publish google auth validate

```
frk publish google auth validate [--credentials <key.json>] [--json]
```

Signs in to Google with the app's service account and checks it can read the
app in Google Play by reading its production releases. It opens no edit, so
nothing in Play Console changes and an edit open elsewhere is not disturbed. The key comes from
`--credentials`, then `FRK_PLAY_SERVICE_ACCOUNT`, then `android.play` in
`release.yaml` (the frk store's `teams/<team>/google/`). Failures say what to
fix: a revoked key or wrong clock, the API not enabled, missing Play Console
access (Google Cloud IAM roles don't grant it), or an app Play doesn't know.
Exits 1 when a check fails. Setup: [publishing.md](publishing.md#google-play).

## frk publish google tracks

```
frk publish google tracks [--track <custom-track>]... [--credentials <key.json>] [--json]
```

Shows the releases on internal, alpha, beta and production, plus any custom
track named with `--track`. For each release it gives the name, version codes
and state: draft, not sent for review, in review, approved (not published),
rejected, or published (including staged and halted rollouts). It opens no
edit, so it can't disturb an upload in progress. For the same reason it
can't show rollout percentages, which Google reports only inside an edit.
Credentials work as for `auth validate`.

## frk publish google upload

```
frk publish google upload [vX.Y.Z] [--track internal] [--rollout <percent>] [--draft]
    [--release-notes <file>] [--language en-US] [--changes-not-sent-for-review]
    [--credentials <key.json>] [--dry-run] [--yes] [--confirm-production <application-id>]
```

Uploads the release's app bundle (`dist/vX.Y.Z/*.aab`, default: the newest
release tag) to a Google Play track. In order:

1. `frk verify` must pass (checksums, signature, application ID); a release
   that fails is never sent.
2. A real run refuses straight away if it can't be confirmed (no terminal,
   and no `--yes` or `--confirm-production`).
3. The tracks are read without opening an edit (a new edit would invalidate
   one open elsewhere). If the version code is already on the target track,
   an earlier run got there: frk says so and exits 0, sending nothing. On any
   other track it is refused (bump the build number). `--dry-run` stops here
   and shows the plan: the track, the release and what is on the track now.
4. frk opens an edit and reads the tracks in it, and the plan lists which
   existing releases are kept or replaced.
5. Confirmation: `--yes`, or a y/N question. **The production track needs
   more**: type the application ID, or pass `--confirm-production
   <application-id>` (on CI). `--yes` alone never changes production. This
   includes form-factor production tracks such as `wear:production`. A track
   that doesn't exist in Play Console is refused before anything is uploaded;
   create custom tracks there.
6. The bundle is uploaded with Google's resumable protocol, in 8 MiB pieces.
   After a failed piece, frk asks Google how much arrived and carries on from
   there (up to five times) rather than starting again. If the SHA-256 or
   version code Google reports differs from the release record, the edit is
   discarded.
7. The track is updated and the edit committed. A completed release replaces
   the track's releases. A staged rollout (`--rollout 10` for 10%) or a draft
   (`--draft`) keeps the completed release users already have.

If anything fails before the commit, the edit is discarded and nothing in Play
Console changes. If the edit expired or was replaced on the way (another
upload, or Play Console, opened its own), frk opens a new one once and carries
on without asking again, unless the track changed in the meantime. If the
connection drops while committing, frk reads the track to see whether the
commit went through, and says which.

Each real run keeps a record in `dist/vX.Y.Z/publish/google-play-upload-<time>.json`:
the track, version code, SHA-256 and each step reached (uploading, uploaded,
committing, committed, or failed/interrupted with the reason). It holds no
tokens, keys, host names or absolute paths, and `frk verify` ignores it. A
later run reads it to explain what happened to an interrupted upload, and
running the same command again is always safe. `--release-notes` takes a text file of up to 500 characters in
`--language`. Use `--changes-not-sent-for-review` only when Play Console says
changes can't be sent for review automatically.

If other changes to the app are already in review, Google's default is to
cancel that review and resubmit everything. frk asks Google to refuse
instead, and says so; `--cancel-in-review` allows the cancellation.

## frk publish google promote

```
frk publish google promote --from <track> --to <track> [--rollout <percent>] [--draft]
    [--credentials <key.json>] [--dry-run] [--yes] [--confirm-production <application-id>]
```

Copies the newest completed release on `--from` (version codes, name and
release notes) to `--to`, without uploading again: for example, internal to
production once testing is done. A full release replaces the target track's
releases. `--rollout` (staged) or `--draft` keeps its completed release. A
version code already on the target is refused. `--dry-run` opens no edit and
shows both tracks as they are now. Confirmation and `--cancel-in-review` work
as for `upload`, so production needs the application ID.

## frk publish google rollout

```
frk publish google rollout [track] (--percent <n> | --halt | --resume | --complete)
    [--credentials <key.json>] [--dry-run] [--yes] [--confirm-production <application-id>]
```

Changes the staged rollout on a track (default `production`):

- `--percent` raises it; a rollout can't be reduced, so halt it instead.
- `--halt` stops it reaching new users. A rollout limited to certain
  countries must be halted in Play Console, because Google allows the country
  limit only while a rollout is in progress.
- `--resume` restarts a halted rollout.
- `--complete` releases it to everyone, replacing the previous completed
  release. Any country limit is removed, and the plan says so.

`--dry-run` opens no edit: it shows what is on the track now, and a real run
shows the exact change before asking. Production needs the application ID.
`--cancel-in-review` works as for `upload`.

### After a promote or rollout commit

frk reads the track back through a short, uncommitted edit (rollout fractions
are only visible in an edit; this run's own edit has already replaced any
other) and compares it with what it sent: version codes, status and fraction.

- If it matches: `✓ The <track> track is updated.`
- If it differs, frk says how and exits 1. It doesn't change the track again,
  so check Play Console first.
- If the connection drops while committing, the same read says what
  happened: confirmed, or "the commit did not go through" when the track is
  exactly as it was. If it matches neither, frk shows the differences and
  exits 1, so check Play Console.

Running the same command again is always safe. A promote whose release is
already on the target, a halt of a halted rollout, a resume of one in
progress, or the same `--percent` says "Nothing to change" and exits 0
without committing anything.

## frk publish google listing

```
frk publish google listing pull  [--dry-run] [--force]
frk publish google listing diff  [--json]
frk publish google listing apply [--dry-run] [--force] [--confirm-production <application-id>]
```

Store listing text kept in the repository under `store/`
([publishing.md](publishing.md#store-listing)):

- `pull` copies Google Play's titles, short and full descriptions, video
  links, default language and contact details into `store/`, plus the newest
  release's notes per language (`release_notes.txt`, used by `upload`). It
  writes only local files: a local file that differs is kept, and listed,
  unless `--force`. It also records what Google Play had in
  `store/google/.last-pull.json`, and lists fields frk doesn't manage.
- `diff` compares `store/` with Google Play and changes nothing. A value
  changed in Play Console since the last pull is marked `!`: stale if
  `store/` still has the old value, a conflict if it was edited too.
- Google offers no way to read listings except inside an edit. So `pull` and
  `diff` open a temporary edit and discard it, and they say so: a new edit
  cancels any other edit open for the same service account, such as an upload
  running elsewhere.
- `apply` sends only the changes in one edit, after checking Google's length
  limits. A field or language that `store/` leaves out is kept as it is in
  Google Play, never deleted. A new language needs a title. A stale value is
  left alone and a conflict is refused, unless `--force`. Listings are public,
  so `apply` is confirmed like a production change.

## frk publish google check

```
frk publish google check [--credentials <key.json>] [--json]
```

Shows what is still needed to release on Google Play, offline: it reads only
local files and contacts nothing.

- **Inputs**: the service-account key, a release with an app bundle, and a
  valid `store/` if there is one. A missing input is blocking.
- **Play Console tasks** that the official API can't do or confirm: privacy
  policy, app access, ads, content rating, target audience, data safety, and
  so on. Each one is outstanding until you record it in
  `store/google/answers.yaml` as `done` or `not_applicable`. A record made
  against an older capability matrix is stale.

frk never answers a declaration, and never reports a release as fully handled
while tasks are outstanding. Exits 1 if anything is blocking or outstanding.
The full list, with links to Google's reference, is in
[play-capabilities.md](play-capabilities.md).

## frk publish apple auth validate

```
frk publish apple auth validate [--team <name>] [--json]
```

Checks that the App Store Connect API key works. It signs a 20-minute ES256
token in memory and lists apps with it, filtered to `app_store.bundle_id` when
that is set. When both `ios:` and `macos:` have an `app_store` section, each
app is checked. Read-only.

The key IDs come from `APP_STORE_CONNECT_KEY_ID` and
`APP_STORE_CONNECT_ISSUER_ID` (and optionally `APP_STORE_CONNECT_KEY_PATH`).
Otherwise they come from the frk store's `teams/<team>/apple/asc.yaml`, where
the team is `--team` or `ios.app_store.team` in `release.yaml`. The `.p8` key
stays in `~/.appstoreconnect/private_keys/`. Setup is in
[publishing.md](publishing.md#app-store-connect). Exits 1 if any check fails.

## frk version

```
frk version [--json]
```

Shows the pubspec version, the last release tag, the next build number and the
next patch, minor and major versions.

## frk completion

```
frk completion <bash|zsh|fish|powershell>
```

Prints a completion script for commands, options, targets and shells. Install
it once:

```sh
# bash (~/.bashrc)
eval "$(frk completion bash)"
# zsh (~/.zshrc, after compinit)
eval "$(frk completion zsh)"
# fish
frk completion fish > ~/.config/fish/completions/frk.fish
```

```powershell
# PowerShell ($PROFILE)
frk completion powershell | Out-String | Invoke-Expression
```

## frk devices

```
frk devices [--json]
```

Lists connected devices, Android emulators you can start and iOS simulators
you can boot (on macOS).

## frk run

```
frk run [device] [--release|--profile] [--prod] [-- flutter run arguments]
```

Runs the app with hot reload. If the named emulator or simulator isn't running,
frk starts it first. Without a device, it lists them. Arguments after `--` go
to `flutter run` unchanged.

| Option | Meaning |
| --- | --- |
| `--release` | Release mode (not on iOS simulators). |
| `--profile` | Profile mode. |
| `--prod` | Use the release flavour, entrypoint and arguments instead of `dev:`. |

## frk build

```
frk build <targets|all> [options]
frk build --deploy <device> [options]
```

A quick build for testing. Android builds are signed with the debug key. Before
building, frk raises the build number in `pubspec.yaml`, but doesn't commit it.

| Option | Meaning |
| --- | --- |
| `--deploy <device>` | Build, install and launch on this device. |
| `--debug` | Debug mode (default: release mode, debug-signed). |
| `--prod` | Use the release flavour, entrypoint and arguments instead of `dev:`. |
| `--no-bump` | Keep the build number. |
| `--no-tree-shake-icons` | Keep icon fonts whole (guide 8.9). Not with `--deploy`. |

## frk release

```
frk release <vX.Y.Z|patch|minor|major> <targets|--all> [options]
frk release --abort [--dry-run]
```

A signed release. In order, frk:

1. checks the branch is clean and fetches tags;
2. checks the version is higher than the last tag, and that CHANGELOG.md has a
   section for it (when required);
3. opens the signing key;
4. runs analyze and test;
5. commits the version;
6. builds and verifies each artefact;
7. writes `dist/vX.Y.Z/`, with `SHA256SUMS`, `release-record.txt` and
   `release-manifest.json`;
8. tags the commit.

If anything fails, or you press Ctrl+C, frk undoes the commit it made. It never pushes.

`patch`, `minor` and `major` pick the next version after the last `vX.Y.Z` tag.

| Option | Meaning |
| --- | --- |
| `--all` | Every target in `release.yaml`. |
| `--dry-run` | Run every check; change nothing. |
| `--skip-checks` | Skip `flutter analyze` and `flutter test`. |
| `--skip-unavailable` | With `--all`, leave out targets this machine can't build. |
| `--offline` | Don't fetch tags first. |
| `--no-bump` | Keep the build number in `pubspec.yaml`. If the committed version is already the one released, no commit is made and the current commit is tagged. |
| `--abort` | Undo the version commit of a release that was killed before it could clean up. With `--dry-run`, only show what it would undo. |
| `--no-tree-shake-icons` | Keep icon fonts whole (guide 8.9). |

Only one release runs at a time in a repository. It holds an operating-system
lock on `.dart_tool/frk/release.lock`, which is dropped when the process ends,
even after a crash.

## frk verify

```
frk verify [vX.Y.Z]
```

Re-checks `dist/vX.Y.Z/` (default: the last release tag):
- every file matches `SHA256SUMS`;
- no file is missing from it;
- the manifest agrees;
- Android files aren't debug-signed;
- Android files are signed by the expected key: `upload_cert_sha256`, or else
  the signer recorded at release time;
- Android files have the right application ID.

It needs no signing passwords.

## frk install

```
frk install <vX.Y.Z[+N]|file.aab|file.apk> <device> [--apk] [--force] [--launch]
```

Installs a release from `dist/` on an Android device as an update, keeping the
app's data. An `.aab` goes through
[bundletool](https://github.com/google/bundletool), signed with the upload key,
the way Google Play installs it. It needs `bundletool` on `PATH` or
`BUNDLETOOL_JAR`.

| Option | Meaning |
| --- | --- |
| `--apk` | Install the release `.apk` (with adb) when both exist. |
| `--force` | Allow an older build than the one installed. |
| `--launch` | Start the app afterwards. |

## frk changelog

```
frk changelog [vX.Y.Z]
```

Prints that version's section of `CHANGELOG.md` (default: the pubspec version),
for store release notes or `gh release create --notes-file`.

---

## JSON output

`--json` output goes to stdout, and anything else frk prints goes to stderr, so
`frk doctor --json | jq` always gets valid JSON. Each shape has a
`schemaVersion`. Fields may be added within a version; a breaking change raises
it.

### version --json

```json
{
  "schemaVersion": 1,
  "app": "my-app",
  "version": "1.4.0",
  "build": 12,
  "lastRelease": "v1.3.2",
  "nextBuild": 13,
  "next": {"patch": "v1.3.3", "minor": "v1.4.0", "major": "v2.0.0"}
}
```

Before the first release, `lastRelease` and `next` are `null`.

### devices --json

```json
{
  "schemaVersion": 1,
  "devices": [{"id": "emulator-5554", "name": "sdk gphone64 arm64", "platform": "android-arm64", "emulator": true}],
  "emulators": [{"id": "Pixel_9", "name": "Pixel 9", "platform": "android"}],
  "simulators": [{"id": "6A1F…", "name": "iPhone 17", "runtime": "iOS 26.0"}]
}
```

### doctor --json

```json
{
  "schemaVersion": 1,
  "ok": false,
  "problems": 1,
  "app": "my-app",
  "root": "/path/to/my_app",
  "checks": [
    {"section": "Tools", "status": "ok", "message": "flutter: Flutter 3.38.0"},
    {"section": "Android signing", "status": "problem", "message": "android-signing.env can be read by other users (mode 644)"}
  ]
}
```

`status` is `ok`, `problem` or `note`. A note is a warning that doesn't fail
the check.

### release-manifest.json

Written to `dist/vX.Y.Z/` by every release:

```json
{
  "schemaVersion": 1,
  "tool": {"name": "frk", "version": "0.3.0"},
  "app": "my-app",
  "version": "1.4.0",
  "build": 13,
  "tag": "v1.4.0",
  "commit": "3f2c…",
  "createdAt": "2026-12-12T03:14:15.000Z",
  "host": {"os": "macOS"},
  "flutter": "Flutter 3.38.0 • channel stable • …",
  "targets": ["android", "web"],
  "artifacts": [
    {
      "file": "my-app-1.4.0+13.aab",
      "target": "android",
      "size": 21733120,
      "sha256": "9b1d…",
      "signer": {"subject": "CN=My Company, C=AU", "sha256": "AB:CD:…"},
      "applicationId": "com.example.myapp"
    }
  ]
}
```

`signer` and `applicationId` are present for Android files only. The manifest
holds no secrets, host names or absolute paths.

## Environment variables

| Variable | Used for |
| --- | --- |
| `FRK_FLUTTER` | The `flutter` executable to use. Otherwise frk uses the project's FVM SDK (`.fvmrc`), then `flutter` on `PATH`. |
| `FRK_HOME` | The frk store (default `~/.config/frk`, or `$XDG_CONFIG_HOME/frk`; `%APPDATA%\frk` on Windows). See [storage.md](storage.md). |
| `FRK_CONFIG_HOME` | The frk 0.2 settings folder, still read when the store has no settings for an app (default `~/.config/flutter-release`). |
| `FRK_PLAY_SERVICE_ACCOUNT` | Path of a Google Play service-account key, for `frk publish google` (before `android.play`). |
| `FRK_PLAY_API_URL` | Replaces the Android Publisher API address (for tests; only `https:` or a loopback address). |
| `FRK_ANDROID_KEYSTORE`, `FRK_ANDROID_STORE_PASSWORD`, `FRK_ANDROID_KEY_ALIAS`, `FRK_ANDROID_KEY_PASSWORD` | Android signing on CI, used when no settings file exists. `frk secrets ci-env` lists them. |
| `BUNDLETOOL_JAR` | bundletool's jar, for `frk install`, when `bundletool` isn't on `PATH`. |
| `ANDROID_HOME`, `ANDROID_SDK_ROOT` | The Android SDK (for `apksigner`). |
| `NO_COLOR` | Turns colour off. |

During a release build, frk passes the signing values to Gradle as `FRK_*`
variables. It removes them from every other build.
