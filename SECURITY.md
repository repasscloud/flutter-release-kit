# Security policy

frk handles Android signing keys and their passwords, so security reports are
taken seriously.

## Reporting a vulnerability

Please report privately through
[GitHub security advisories](https://github.com/repasscloud/flutter-release-kit/security/advisories/new).
Do not open a public issue. Include the frk version, your host OS and the steps
to reproduce. Never send real keystores or passwords: a throwaway key created
with `keytool` shows the problem just as well.

You can expect an acknowledgement within a week. Fixes are released as a new
patch version and noted in the changelog.

## Supported versions

Only the latest published version on pub.dev receives fixes.

## What frk does with secrets

- Signing settings live in `~/.config/flutter-release/<app>/android-signing.env`
  and keys in `~/.android-keys/<app>/`. Both are outside the repository and
  must be private (folders 700, files 600). frk refuses to use them otherwise.
- Passwords are passed to `keytool` and Gradle through environment variables,
  and to `bundletool` through private temporary files. They are never placed
  on a command line, printed or written to release records.
- frk only ever runs `git add` on `pubspec.yaml`, never pushes and never uploads.
