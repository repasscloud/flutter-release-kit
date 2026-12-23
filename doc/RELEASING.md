# Building, deploying and releasing Flutter apps with `frk`

This guide covers everything from setting up a new machine to a release that's
live on Google Play. Every app uses the same commands, so what you learn on one
app applies to all of them.

- [Part 1 – Concepts you need](#part-1--concepts-you-need)
- [Part 2 – One-time setup on a computer](#part-2--one-time-setup-on-a-computer)
- [Part 3 – Adding frk to a Flutter app](#part-3--adding-frk-to-a-flutter-app)
- [Part 4 – Day to day: run, quick build, deploy](#part-4--day-to-day-run-quick-build-deploy)
- [Part 5 – Making a release](#part-5--making-a-release)
- [Part 6 – Uploading to Google Play](#part-6--uploading-to-google-play)
- [Part 7 – After the release](#part-7--after-the-release)
- [Part 8 – Troubleshooting](#part-8--troubleshooting)
- [Part 9 – Not set up yet: iOS, macOS, Windows, Linux machines](#part-9--not-set-up-yet)
- [Cheat sheet](#cheat-sheet)

---

## Part 1 – Concepts you need

### Version and build number

Every Flutter app has one line in `pubspec.yaml`:

```yaml
version: 1.4.0+27
#        ^^^^^ ^^
#        |     build number (Android "versionCode", iOS "CFBundleVersion")
#        version name (what users see: "1.4.0")
```

| | Version name `1.4.0` | Build number `27` |
| --- | --- | --- |
| Who sees it | Users, in the store and in Settings | Stores and the OS only |
| Who changes it | **You**, when you release: `frk release v1.4.0 ...` | **frk**, automatically. It goes up by 1 on every `frk build` and every `frk release` |
| Rule | Must be higher than the last release (frk enforces this) | Must never repeat or go down. Google Play rejects a build number it has already received, **even on a test track** |

- `vX.Y.Z` is the *release tag* format, e.g. `v1.4.0`. The `v` is part of the
  tag, not of the version, so `pubspec.yaml` says `1.4.0`.
- Choosing X.Y.Z (semantic versioning):
  - X (major) for big or breaking changes;
  - Y (minor) for new features;
  - Z (patch) for fixes only.
- frk compares versions as numbers, not text, so `v1.0.10` counts as higher
  than `v1.0.9`.

### Where the "last release" comes from

A release is a **git tag** `vX.Y.Z` on the commit that built it. When you run
`frk release`:

- It first runs `git fetch --tags`, so a release you made on another computer
  counts too.
- It takes the highest `vX.Y.Z` tag as the last release.
- If the app has no tags yet, the new version must be at least the version
  already in `pubspec.yaml`. This lets an app that has never been released ship
  its first version.

### The three Android keys

Android apps are signed. Three different keys are involved, and confusing them
is the most common release problem.

| Key | Where it lives | Used for |
| --- | --- | --- |
| **Debug key** | `~/.android/debug.keystore`, created automatically by the Android SDK | `flutter run`, `frk run`, `frk build`. Never for anything you give to users. frk refuses to release a debug-signed build |
| **Upload key** | `~/.config/frk/apps/<app>/android/upload.p12` (yours) | `frk release` signs the `.aab` with it, which proves to Google the upload came from you |
| **App signing key** | Held by Google (Play App Signing) | Google re-signs your app with it before sending it to phones |

- **Play App Signing** is what lets Google keep the real signing key. You
  choose it once, when you create the app in Play Console (part 6).
  - Losing the **upload key** is recoverable: Google can reset it in a few days.
  - Losing the **app signing key** would mean you can never update the app. With
    Play App Signing, Google holds that key, so you can't lose it.
- **Apps that are also sideloaded** (for example an APK on GitHub Releases): users
  can only install an update over an existing app if both are signed with the
  *same* key. Such apps upload their own key to Google ("Use a different key"
  in Play Console). The Play build and the GitHub APK then match. For these
  apps, the upload key *is* the app signing key, so **it must
  never be lost**.

### One key per app

Every app gets its own key:

- If one key leaks, only that app is affected.
- You can transfer or sell an app on its own.
- Existing apps can't change their app signing key, so there is nothing to
  gain by sharing one.

Every app uses the same layout, in the frk store ([storage.md](storage.md)):

```
~/.config/frk/                           mode 700  (only you can open it)
  apps/<app>/android/upload.p12          mode 600  (only you can read it)
  apps/<app>/android/upload-certificate.pem
                                         mode 600  (public certificate; Google asks for it on a key reset)
  apps/<app>/android/signing.env         mode 600  (path, alias, and passwords or references)
```

Setups made by frk 0.2 (`~/.android-keys/<app>/` and
`~/.config/flutter-release/<app>/android-signing.env`) keep working; frk reads
them when the store has no settings for the app.

- Nothing secret is ever inside a repository. `frk` reads
  `signing.env` and passes the values **only** to the Gradle process
  that signs the build. They are never written to disk elsewhere or printed.
- Mode `700` means only your user can open the folder, and `600` means only
  your user can read the file.
- Run `frk doctor` to check all of this, and `frk doctor --fix` to correct the
  permissions.

### Which computer can build what

Flutter can't cross-compile desktop or Apple apps:

| Target | Can be built on |
| --- | --- |
| android | macOS, Windows, Linux |
| web | macOS, Windows, Linux |
| ios, macos | macOS only (needs Xcode) |
| windows | Windows only |
| linux | Linux only (a Linux VM or a spare Linux box works) |

So on your Mac, `frk release vX.Y.Z --all` can't include windows or linux.

- frk stops and tells you which targets this machine can't build. It never
  skips a target silently.
- Add `--skip-unavailable` to release everything this machine can build. See
  part 9 for doing the rest from another machine.

### Quick build compared with release

| | `frk build` / `frk run` | `frk release` |
| --- | --- | --- |
| Purpose | Testing on your own devices | Store or public builds |
| Signing | Debug key | Your upload or release key, verified |
| Build number | Goes up (left uncommitted) | Goes up (committed) |
| Checks | None, for speed | `flutter analyze` and `flutter test` |
| Git | Not touched | Release commit plus tag `vX.Y.Z` (**never pushed**) |
| Output | Flutter's normal `build/` folder | `dist/vX.Y.Z/` with checksums and a release record |

---

## Part 2 – One-time setup on a computer

Do this once per computer.

The short, per-OS checklists are in [setup/macos.md](setup/macos.md),
[setup/linux.md](setup/linux.md) and [setup/windows.md](setup/windows.md);
this part explains each step in detail.

### 2.1 Install the tools

1. **Flutter.** Follow https://docs.flutter.dev/get-started/install. Then
   check it:
   ```sh
   flutter doctor
   ```
2. **A JDK (17 or newer).** This provides `keytool`. Android Studio ships one.
   To use it on macOS:
   ```sh
   export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
   export PATH="$JAVA_HOME/bin:$PATH"
   ```
   Check it with `keytool -help`.
3. **Android SDK build-tools and platform-tools.** In Android Studio, open
   Settings → Languages & Frameworks → Android SDK → SDK Tools, and tick:
   - Android SDK Build-Tools
   - Android SDK Platform-Tools
   - Android SDK Command-line Tools

   These provide `apksigner`, `adb` and `apkanalyzer`.
4. **macOS only: Xcode** from the App Store. Then run:
   ```sh
   sudo xcode-select --switch /Applications/Xcode.app/Contents/Developer
   sudo xcodebuild -license
   sudo xcodebuild -runFirstLaunch
   xcodebuild -downloadPlatform iOS   # for iOS apps
   ```
   If the app has an `ios/Podfile` or `macos/Podfile`, also install CocoaPods
   (`brew install cocoapods`). An app that uses only Swift Package Manager does
   not need it. For Android, accept the SDK licence with
   `flutter doctor --android-licenses`. `frk doctor` (section 3.4) checks all
   of this from the app folder and prints the command for anything missing.
5. **Git**, with your name and email set:
   ```sh
   git config --global user.name "..."
   git config --global user.email "..."
   ```

### 2.2 Install frk

```sh
# 1. Install the `frk` command from pub.dev (run it again to update).
dart pub global activate flutter_release_kit

# 2. Put Dart's global bin folder on your PATH (once). For zsh:
echo 'export PATH="$PATH:$HOME/.pub-cache/bin"' >> ~/.zshrc
source ~/.zshrc
#    Bash: add the same line to ~/.bashrc. Windows: add
#    %LOCALAPPDATA%\Pub\Cache\bin to your user PATH.

# 3. Check it works.
frk --version
frk --help
```

Other ways to install:

```sh
# The latest code from GitHub:
dart pub global activate --source git https://github.com/repasscloud/flutter-release-kit.git

# A local clone you're editing (changes take effect immediately):
dart pub global activate --source path /path/to/flutter-release-kit
```

If `frk` prints `Resolving dependencies...` at the start (path installs only),
that's Dart checking the toolkit's packages. It's harmless.

### 2.3 Make the private folders

`frk keys init` and `frk doctor --fix` do this for you. To do it by hand:

```sh
mkdir -p ~/.config/frk
chmod 700 ~/.config/frk
```

### 2.4 Back up your keys, and check the backup works

For each app, keep these together in one password-manager entry:

- `~/.config/frk/apps/<app>/android/upload.p12` (or `.jks`), as an attachment;
- `upload-certificate.pem` from the same folder, as an attachment, if present;
- the keystore password, the key alias and the key password;
- the SHA-256 fingerprint that `frk doctor` prints.

Then **check the backup restores**:

1. Download the attachment to a temporary folder.
2. Run:
   ```sh
   keytool -list -v -keystore /path/to/downloaded/upload.p12
   ```
3. Type the saved password. You should see the alias, and a `SHA256:`
   fingerprint matching the one `frk doctor` prints.
4. Delete the temporary copy.

A backup you have never restored doesn't count as a backup.

### 2.5 Moving to a new computer

1. Repeat 2.1 and 2.2.
2. Copy `~/.config/frk/` across (and `~/.android-keys/` and
   `~/.config/flutter-release/` if you still use the frk 0.2 layout), for
   example from your password-manager backup or with an encrypted external
   disk. Secrets kept in the keychain or Secret Service come from your
   password manager: save them again with `frk secrets set`. If you copied a
   frk 0.2 layout, run `frk migrate` to move it into the store.
3. Run `frk doctor --fix` in each app. It sets the permissions and checks every
   key opens.

---

## Part 3 – Adding frk to a Flutter app

Do this once per app. The steps are the same for every app.

### 3.1 Create `release.yaml`

In the root of the app repository (next to `pubspec.yaml`), run:

```sh
frk init
```

It writes `release.yaml` from what's in the app:

| `release.yaml` setting | Where `frk init` gets it |
| --- | --- |
| `app:` | The pubspec name, with `_` turned into `-` |
| `targets:` | The platform folders that exist (`android/`, `ios/`, `macos/`, `windows/`, `linux/`, `web/`) |
| `android.application_id:` | `applicationId` in `android/app/build.gradle(.kts)` |
| `changelog:` | `required` if `CHANGELOG.md` already has `## [X.Y.Z]` sections, otherwise `optional` |

It also adds `/dist/` to `.gitignore`. It never overwrites an existing
`release.yaml`.

Open the file and check it:

- `app:` is a short lower-case name, such as `my-app`. It's used for artifact
  file names and the secrets folder name.
- `targets:` lists every platform this app ships. Remove any you don't
  release.
- `android.application_id:` must equal `applicationId` in
  `android/app/build.gradle.kts`.
- `android.release_artifacts:` is `[aab]` for Google Play only, or `[aab, apk]`
  if you also hand out APKs.
- `changelog:`
  - `required` means every release needs a `## [X.Y.Z] - YYYY-MM-DD` section
    in `CHANGELOG.md`;
  - `optional` means frk only reports whether one exists.

Then commit the file. It holds no secrets.

Every setting is described in the comments `frk init` writes (and in [`example/release.yaml`](https://github.com/repasscloud/flutter-release-kit/blob/main/example/release.yaml)). Two optional extras:

- **Flavors.** If the app has Android product flavors, set `android.flavor` to
  the one that ships, and `dev.android.flavor` to the one for testing.
- **`dev.android.guard_component`.** frk then refuses to install a test build
  over an installed app unless it has that activity. This protects a phone
  that runs the real app with real data.

### 3.2 Add the signing snippet to Gradle

1. Print the snippet:
   ```sh
   frk init --gradle
   ```
   The same text is in
   [`templates/android-signing.gradle.kts`](https://github.com/repasscloud/flutter-release-kit/blob/main/templates/android-signing.gradle.kts).
   frk prints the Groovy version instead when the app has
   `android/app/build.gradle` (older Flutter apps). It is also in
   [`templates/android-signing.gradle`](https://github.com/repasscloud/flutter-release-kit/blob/main/templates/android-signing.gradle).
   The steps below name the Kotlin lines; the Groovy snippet has the same
   three parts.
2. Open `android/app/build.gradle.kts` (or `build.gradle`) and apply the
   snippet's three parts:
   1. Two lines **above** `android {`: `frkReleaseSigning` and
      `frkSigningValue`.
   2. A `signingConfigs { if (frkReleaseSigning) { create("release") ... } }`
      block **inside** the existing `android { }` block. Don't add a second
      `android { }` block: Gradle applies both, and the last one wins.
   3. `signingConfig = signingConfigs.getByName(if (frkReleaseSigning) "release" else "debug")`.
      Put it on `buildTypes.release`, or, if the app uses flavors, on the
      flavor that ships.
3. Remove any old signing code, such as `key.properties` loading or other
   environment variables.
4. Check that ordinary builds still work and still use the debug key:
   ```sh
   flutter build apk --release
   ```
5. Commit the Gradle change.

### 3.3 Create the key, or register an existing one

**A brand new app** (it has never been uploaded to Play):

```sh
frk keys init android
```

It asks for certificate details (your business name, city, state, country) and
a password of 12+ characters, typed twice and never shown. Then it:

1. Creates `~/.config/frk/apps/<app>/android/upload.p12`: a PKCS12 file
   holding a 4096-bit RSA key valid for about 27 years, with alias `upload`.
2. Exports `upload-certificate.pem` next to it.
3. Writes `signing.env` next to it.
4. Sets the folders to 700 and the files to 600.
5. Prints the SHA-256 fingerprint.

frk never overwrites an existing key. Immediately afterwards:

- Back up the key and password (2.4).
- Paste the fingerprint into `release.yaml`:
  ```yaml
  android:
    upload_cert_sha256: AB:CD:...
  ```

**An app that already has a key:**

1. Create the settings file. `umask 077` makes the new file private from the
   start:
   ```sh
   mkdir -p ~/.config/frk/apps/<app>/android
   umask 077
   cat > ~/.config/frk/apps/<app>/android/signing.env <<'EOF'
   ANDROID_KEYSTORE=/Users/you/.config/frk/apps/<app>/android/upload.p12
   ANDROID_STORE_PASSWORD=...
   ANDROID_KEY_ALIAS=...
   ANDROID_KEY_PASSWORD=...
   EOF
   ```
   For a PKCS12 file (`.p12`), the store password and the key password are the
   same.
2. Run `frk doctor --fix`.
3. Delete any old copy of these values that's inside the repository, such as
   `android/key.properties`. `frk doctor` warns while one exists.

To keep the passwords out of the file, store them with
`frk secrets set keychain:frk:<app>:android-password` (or `secret-service:` on
Linux) and write `ANDROID_STORE_PASSWORD_REF=keychain:frk:<app>:android-password`
and `ANDROID_KEY_PASSWORD_REF=...` instead of the two password lines.

The format of `signing.env`:

- one `KEY=value` per line;
- no quotes;
- the value is everything after the first `=`, so passwords may contain spaces,
  `=` and `#`;
- `ANDROID_KEYSTORE` must be an absolute path or start with `~/`, and must be
  outside the repository.

### 3.4 Run the doctor

```sh
frk doctor          # report
frk doctor --fix    # also fix file permissions
```

Every line should be ✓:

- **Tools:** flutter, git, keytool, apksigner, adb, and xcrun on a Mac.
- **The app:** `release.yaml` is valid, the pubspec version, and the last
  release tag.
- **Signing:**
  - the Gradle snippet is present;
  - the settings file and keystore are mode 600 and their folders 700;
  - the key opens with the stored password;
  - the fingerprint matches `upload_cert_sha256`.

### 3.5 Make sure `dist/` is ignored

`frk init` adds `/dist/` to `.gitignore`. If you wrote `release.yaml` by
hand, add that line yourself.

### 3.6 Create the app in Play Console

Do this before your first release. Part 6 covers it.

---

## Part 4 – Day to day: run, quick build, deploy

### 4.1 See what you can run on

```sh
frk devices            # or: frk run   (with no device name)
```

It lists:

- connected phones, booted simulators, desktop and browsers;
- Android emulators frk can start;
- iOS simulators frk can boot.

### 4.2 Run with hot reload

```sh
frk run "iPhone 17"            # boots the simulator if it's shut down
frk run Pixel_9                # starts the Android emulator (AVD id) if needed
frk run macos                  # desktop
frk run chrome                 # web
frk run <device id>            # when two devices share a name, frk asks for the id
frk run "iPhone 17" --release  # release mode (not on simulators)
frk run "Pixel 9" -- --dart-define=FOO=bar   # anything after -- goes to flutter run
```

- Uses the app's `dev:` settings (for example the review flavor), and debug
  mode unless you say otherwise.
- Doesn't change the build number.
- Press `r` for hot reload, `R` for hot restart and `q` to quit.

### 4.3 Quick build

```sh
frk build android              # debug-signed release-mode APK
frk build android web          # several targets
frk build android,web          # same thing
frk build all                  # every target this machine can build
frk build ios --debug          # debug mode: faster build, slower app
frk build android --prod       # use the release flavor/entrypoint (still debug-signed)
frk build android --no-bump    # don't raise the build number this time
```

Each quick build:

1. Raises the build number in `pubspec.yaml` by 1, e.g. `1.0.0+3 → 1.0.0+4`,
   and leaves it uncommitted.
   - Commit it with your next change, or leave it: `frk release` accepts a
     `pubspec.yaml` whose only change is the build number.
2. Builds with the debug key and no checks. The output goes to Flutter's
   normal `build/` folder.

### 4.4 Quick deploy to a phone, emulator or simulator

```sh
frk build --deploy Pixel_9               # Android emulator (started if needed)
frk build --deploy "iPhone 17"           # iOS simulator (booted if needed)
frk build --deploy <phone id>            # a real phone over USB or Wi-Fi
```

1. Raises the build number.
2. Builds, installs and launches the app on that device, then exits. Unlike
   `frk run`, it doesn't stay attached.
3. On Android with `guard_component` set, it first checks the installed app is
   a dev build, and refuses otherwise.

Notes for each kind of device:

- **iOS simulators** only run debug builds, so frk switches to `--debug` for
  them automatically.
- **A real iPhone** needs your Apple developer team selected once:
  1. Open `ios/Runner.xcworkspace` in Xcode.
  2. Select Runner → Signing & Capabilities.
  3. Tick "Automatically manage signing" and choose your Team.
  4. Trust the developer profile on the phone: Settings → General → VPN &
     Device Management.
- **A real Android phone:**
  1. Enable Developer options (tap Build number 7 times).
  2. Turn on USB debugging.
  3. Accept the "Allow USB debugging" prompt on the phone.
- **A test build replacing a store build:** the debug key and your release key
  differ, so Android can't install one over the other. Flutter then uninstalls
  the app first, **which deletes its data**. Use an emulator, or a phone that
  only has test builds.

---

## Part 5 – Making a release

### 5.1 Before you start

1. **Merge your work into the release branch** (`main` unless `release.yaml`
   says otherwise) and check it out:
   ```sh
   git checkout main && git pull
   ```
2. **Commit everything.** frk refuses to release with uncommitted changes, so
   the release always matches a commit. The one exception is a build-number
   change left by `frk build`.
3. **Update `CHANGELOG.md`** if the app needs it (`changelog: required`): add
   ```markdown
   ## [1.4.0] - 2026-12-01

   ### Added
   - ...
   ```
   Then commit it.
4. **Pick the version.** It must be higher than the last release. `frk version`
   shows the current state:
   ```
   pubspec.yaml:  1.3.2+26
   last release:  v1.3.2
   next build:    +27
   ```

### 5.2 Rehearse with a dry run

```sh
frk release v1.4.0 android --dry-run
```

This runs every check below **without changing anything**, including opening
your signing key. Use it whenever you're unsure.

### 5.3 Release

Choose the targets in any of these ways:

```sh
frk release v1.4.0 android                       # one target
frk release v1.4.0 android web                   # several
frk release v1.4.0 android,web                   # same
frk release v1.4.0 --all                         # every target in release.yaml
frk release v1.4.0 --all --skip-unavailable      # every target this machine can build
```

Other options:

| Option | Effect |
| --- | --- |
| `--dry-run` | Run the checks only; change nothing |
| `--skip-checks` | Don't run `flutter analyze` and `flutter test` (when you've just run them) |
| `--skip-unavailable` | With `--all`, leave out targets this machine can't build, and list them |
| `--offline` | Don't fetch tags first (no network). frk warns, because a release made elsewhere would go unseen |
| `--no-bump` | Keep the build number, e.g. so Android matches a build already in the App Store. Google Play must not have received that number before |

### 5.4 What frk does, step by step

Here is a real run, `frk release v1.0.0 android`, for an app called `my-app`
(with an Android `production` flavor), with what
each part means:

```
==> Checking the repository
Branch main, commit 9c168302c046
```
- You must be on `branch:` from `release.yaml`.
- No tracked file may have uncommitted changes, except a build-number-only
  change to `pubspec.yaml`.
- Untracked files give a warning, but they're not part of the release.

```
==> Checking the version
Fetched tags from origin.
Last release: (none yet)
pubspec.yaml: 1.0.0+2  ->  1.0.0+3
CHANGELOG.md has no [1.0.0] section (optional for this app).
```
- The version must look like `vX.Y.Z`.
- The tag must not exist yet.
- It must be higher than the highest existing tag (or, on a first release, at
  least the pubspec version).
- The build number becomes the current one plus 1, unless you add `--no-bump`.

```
==> Checking targets
Releasing: android
```
- Every target must be in `release.yaml` and buildable on this machine.

```
==> Opening the Android signing key
Key: CN=Example Pty Ltd, O=Example Pty Ltd, C=AU
SHA-256: B4:7A:...:98:8E
```
- frk reads `~/.config/frk/apps/<app>/android/signing.env` (or the frk 0.2
  file, or `FRK_ANDROID_*` variables on CI). The file must be private (mode 600) and the keystore must be outside the repository.
- It opens the key with `keytool`. A wrong password or alias fails here, in
  seconds, not after a 2-minute build.
- If `upload_cert_sha256` is pinned, the key must match it. This catches using
  another app's key by mistake.

```
==> flutter analyze
==> flutter test
```
- Any failure stops the release before anything is committed.

```
==> Committing version 1.0.0+3
```
- `pubspec.yaml` is set to `1.0.0+3` and committed as `release v1.0.0`. The
  build then runs from exactly this commit.

```
==> Building signed app bundle (.aab) for Google Play
$ flutter build appbundle --release --flavor production
✓ Built build/app/outputs/bundle/productionRelease/app-production-release.aab (70.9MB)
```
- The signing values go only to this Gradle process, as `FRK_RELEASE_SIGNING=1`
  and `FRK_ANDROID_*`.
- Any `ORG_GRADLE_PROJECT_*` switches in your shell are removed for the build,
  so a test-only package can't sneak in.

```
==> Verifying the app bundle
Signer: CN=Example Pty Ltd, O=Example Pty Ltd, C=AU
Signer SHA-256 matches the signing key: B4:7A:...:98:8E
Application ID: com.example.myapp
```
The build is rejected if it is:
- signed with the debug key;
- signed with any key other than the one opened above;
- built for a different application ID (for example a flavor with an ID
  suffix).

```
==> Writing checksums and the release record
==> Released my-app v1.0.0 (build 3)
  dist/v1.0.0/my-app-1.0.0+3.aab
  dist/v1.0.0/SHA256SUMS
  dist/v1.0.0/release-record.txt
```
- `SHA256SUMS` lets you or anyone check a file later:
  ```sh
  cd dist/v1.0.0 && shasum -a 256 -c SHA256SUMS
  ```
- `release-record.txt` holds:
  - the app, version, tag and commit;
  - the targets, the machine and the Flutter version;
  - the time;
  - every file's SHA-256 and signer.
- `release-manifest.json` holds the same facts as JSON, for scripts and
  `frk verify`: app, version, build, tag, commit, Flutter version, targets and
  each file's size, SHA-256, signer and application ID. It holds no host name
  or absolute path, so it is safe to publish next to the files.
- frk then creates the annotated tag `v1.0.0`.

If **anything** fails after the version commit (a build error, a wrong signer,
a missing file, or you press Ctrl+C):

- frk undoes the commit with `git reset --keep HEAD~1`;
- it deletes `dist/vX.Y.Z/`;
- it creates no tag.

You're back where you started. Fix the problem and run the same command again.

```
Nothing has been pushed. Next:
  1. Push the release commit and tag:
       git push origin main v1.0.0
  2. Upload dist/v1.0.0/my-app-1.0.0+3.aab in Google Play Console
```

### 5.5 Check and try the release before uploading

```sh
frk verify v1.0.0                    # checksums, manifest, signer, application ID
frk install v1.0.0 "Pixel 9"         # the exact .aab, signed with your upload key
```

- `frk verify` re-reads `dist/vX.Y.Z/` and fails if a file changed, a file is
  missing from `SHA256SUMS`, or an Android file is debug-signed, signed by
  another key or built for another application ID. Without a version it checks
  the last release tag.
- `frk install` turns the `.aab` into the APKs for that device with
  [bundletool](https://github.com/google/bundletool) and installs them as an
  update, so the app keeps its data. That is how Google Play installs it.
  - It needs `bundletool` on your `PATH`, or `BUNDLETOOL_JAR` set to the jar.
  - Passwords reach bundletool through private temporary files that are
    deleted afterwards, never on a command line.
  - It refuses to install an older build over a newer one unless you add
    `--force`. Android itself only allows that for debuggable apps, so you may
    have to uninstall first.
  - `--apk` installs the release `.apk` with adb instead. `--launch` starts the
    app afterwards.
  - "INSTALL_FAILED_UPDATE_INCOMPATIBLE" means the installed app was signed by
    another key (for example the Play app signing key, or a debug build).
    Uninstall it first; that deletes its data.

### 5.6 Artifacts for each target

| Target | Release output in `dist/vX.Y.Z/` |
| --- | --- |
| android (`aab`) | `<app>-X.Y.Z+N.aab`, which goes to Google Play |
| android (`apk`) | `<app>-X.Y.Z+N.apk`, signed with the same key, for direct download |
| web | `<app>-X.Y.Z+N-web.zip`, the contents of `build/web`; upload it to your web host |
| linux | `<app>-X.Y.Z+N-linux-<arch>.tar.gz` (built on Linux) |
| ios, macos, windows | Not set up yet (part 9) |

---

## Part 6 – Uploading to Google Play

You can do every release step below in Play Console by hand, or let frk do
the repeatable parts from the command line. The first-time steps (creating
the app, the app signing choice, the closed test and the App content
declarations) stay in Play Console either way, because Google's API can't do
them.

### 6.0 From the command line: `frk publish google`

Once a service account is set up ([publishing.md](publishing.md#google-play)),
these replace 6.3 and 6.4:

```sh
frk publish google check                       # offline: what is still needed (6.5)
frk publish google upload --dry-run            # read-only: verify the bundle, show the plan
frk publish google upload                      # dist/vX.Y.Z/*.aab to the internal track
frk publish google promote --from internal --to production --rollout 10
frk publish google rollout --percent 50
frk publish google listing pull                # store listing and release notes into store/
```

`upload` checks the bundle against the release record (SHA-256, version code)
before it sends anything, resumes an interrupted upload, and is safe to run
again. Release notes come from `store/google/<language>/release_notes.txt`,
or `--release-notes`. Every change supports `--dry-run`, and production needs
a second confirmation. frk never pushes git. See
[publishing.md](publishing.md) for the full guide.

### 6.1 First time only: create the app

1. Go to https://play.google.com/console and sign in to your developer
   account. It needs to be verified, and costs a one-off US$25.
2. **Create app**, then fill in:
   - app name;
   - default language;
   - App or Game;
   - Free or Paid. A free app can never become paid later.
3. Accept the declarations and click **Create app**.
4. Open **Test and release → Setup → App signing** (or wait for your first
   upload, which asks). Choose:
   - **Play-only apps:** "Let Google manage and protect
     your app signing key" (the recommended choice). Your `upload.p12` becomes
     the upload key.
   - **Apps that are also sideloaded** (APKs on GitHub or your website): **"Use a different
     key"**, then follow Google's PEPK steps to upload your existing `.jks`.
     The Play build and your GitHub APK are then signed alike.

   **This choice can't be changed later.**
5. Under **Test and release → Setup → App signing**, check the **upload key
   certificate** SHA-256. It must equal the fingerprint `frk doctor` prints.
   Google fills it in from your first upload.

### 6.2 Personal accounts: the closed test

Personal developer accounts created after 13 November 2023 must run a **closed
test with at least 12 testers who stay opted in for 14 days in a row** before
**Production** unlocks. Organisation accounts are exempt.

1. Go to **Test and release → Testing → Closed testing → Create track** (or
   use the default "Closed testing - Alpha").
2. Under **Testers**, add an email list with 12+ Google accounts, or a Google
   Group.
3. Upload a release to it (6.3) and send testers the opt-in link.
4. After 14 days, use **Dashboard → Apply for production** and answer the
   questions about the test.

Check your account's dashboard; Google shows exactly what it requires.

### 6.3 Every release: upload the bundle

1. Run `frk release vX.Y.Z android`. Your file is
   `dist/vX.Y.Z/<app>-X.Y.Z+N.aab`.
2. In Play Console, choose the app, then **Test and release → Testing →
   Internal testing**.
   - Internal testing goes to up to 100 testers you list, and is available
     within minutes, with no review wait.
   - The first time, open the **Testers** tab, create an email list with your
     own Google account and save it. Copy the **opt-in link**.
3. Click **Create new release**.
4. Under **App bundles**, click **Upload** and choose the `.aab`. Google checks
   it and shows the version, for example `3 (1.0.0)`. Then:
   - "Version code 3 has already been used" means part 8.2;
   - an "upload key" error means part 8.3.
5. **Release name:** keep Google's suggestion, `<build> (<version>)`. Only you
   see it.
6. **Release notes:** at most 500 characters per language, between language
   tags, for example:
   ```
   <en-US>
   Fixed reminders after a phone restart. Faster timeline loading.
   </en-US>
   ```
7. Click **Next**. Read any warnings: "no deobfuscation file" and similar are
   fine to ignore for Flutter apps. Then **Save and publish**, and confirm.
8. On your phone, open the opt-in link, accept, and install from Google Play.
   This is the build Google re-signed: test it properly, because it's exactly
   what users will get.

### 6.4 Promote to production (or closed testing)

1. Go to **Test and release → Testing → Internal testing**, find the release
   and choose **Promote release → Production** (or Closed testing). Or create
   a new release on **Test and release → Production** and **Add from library**
   to pick the same bundle. You don't need to re-upload or rebuild.
2. Check the release notes, then **Next**.
3. **Countries/regions:** pick them the first time.
4. **Staged rollout** (optional): start at 10–20% and raise it later from the
   same page.
5. **Save**, then **Send changes for review**, under **Publishing overview**.
6. Google reviews it. A first review can take several days; updates are
   usually hours to a day or two. You get an email, and the app goes live
   automatically once it's approved. To choose the moment yourself, turn on
   **Managed publishing** under Publishing overview first.

### 6.5 First time only: what Google needs before review

**Grow → Store presence → Main store listing:**
- short description (80 characters) and full description (4,000);
- app icon, 512×512 PNG;
- feature graphic, 1024×500;
- at least 2 phone screenshots.

**Policy and programs → App content** (each must show "Completed"):
- **Privacy policy** URL, a public page;
- **App access:** explain how a reviewer gets in, e.g. "no login; choose Start
  fresh";
- **Ads:** whether the app shows ads;
- **Content rating** questionnaire;
- **Target audience**;
- **Data safety:** what data is collected or shared. "None" is valid only if
  it's true of the shipped build;
- **Health apps / Financial features** declarations, if they apply;
- **Government apps**, **News apps** and others: answer "No" if they don't
  apply.

**App category and contact details** (Store settings): category, email and
website.

It helps to keep drafts of these answers, and the store images, in each app's
`docs/` folder so the next update is quick. `frk publish google check` lists
the ones still outstanding, and you can record those you have done in
`store/google/answers.yaml` ([play-capabilities.md](play-capabilities.md)).
The listing text can live in `store/` and be sent with `frk publish google
listing apply`; screenshots and graphics are still uploaded by hand.

---

## Part 7 – After the release

1. **Push** the release commit and the tag. frk never pushes:
   ```sh
   git push origin main vX.Y.Z
   ```
   - Push the tag even if you're not uploading yet, so the version check on
     every machine sees it.
   - If you forget, the next `frk release` on another machine doesn't know
     about this version. On this machine the local tag still counts.
2. **Keep `dist/vX.Y.Z/`** until the release is live. It's git-ignored. If you
   want an archive, copy it somewhere backed up.
3. **Web:** upload the contents of `dist/vX.Y.Z/<app>-X.Y.Z+N-web.zip` to your
   host. Each app's docs describe its host.
4. **A GitHub release** (optional; only for sideloaded apps):
   ```sh
   gh release create vX.Y.Z dist/vX.Y.Z/<app>-X.Y.Z+N.apk dist/vX.Y.Z/SHA256SUMS \
     --title "<App> X.Y.Z" --notes-file <(frk changelog vX.Y.Z)
   ```
   (Replace `X.Y.Z` with the real version.)

---

## Part 8 – Troubleshooting

### 8.1 "keytool could not open alias ... (wrong password or alias?)"

The password or alias in `signing.env` (or `android-signing.env`) is wrong.

1. List what's in the keystore (`frk doctor` prints its path):
   ```sh
   keytool -list -keystore ~/.config/frk/apps/<app>/android/upload.p12
   ```
2. Type the password. The alias is the name before `, PrivateKeyEntry`.
3. Correct the file. Watch for a trailing space: values are taken exactly as
   written.

### 8.2 Play says "Version code N has already been used"

Play has seen this build number before, maybe from a quick build you uploaded
by hand, or an upload made on another machine.

1. In `pubspec.yaml`, set the build number above the highest one Play shows
   (under App bundle explorer), for example `version: 1.4.0+40`.
2. Commit it.
3. Release again with a **new** version, e.g. `v1.4.1`. The tag `v1.4.0`
   already exists, so frk won't reuse it.

### 8.3 Play says the bundle is "signed with the wrong key"

The upload key Play expects isn't the one you used.

1. Compare the SHA-256 that `frk doctor` prints with **Test and release →
   Setup → App signing → Upload key certificate**.
2. If they differ, you're using another key; check `ANDROID_KEYSTORE`.
3. If the upload key is lost, request an **upload key reset** on that same
   page:
   1. Run `frk keys init android` after moving the old
      `android-signing.env` away.
   2. Upload the new `upload-certificate.pem` as Google asks.
   3. Google switches keys after a waiting period, usually a few days.

### 8.4 "the bundle is signed with the DEBUG key"

The Gradle snippet isn't installed, or the signing config isn't applied to the
variant that's building, for example the wrong flavor. Redo part 3.2, then run
`frk doctor`.

### 8.5 "... can be read by other users (mode 644)"

```sh
frk doctor --fix
```

### 8.6 "commit or stash your changes first"

The release must match a commit.

1. Run `git status`.
2. Commit or `git stash` what's listed.
3. Run the release again.

### 8.7 "vX.Y.Z is not higher than the last release"

Run `git tag --list 'v*' --sort=-v:refname | head` to see recent releases.
Choose a higher version.

### 8.8 A release failed halfway

frk has already undone the version commit and removed `dist/vX.Y.Z/`. Check
with `git log -1`: it should not say `release vX.Y.Z`.

Pressing Ctrl+C is handled the same way: frk stops the build, undoes the
commit and exits with code 130.

If frk itself was killed before it could clean up (the computer lost power, or
the process was force-quit), `frk release` and `frk doctor` notice the release
commit without a tag and tell you. Then:

```sh
frk release --abort
```

It checks that the last commit is that release commit and that you have no
other changes, then undoes the commit and removes `dist/vX.Y.Z/`. Add
`--dry-run` to see what it would undo first. Run the release again afterwards.

"another frk release is running" means a release in this repository is still
going: it holds a lock on `.dart_tool/frk/release.lock`. The operating system
drops the lock when that process ends, even if it crashed, so you never need
to delete the file.

### 8.9 Icons are missing, or "This application cannot tree shake icons fonts"

Flutter shrinks icon fonts to the icons it can see in your code. If the app
creates `IconData` at run time (for example from a server-supplied code
point), those icons are missing in release builds, and Flutter stops with
"This application cannot tree shake icons fonts".

Keep the fonts whole for one build:

```sh
frk release v1.4.0 android --no-tree-shake-icons
```

or for every build of a target, in `release.yaml`:

```yaml
android:
  build_args: [--no-tree-shake-icons]
```

`frk run` doesn't take the option because `flutter run` never shrinks fonts.

### 8.10 Android emulator or iOS simulator doesn't start

- `flutter emulators` lists AVDs. Create one in Android Studio's Device
  Manager.
- `xcrun simctl list devices available` lists simulators. Add one in Xcode:
  Window → Devices and Simulators.

---

## Part 9 – Not set up yet

These are planned next. Until then, frk refuses a release for these targets
and says so. Quick builds and device deploys still work.

- **iOS:**
  - App Store distribution signing (certificate and provisioning profile, or
    automatic signing);
  - `flutter build ipa`;
  - uploading with Transporter or `xcrun altool`.
- **macOS:**
  - a Developer ID or App Store certificate;
  - notarization;
  - stapling.
- **Windows:**
  - code-signing certificate and MSIX/zip packaging;
  - building on a Windows machine.
- **Linux on another machine:** release from an existing tag. This needs a
  `frk release --from-tag vX.Y.Z linux` mode, which checks out the tag and
  adds that target's artifacts without changing the version.

---

## Cheat sheet

```sh
frk init                                 # create release.yaml (once per app)
frk doctor [--fix]                       # check everything; fix permissions
frk devices                              # list devices, emulators and simulators
frk version                              # current version, last release, next build
frk run "iPhone 17"                      # run with hot reload
frk build android                        # quick build (+1 build number, not committed)
frk build --deploy Pixel_9               # quick build + install + launch
frk release v1.4.0 android --dry-run     # rehearse
frk release v1.4.0 android web           # release: checks, commit, build, verify, tag
frk release patch android                # the next patch version after the last tag
frk release v1.4.0 --all --skip-unavailable
frk release --abort                      # undo a release that was killed halfway
frk verify v1.4.0                        # re-check dist/v1.4.0 before uploading
frk install v1.4.0 Pixel_9               # install the exact release bundle
frk changelog v1.4.0                     # release notes for the store
git push origin main v1.4.0              # publish the commit and tag
# then upload dist/v1.4.0/<app>-1.4.0+N.aab in Play Console (part 6.3)
```
