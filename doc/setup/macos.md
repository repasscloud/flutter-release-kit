# Setting up a Mac for frk

The same steps for every developer and every app. Where frk keeps things is
described in [storage.md](../storage.md); this page is the checklist.

## 1. Install frk

On Apple silicon, with Homebrew (a signed, notarised binary; no Dart SDK
needed):

```sh
brew install repasscloud/tap/frk
frk --version
```

Upgrade with `brew upgrade frk`. On an Intel Mac, or to run frk from Dart,
use pub instead:

```sh
dart pub global activate flutter_release_kit
echo 'export PATH="$PATH:$HOME/.pub-cache/bin"' >> ~/.zshrc   # once
source ~/.zshrc
frk --version
```

Upgrading that way is the same `activate` command. Either way, upgrading
never changes your keys or settings; see [step 9](#9-coming-from-frk-02).

## 2. Toolchain

- Flutter (or [FVM](https://fvm.app); frk uses the project's pinned SDK).
- A JDK 17+, for `keytool`: `brew install --cask temurin@17`, or the JDK that
  ships with Android Studio.
- Android SDK build-tools and platform-tools (Android Studio installs them).
  Accept the licence: `flutter doctor --android-licenses`.
- For iOS and macOS apps: Xcode from the App Store, then
  `sudo xcode-select -s /Applications/Xcode.app` and
  `sudo xcodebuild -runFirstLaunch`. CocoaPods when the app has a `Podfile`.
- Git, with `user.name` and `user.email` set.

`frk doctor` in an app folder checks all of this and prints the fix for
anything missing.

## 3. The secret store: the login keychain

frk keeps passwords and tokens in the login keychain. Nothing to install.

```sh
frk secrets set keychain:frk:my-app:android-password   # asks twice, shows nothing
frk secrets exists keychain:frk:my-app:android-password
```

Items you already saved with `security add-generic-password -a "$USER" -s <name>`
(for example through shell helpers in `~/.zshrc`) are read as they are:
`keychain:<name>`. You don't need the helpers for frk, and you don't need to
export secrets in `~/.zshrc`.

## 4. Android upload key (per app)

New app:

```sh
cd my_app
frk init && frk init --gradle      # release.yaml and the Gradle snippet
frk keys init android              # key and settings in ~/.config/frk/apps/<app>/android/
```

Existing key: see guide part 3.3, or `frk migrate` if it was set up by frk 0.2.
To keep the password out of `signing.env`, save it with `frk secrets set` and
use `ANDROID_STORE_PASSWORD_REF` / `ANDROID_KEY_PASSWORD_REF`
([storage.md](../storage.md#passwords-and-tokens)).

## 5. Apple certificates and profiles (per team)

Create certificates in Xcode or the Apple Developer site as usual; signing
uses the login keychain. Keep a copy of each in the frk store, so expiry dates
are tracked and a new Mac is set up the same way:

```sh
frk keys import apple --team <TEAM_ID> ~/Downloads/*.p12 ~/Downloads/*.cer ~/Downloads/*.provisionprofile
frk secrets set keychain:apple:<name>-p12      # each .p12 password, if you want it on this Mac
frk keys status
```

App Store Connect API keys (`AuthKey_<KEY_ID>.p8`) stay in
`~/.appstoreconnect/private_keys/` (folder 700, file 600), where Apple's tools
look for them. `frk publish apple auth validate` checks the key
([publishing.md](../publishing.md#app-store-connect)); uploads and submissions come in 0.4.0.

## 6. Google Play service account (per team)

`frk publish google` uses a service-account key ([publishing.md](../publishing.md#google-play)):

```sh
frk keys import google --team <name> ~/Downloads/<service-account>.json
```

## 7. Check

```sh
frk doctor          # in each app folder; --fix corrects permissions
frk keys status     # everything in the store, with expiry dates
frk secrets list    # the secrets this app uses, and whether they're stored
```

## 8. A new Mac

1. Steps 1 and 2.
2. Copy `~/.config/frk/` across from your backup (an encrypted disk or your
   password manager's attachments), and `~/.appstoreconnect/private_keys/`.
3. Save each keychain secret again with `frk secrets set` (from your password
   manager), and double-click each `.p12` to add it to the keychain.
4. `frk doctor --fix` in each app.

## 9. Coming from frk 0.2

Old settings in `~/.config/flutter-release/` keep working. Copy them into the
store when you're ready:

```sh
frk migrate --dry-run
frk migrate
```

## CI equivalent

A CI runner has no keychain: set the variables `frk secrets ci-env` prints, as
CI secrets. See [ci.md](../ci.md).
