# Setting up Linux for frk

The same steps for every developer and every app. Where frk keeps things is
described in [storage.md](../storage.md); this page is the checklist. iOS and
macOS apps can only be built on a Mac.

## 1. Install frk

The standalone binary needs no Dart SDK. Pick `x86_64` or `aarch64`, and
check it against the release's `SHA256SUMS`:

```sh
v=0.3.0 arch=x86_64
curl -fsSLO "https://github.com/repasscloud/flutter-release-kit/releases/download/v$v/frk-$v-$arch-unknown-linux-gnu.tar.gz"
curl -fsSL "https://github.com/repasscloud/flutter-release-kit/releases/download/v$v/SHA256SUMS" | sha256sum --check --ignore-missing
tar -xzf "frk-$v-$arch-unknown-linux-gnu.tar.gz" && install -D -m 755 frk ~/.local/bin/frk   # creates ~/.local/bin if needed
export PATH="$HOME/.local/bin:$PATH"   # if it isn't on PATH yet; add to ~/.bashrc to keep it
frk --version
```

Or install it with Dart:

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
frk labels each item `frk: <name>` and stores it with the attributes
`application=frk`, `service=<name>` and `account=<your user>`, so you can
find it in Seahorse (Passwords and Keys) or KWalletManager. Reads match only
`service` and `account`, so items saved by frk 0.2 or by hand with
`secret-tool store --label=… service <name> account "$USER"` still work.

`frk doctor` shows which secret store is active. On a server, over SSH or in
a container there is usually no Secret Service, or the keyring is locked.
frk then says so, rather than reporting the secret as missing. Use `file:`
references (a private 600 file) or `env:` references instead:

```sh
frk secrets set file:~/.config/frk/secrets/my-app-android-password
```

### Checking it against a real Secret Service

CI tests the backend with a fake `secret-tool`. With Docker, you can check it
against the real thing (gnome-keyring and libsecret) from any computer,
macOS included:

```sh
tool/secret-service-check.sh
```

It builds frk from the committed source in a Linux container and checks:
- set, exists and delete;
- the stored attributes;
- that an item saved the old way is replaced;
- that a locked keyring and a session with no Secret Service are reported as
  such.

It uses only throwaway values and prints none of them.

### Checking it on a real desktop

What the container can't show is a desktop's unlock prompt and Seahorse. To
check a real GNOME or KDE session (logged in on the desktop, keyring
unlocked):

```sh
frk doctor | grep 'secret store'          # Secret Service via secret-tool
frk secrets set secret-service:frk:selftest        # type any value twice
frk secrets exists secret-service:frk:selftest     # "is stored", exit 0
# its attributes; grep drops the line secret-tool prints with the value:
secret-tool search application frk service frk:selftest | grep -v '^secret '
frk secrets delete secret-service:frk:selftest --yes
frk secrets exists secret-service:frk:selftest     # "is not stored", exit 1
```

Then lock the keyring (Seahorse: right-click Login → Lock), or open an SSH
session to the same machine, and run `frk secrets exists
secret-service:frk:selftest` again. frk should say the Secret Service could
not be used, and point to `file:` and `env:`, not that the secret isn't
stored. (A locked keyring may instead ask you to unlock it, which is also
fine.)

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
