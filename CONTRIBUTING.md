# Contributing to frk

Thanks for helping. Bug reports, documentation fixes and pull requests are all
welcome.

## Before you start

- **Bugs:** open an issue with the bug template. Include `frk --version`, your
  OS, the command you ran and its output. Never include real keystores or
  passwords.
- **Features:** open an issue first, so we can agree on the scope before you
  write code. frk deliberately stays local by default:
  - `frk build` and `frk release` never push, upload or contact a service
    (apart from `git fetch`);
  - store access lives only in explicit `frk publish <provider>` commands,
    with `--dry-run` for every write and a second confirmation for production;
  - it never pushes git, needs no frk account and sends no telemetry.

  Proposals that change that need a strong case.
- **Security problems:** report them privately, as described in
  [SECURITY.md](SECURITY.md).

## Set up

You need the Dart SDK (3.6 or later). Flutter is only needed to try frk on a
real app; the tests use a fake `flutter`.

```sh
git clone --branch dev https://github.com/repasscloud/flutter-release-kit.git
cd flutter-release-kit
dart pub get
dart run bin/frk.dart --help
```

To use your checkout as `frk` everywhere:

```sh
dart pub global activate --source path .
```

## Checks

CI runs these on Linux only, to save runner minutes: pull requests and pushes to
`dev` get one quick job on the latest stable Dart, and the slower checks run when
a release is merged to `main`. Those test on Dart stable, beta (allowed to
fail), the three stable releases before the current one, and the lowest SDK
`pubspec.yaml` allows. The list of releases is worked out on each run, so it
never needs updating. macOS and Windows are commented out in
`.github/workflows/ci.yml`. Run the checks before you push, on macOS too if you
changed anything Apple-specific:

```sh
dart format lib bin test tool
dart analyze --fatal-infos
dart test
```

The first `dart test` compiles frk into `.dart_tool/frk-test/` for the
end-to-end tests. Later runs recompile only when a source file changed.

### Live tests

`test/live/` checks frk against the real store APIs with your own
credentials. Every live test is skipped unless its `FRK_LIVE_*` variable is
set, CI never sets them, and they only read unless the test's comment says
otherwise:

```sh
FRK_LIVE_ASC=1 FRK_LIVE_ASC_TEAM=acme FRK_LIVE_ASC_BUNDLE_ID=com.example.app \
  dart test test/live/app_store_live_test.dart

FRK_LIVE_PLAY=1 FRK_PLAY_SERVICE_ACCOUNT=~/key.json FRK_LIVE_PLAY_PACKAGE=com.example.app \
  dart test test/live/google_play_live_test.dart
```

## Making a change

- Work happens on `dev`. Branch from it and open your pull request against it,
  not `main` (GitHub offers `main` by default). `main` holds only releases:
  `dev` is merged into it when a release is ready.
- Read [doc/architecture.md](doc/architecture.md) for the layout and the rules
  the code follows.
- Every fixed bug needs a regression test. Every new option needs a test and a
  line in its command's help.
