# Setting up Linux for frk

The same steps for every developer and every app. Where frk keeps things is
described in [storage.md](../storage.md); this page is the checklist. iOS and
macOS apps can only be built on a Mac.

## 1. Install frk

```sh
dart pub global activate flutter_release_kit
echo 'export PATH="$PATH:$HOME/.pub-cache/bin"' >> ~/.bashrc   # or ~/.zshrc; once
source ~/.bashrc
frk --version
```

Upgrading frk is the same `activate` command. It never changes your keys or
settings; see [step 8](#8-coming-from-frk-02).

## 2. Toolchain

- Flutter (or [FVM](https://fvm.app)).
- A JDK 17+, for `keytool`: `sudo apt install openjdk-17-jdk` (Debian, Ubuntu)
  or `sudo dnf install java-17-openjdk-devel` (Fedora).
- Android SDK build-tools and platform-tools; accept the licence with
  `flutter doctor --android-licenses`.
- For Linux desktop apps: the packages `flutter doctor` lists (clang, cmake,
  ninja, GTK development files).
- Git, with `user.name` and `user.email` set.

## 3. The secret store: Secret Service

On a desktop session frk uses the Secret Service (GNOME Keyring or KWallet)
through `secret-tool`:

```sh
sudo apt install libsecret-tools        # Debian, Ubuntu
sudo dnf install libsecret              # Fedora
frk secrets set secret-service:frk:my-app:android-password
frk secrets exists secret-service:frk:my-app:android-password
```

Values go to `secret-tool` on its standard input, never on a command line.

On a server, over SSH or in a container there is usually no unlocked keyring.
Use `file:` references (a private 600 file) or `env:` references instead:

```sh
frk secrets set file:~/.config/frk/secrets/my-app-android-password
```

Testing of the Secret Service backend on real desktops is tracked in
[#74](https://github.com/repasscloud/flutter-release-kit/issues/74).

## 4. Android upload key (per app)

```sh
cd my_app
frk init && frk init --gradle
frk keys init android              # key and settings in ~/.config/frk/apps/<app>/android/
```

`~/.config/frk` follows `XDG_CONFIG_HOME` when it is set. For an existing key
see guide part 3.3, or `frk migrate` for a frk 0.2 setup.

## 5. Google Play service account (per team)

For `frk publish google` ([publishing.md](../publishing.md#google-play)):

```sh
frk keys import google --team <name> ~/Downloads/<service-account>.json
```

## 6. Check

```sh
frk doctor          # in each app folder; --fix corrects permissions
frk keys status
frk secrets list
```

## 7. A new machine

1. Steps 1 and 2.
2. Copy `~/.config/frk/` across from your backup.
3. Save each Secret Service secret again with `frk secrets set` (from your
   password manager).
4. `frk doctor --fix` in each app.

## 8. Coming from frk 0.2

```sh
frk migrate --dry-run
frk migrate
```

## CI equivalent

Set the variables `frk secrets ci-env` prints, as CI secrets. See
[ci.md](../ci.md).
