# Setting up Windows for frk

The same steps for every developer and every app. Where frk keeps things is
described in [storage.md](../storage.md); this page is the checklist. iOS and
macOS apps can only be built on a Mac.

## 1. Install frk

```powershell
dart pub global activate flutter_release_kit
```

Add `%LOCALAPPDATA%\Pub\Cache\bin` to your user `PATH` (Settings → System →
About → Advanced system settings → Environment Variables), open a new
terminal, then run `frk --version`.

Upgrading frk is the same `activate` command. It never changes your keys or
settings; see [step 8](#8-coming-from-frk-02).

## 2. Toolchain

- Flutter (or [FVM](https://fvm.app)).
- A JDK 17+, for `keytool` (for example Eclipse Temurin, or the JDK that ships
  with Android Studio), on `PATH`.
- Android SDK build-tools and platform-tools; accept the licence with
  `flutter doctor --android-licenses`.
- For Windows desktop apps: Visual Studio with "Desktop development with C++".
- Git for Windows, with `user.name` and `user.email` set.

## 3. Where secrets go

The frk store is `%APPDATA%\frk\`. Like everything in your user profile it is
readable only by your account (and administrators); frk doesn't change
Windows permissions.

The Windows Credential Manager backend (`wincred:`) is planned for frk 0.5.0
([#75](https://github.com/repasscloud/flutter-release-kit/issues/75)). Until
it is, keep passwords in a private file inside the store and refer to it:

```powershell
frk secrets set file:$env:APPDATA\frk\secrets\my-app-android-password
```

or set them as environment variables for CI (`env:` references).

## 4. Android upload key (per app)

```powershell
cd my_app
frk init; frk init --gradle
frk keys init android              # key and settings in %APPDATA%\frk\apps\<app>\android\
```

For an existing key see guide part 3.3, or `frk migrate` for a frk 0.2 setup.

## 5. Google Play service account (per team)

For `frk publish google` ([publishing.md](../publishing.md#google-play)):

```powershell
frk keys import google --team <name> $HOME\Downloads\<service-account>.json
```

## 6. Check

```powershell
frk doctor
frk keys status
frk secrets list
```

## 7. A new machine

1. Steps 1 and 2.
2. Copy `%APPDATA%\frk\` across from your backup.
3. `frk doctor` in each app.

## 8. Coming from frk 0.2

```powershell
frk migrate --dry-run
frk migrate
```

## CI equivalent

Set the variables `frk secrets ci-env` prints, as CI secrets. See
[ci.md](../ci.md).
