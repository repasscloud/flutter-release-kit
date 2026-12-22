# Using frk in CI

frk is built for releasing from your own machine, but it also runs on CI. That
is useful for quick builds on every pull request, and for `frk doctor` and
`frk verify`. It needs no account or service of its own.

`frk build` and `frk release` never push or upload. On CI that means a job that
releases must push the commit and tag itself. Uploading to a store is a
separate, explicit `frk publish <provider>` step. Google Play is supported
from 0.3.0 (`frk publish google`); App Store Connect uploads follow in 0.4.0,
so until then upload iOS and macOS builds yourself.

## Quick builds on every pull request (GitHub Actions)

```yaml
name: build
on: [pull_request]
permissions:
  contents: read
jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v5          # pin to a commit SHA in real use
      - uses: subosito/flutter-action@v2   # or any way of installing Flutter
        with:
          channel: stable
      - run: dart pub global activate flutter_release_kit
      - run: echo "$HOME/.pub-cache/bin" >> "$GITHUB_PATH"
      - run: frk build web android --no-bump
```

`--no-bump` keeps `pubspec.yaml` unchanged, since the build number only matters
for releases.

## Machine-readable checks

```sh
frk doctor --json > doctor.json || true   # exit code 1 when something needs fixing
frk version --json | jq -r .next.patch     # the next patch version, e.g. v1.4.1
frk verify v1.4.0                          # exit code 1 if dist/v1.4.0 doesn't check out
```

JSON goes to stdout and messages go to stderr, so piping is safe. The shapes
are in [commands.md](commands.md#json-output). Exit codes are documented too:
0, 1, 2, 70, 127 and 130.

## Releasing from CI

This is possible, but think it through first. A CI release needs the upload key
and its passwords as CI secrets, which is exactly what frk's local design
avoids. If you do it:

1. Store the keystore (base64) and the passwords as encrypted CI secrets.
2. In the job, write the keystore to a temporary folder outside the checkout,
   with permissions 700 and 600. Then set `FRK_ANDROID_KEYSTORE` to its path,
   and `FRK_ANDROID_STORE_PASSWORD`, `FRK_ANDROID_KEY_ALIAS` and
   `FRK_ANDROID_KEY_PASSWORD` from the secrets. `frk secrets ci-env` lists the
   names. (Writing an `android-signing.env` and setting `FRK_CONFIG_HOME`, as
   before, still works.)
3. Check out with full history and tags (`fetch-depth: 0`), so the version
   check sees every earlier release.
4. Run `frk release vX.Y.Z android`, then push the commit and tag, and upload
   `dist/vX.Y.Z/` yourself.
5. Delete the temporary folder in an `always()` step.

frk never prints passwords. It passes them to keytool through environment
variables and to bundletool through private files, never on a command line.
