# Where frk keeps things

Setting up a computer step by step: [macOS](setup/macos.md),
[Linux](setup/linux.md), [Windows](setup/windows.md).

frk keeps every signing key, certificate and credential it uses in one place:
the **frk store**. The layout is the same on every machine and for every app,
so a new computer, a new teammate or a CI job sets things up the same way.

Nothing in the store belongs in a repository. `release.yaml` names the app;
it never holds paths to secrets or the secrets themselves.

## The store

| OS | Default location |
| --- | --- |
| macOS, Linux | `~/.config/frk/` (or `$XDG_CONFIG_HOME/frk/` when that is set) |
| Windows | `%APPDATA%\frk\` |

`FRK_HOME` moves it anywhere, which is useful for CI and tests.

```
~/.config/frk/                              700
  store.yaml                                600  schema_version of this layout
  apps/<app>/android/upload.p12             600  the upload key (frk keys init android)
  apps/<app>/android/upload-certificate.pem 600  its public certificate
  apps/<app>/android/signing.env            600  keystore path, alias, passwords or references
  apps/<app>/apple/                         700  app provisioning profiles
  teams/<team>/apple/                       700  team certificates and App Store Connect settings
  teams/<team>/google/                      700  Google Play service-account JSON
```

`<app>` is `android.secrets` in `release.yaml`, which defaults to `app`.
`<team>` is a name you choose; for Apple, use your team ID.

Bring existing files in with `frk keys import` (the originals stay where they
are):

```sh
frk keys import apple --team ABCDE12345 ~/.apple-keys/*.p12 ~/.apple-keys/*.cer ~/.apple-keys/*.provisionprofile
frk keys import google --team my-company ~/Downloads/play-service-account.json
frk keys status       # owner, fingerprint and expiry of everything in the store
```

`frk publish google` reads the service-account key from `teams/<team>/google/`,
where `<team>` is `android.play.team` in `release.yaml`
([publishing.md](publishing.md#google-play)).

App Store Connect API keys (`AuthKey_<id>.p8`) stay in
`~/.appstoreconnect/private_keys/`, where Apple's own tools look for them.
`teams/<team>/apple/asc.yaml` holds only the key and issuer IDs, which aren't
secret ([publishing.md](publishing.md#app-store-connect)).
`frk doctor` warns when a team certificate or profile expires within 30 days.

Folders are 700 and files 600, so only your user can open them. `frk doctor`
checks this and `frk doctor --fix` corrects it.

## Passwords and tokens

A password can be written in `signing.env`, as frk 0.2 did, but it doesn't have
to be. A **secret reference** points to a secret store instead:

```
ANDROID_KEYSTORE=~/.config/frk/apps/my-app/android/upload.p12
ANDROID_KEY_ALIAS=upload
ANDROID_STORE_PASSWORD_REF=keychain:frk:my-app:android-password
ANDROID_KEY_PASSWORD_REF=keychain:frk:my-app:android-password
```

| Reference | Secret store | Works on |
| --- | --- | --- |
| `keychain:<name>` | The login keychain (a generic password with service `<name>` and account = your user; `<name>@<account>` picks another account) | macOS |
| `secret-service:<name>` | GNOME Keyring or KWallet, via `secret-tool` (attributes `application=frk`, `service=<name>`, `account=<user>`; `<name>@<account>` picks another account) | Linux desktops |
| `wincred:<name>` | Windows Credential Manager. Planned for 0.5.0 ([#75](https://github.com/repasscloud/flutter-release-kit/issues/75)) | Windows |
| `env:<VARIABLE>` | An environment variable | everywhere, mainly CI |
| `file:<path>` | The content of a private (600) file | everywhere |

Save and check secrets with [`frk secrets`](commands.md#frk-secrets):

```sh
frk secrets set keychain:frk:my-app:android-password    # asks twice, shows nothing
frk secrets exists keychain:frk:my-app:android-password # exit 0 when stored
frk secrets list                                        # what this app uses, and whether it's there
```

### If you already keep secrets in your shell setup

Shell helpers that store secrets with
`security add-generic-password -a "$USER" -s <name> ...` keep working, and frk
reads the same items: `keychain:<name>`. Nothing needs to move. Exports of
secrets in `~/.zshrc` or `~/.bashrc` work too, as `env:` references, but they
put the values in every program's environment. The keychain or Secret Service
is safer.

## On CI

A CI job has no keychain. Give frk environment variables instead:

```sh
frk secrets ci-env     # prints the variable names this app needs (never values)
```

For Android signing these are `FRK_ANDROID_KEYSTORE` (a path the job writes the
keystore to, outside the checkout), `FRK_ANDROID_STORE_PASSWORD`,
`FRK_ANDROID_KEY_ALIAS` and `FRK_ANDROID_KEY_PASSWORD`. A laptop and a CI job
use the same names. See [ci.md](ci.md).

## Setups made by frk 0.2

frk 0.2 kept settings in `~/.config/flutter-release/<app>/android-signing.env`
(moved by `FRK_CONFIG_HOME`) and keys in `~/.android-keys/<app>/`. These keep
working: when the store has no settings for an app, frk reads the old file,
and prints a one-line reminder.

To move to the store, run:

```sh
frk migrate --dry-run   # what would be copied
frk migrate             # copy, after asking (--yes to skip the question)
```

For each app, `frk migrate` copies the keystore (and `upload-certificate.pem`
next to it) into `apps/<app>/android/`, checks every copy by SHA-256, writes
`signing.env` with the new keystore path (every other line, including comments
and secret references, stays as it was), and then checks that the copied key
opens and has the same certificate. Only then does frk use the store. If any
check fails, frk keeps using the old settings.

Nothing is moved or deleted. Each old folder gets a `MIGRATED.txt` saying
where its settings went. A rerun skips apps already in the store, and finishes
one that was interrupted. When you no longer need the old folders,
`frk migrate --cleanup` deletes them. It never deletes a keystore, and it keeps
any folder that still holds a file the settings use (a keystore or a `file:`
password): delete the originals yourself once your backup is confirmed.

Upgrading frk never changes your files by itself, and no installer is
needed: the old location keeps working until you run `frk migrate`.

## Backing up

The store is only on this computer. For each app, keep one password-manager
entry with:

- the keystore (`upload.p12` or `.jks`) and `upload-certificate.pem`, as
  attachments;
- the keystore password, key alias and key password;
- the SHA-256 fingerprint `frk doctor` prints.

Secrets kept in the keychain or Secret Service aren't in the store folder, so
they must be in the password manager too. Then check the backup restores (guide
part 2.4).