- For user-visible changes, update:
  - `CHANGELOG.md`, under the next version's `## [X.Y.Z] - Unreleased`
    heading (add one if there isn't one yet);
  - [doc/commands.md](doc/commands.md) or
    [doc/configuration.md](doc/configuration.md);
  - the [guide](doc/RELEASING.md), if it describes the behaviour.
- A new `release.yaml` key goes in `lib/src/config.dart`, in
  `schema/release.schema.json` and in `example/release.yaml`. A test keeps the
  first two in step.
- The Gradle templates come from `lib/src/commands/init.dart`. After changing
  a snippet, run `dart run tool/write_templates.dart`.
- Never print, log or pass a signing password on a command line.
- Prose is in Australian English. Commands, flags and third-party names stay as
  they are.
- Keep pull requests focused, and describe what you tested.

## Releasing frk (maintainers)

Pushing a `vX.Y.Z` tag that is on `main` releases frk.
`.github/workflows/release.yml` runs these jobs, each only if everything
before it passed:

1. **verify** checks that:
   - the tag is on `main`;
   - the tag matches `pubspec.yaml`, `packageVersion` and a dated CHANGELOG
     heading.

   It then formats, analyses, tests and runs `dart pub publish --dry-run`.
2. **macos** builds the signed, notarised Apple silicon tarball and DMG with
   `tool/release-macos-binary.sh`. **linux** builds x86_64 and aarch64
   tarballs.
3. **release** creates the GitHub release with that version's CHANGELOG
   section, every archive, and `SHA256SUMS`.
4. **pubdev** publishes to pub.dev, and **homebrew** sets the new `url` and
   `sha256` in `Formula/frk.rb` on the **dev** branch of
   [repasscloud/homebrew-tap](https://github.com/repasscloud/homebrew-tap), as
   one commit, `update frk vX.Y.Z`. It never pushes to the tap's `main`.

A failed build publishes nothing. To release:

1. Make sure `dev` holds everything for the release and its checks pass. The
   slower checks don't run on pushes to `dev`; start them by hand with
   `gh workflow run ci.yml --ref dev`.
2. On `dev`, set the new version in `pubspec.yaml` and in `packageVersion` in
   `lib/src/links.dart` (a test checks they match).
3. In `CHANGELOG.md`, replace `Unreleased` in `## [X.Y.Z] - Unreleased` with
   the release date (`YYYY-MM-DD`).
4. Merge `dev` into `main`. When `main` is green, tag the merged commit and
   push the tag:

   ```sh
   git switch main && git pull
   git tag -a vX.Y.Z -m "frk X.Y.Z"
   git push origin vX.Y.Z
   gh run watch "$(gh run list --workflow release.yml --limit 1 --json databaseId --jq '.[0].databaseId')"
   ```

5. When it's green, merge the tap's `dev` into its `main` as usual.

To rehearse without releasing anything, run the workflow by hand on `main`:
`gh workflow run release.yml --ref main`. Add `-f notarise=true` to send the
macOS build to Apple too. It verifies and builds, then stops.

A failed run can be re-run from the Actions tab (`gh run rerun <id>
--failed`). An existing release has its files replaced, and the tap commit is
skipped when the formula is already up to date. pub.dev never accepts the
same version twice: if that job fails after publishing, the package is out.

### Release automation: one-time setup

Everything except pub.dev and the Apple downloads can be done with `gh`. Run
these from this repository's checkout, signed in with `gh auth login` as an
admin of both repositories.

**1. A `release` environment.** It holds the signing secrets, which only tag
pushes and hand-started runs on `main` can read, never pull requests:

```sh
R=repasscloud/flutter-release-kit
gh api -X PUT "repos/$R/environments/release" --input - <<'JSON'
{"deployment_branch_policy": {"protected_branches": false, "custom_branch_policies": true}}
JSON
gh api -X POST "repos/$R/environments/release/deployment-branch-policies" -f name='v*' -f type=tag
gh api -X POST "repos/$R/environments/release/deployment-branch-policies" -f name=main -f type=branch
```

**2. The Developer ID certificate.** In Keychain Access, open **My
Certificates** and right-click your **Developer ID Application** certificate
(with its private key). Choose **Export…** as a `.p12` with a strong
password, then:

```sh
base64 -i ~/Desktop/DeveloperID.p12 | gh secret set MACOS_SIGN_P12_BASE64 --env release -R $R
gh secret set MACOS_SIGN_P12_PASSWORD --env release -R $R      # asks; nothing echoed
rm ~/Desktop/DeveloperID.p12
# Only if more than one identity would match "Developer ID Application":
gh variable set MACOS_SIGN_IDENTITY --env release -R $R --body 'Developer ID Application: Your Name (TEAMID)'
```

The workflow imports it into a temporary keychain that is deleted at the end
of the job. Its password, like the keychain's own random one, reaches
`security` on its standard input and never appears on a command line.

**3. A notarisation key.** In App Store Connect, go to **Users and Access →
Integrations → Team Keys**. Generate a key with the **Developer** role and
download `AuthKey_<KEYID>.p8` (you can download it only once). Note the
**Issuer ID** at the top of the page.

```sh
base64 -i ~/Downloads/AuthKey_ABC123XYZ9.p8 | gh secret set APPLE_NOTARY_KEY_P8_BASE64 --env release -R $R
gh secret set APPLE_NOTARY_KEY_ID --env release -R $R --body ABC123XYZ9
gh secret set APPLE_NOTARY_ISSUER_ID --env release -R $R --body 00000000-0000-0000-0000-000000000000
```

Keep the `.p8` in your password manager, then delete the download.

**4. A deploy key for the Homebrew tap.** This key can write to
repasscloud/homebrew-tap and nothing else:

```sh
key=$(mktemp -d)/tap
ssh-keygen -q -t ed25519 -N '' -C 'flutter-release-kit release' -f "$key"
gh repo deploy-key add "$key.pub" -R repasscloud/homebrew-tap --allow-write --title 'flutter-release-kit release'
gh secret set HOMEBREW_TAP_DEPLOY_KEY --env release -R $R < "$key"
rm -rf "$(dirname "$key")"
```

The workflow pushes only to the tap's `dev` branch. To make sure even a
changed workflow can't touch the tap's `main`, protect `main` there with a
ruleset that requires pull requests. Deploy keys don't bypass rulesets.

**5. pub.dev.** This step has no CLI. Create the environment, then enable
publishing in the browser:

```sh
gh api -X PUT "repos/$R/environments/pub.dev" --input - <<'JSON'
{"deployment_branch_policy": {"protected_branches": false, "custom_branch_policies": true}}
JSON
gh api -X POST "repos/$R/environments/pub.dev/deployment-branch-policies" -f name='v*' -f type=tag
```

On <https://pub.dev/packages/flutter_release_kit/admin>, under **Automated
publishing**, choose **Enable publishing from GitHub Actions**:
- repository `repasscloud/flutter-release-kit`;
- tag pattern `v{{version}}`;
- tick **Require GitHub Actions environment** and enter `pub.dev`.

pub.dev then accepts uploads only from a tag push of this repository, run in
that environment. No token is stored anywhere.

**6. Check it.** Run `gh secret list --env release -R $R`. It should list the
five secrets. Then rehearse with
`gh workflow run release.yml --ref main -f notarise=true`.

### macOS binary

frk is pure Dart, so it also ships as a standalone macOS binary that needs no
Dart SDK. `tool/release-macos-binary.sh` builds frk from this checkout, signs
it, has Apple notarise it and checks Gatekeeper accepts it:

```sh
tool/release-macos-binary.sh --dry-run   # build and sign everything; nothing sent to Apple
tool/release-macos-binary.sh             # the release: also notarise, staple and check
```

It writes `dist/frk-<version>-aarch64-apple-darwin/`:

| File | What it is |
| --- | --- |
| `frk` | The binary: Developer ID signed, hardened runtime, notarised |
| `frk-<version>-aarch64-apple-darwin.tar.gz` | The same binary, alone at the top of the tarball (for Homebrew and downloads) |
| `frk-<version>-aarch64-apple-darwin.dmg` | A laid-out window (drag frk to `bin`, which links to `/usr/local/bin`); signed, notarised and stapled |
| `SHA256SUMS` | Checksums of the three |

The version comes from the new binary's own `frk --version` and must match
`pubspec.yaml`. frk's macOS binary is for Apple silicon only, so the script
runs on an Apple silicon Mac and refuses an Intel one (Dart can't
cross-compile for Intel Macs). Intel Macs install frk with `dart pub global
activate flutter_release_kit`.

You need, once per Mac:

- a **Developer ID Application** certificate in the login keychain. Pass
  `--identity` (or set `FRK_SIGN_IDENTITY`) when more than one matches;
- a notarytool keychain profile: `xcrun notarytool store-credentials <profile>`.
  The default is `repasscloud-notary`; pass `--notary-profile` (or set
  `FRK_NOTARY_PROFILE`) for another. The script never reads or prints the
  credentials;
- Python 3.11 or newer for the DMG tools (`tool/macos/dmg/requirements.txt`,
  pinned), which are installed into `build/dmg-venv` on first use. Apple's
  `/usr/bin/python3` is too old: `brew install python`, or point `FRK_PYTHON`
  at one. The script checks this before it builds anything.

What it does, in order: `dart compile exe`; `codesign --options runtime
--timestamp` with `tool/macos/frk.entitlements`; checks the signature and runs
the binary; packs it into a tarball; builds the DMG with dmgbuild (`tool/macos/dmg/`) and
signs it; `notarytool submit --wait`; `stapler staple`; `spctl` on the DMG and
on a quarantined copy of the binary from the tarball; mounts the DMG and runs frk from
it; writes `SHA256SUMS`.

Notes:

- `tool/macos/frk.entitlements` grants only
  `com.apple.security.cs.allow-unsigned-executable-memory`. Notarisation
  requires the hardened runtime, and under it the Dart AOT runtime is killed
  at launch (exit 137) without this entitlement. `allow-jit` is not enough.
- One notarisation covers all three files: Apple's ticket is for the binary's
  code hash, and the DMG holds the same binary as the tarball.
- Only the DMG can be stapled. Gatekeeper checks the binary from the tarball online
  the first time a quarantined copy runs. Homebrew doesn't quarantine what it
  installs.
- `spctl --type execute` rejects any command-line tool as "not an app"; assess
  it with `--type install`.
- Homebrew: the formula in [repasscloud/homebrew-tap](https://github.com/repasscloud/homebrew-tap)
  installs `frk` from the tarball attached to the GitHub release. The release
  workflow updates its `url` and `sha256` on the tap's `dev` branch.
- The release workflow runs this script on a GitHub macOS runner with the
  certificate in a temporary keychain. Run it by hand only to check a change
  or to release without CI.
- To change the DMG's look, edit `tool/macos/dmg/background.py` and
  `settings.py` together (icon positions must match), then check with
  `--dry-run`.
