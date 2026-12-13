# Guidance for coding agents

frk (`flutter_release_kit`) is a local-first Dart CLI that builds, deploys and
releases Flutter apps. Read `CONTRIBUTING.md` and `doc/architecture.md` first.

## Rules

- **Never touch files matching `script-*.sh`** in the repository root. They are
  the maintainer's private, git-ignored scripts. Do not move, edit, format, run,
  `chmod`, stage or reference them.
- Stage explicit paths (`git add path/to/file`). Never `git add -A`, `git add .`,
  `git clean`, `git reset --hard` or force-push.
- Keep the release philosophy: frk never pushes, never uploads, needs no account
  and sends no telemetry.
- Never print, log or pass signing passwords on a command line. Use environment
  variables or private (0600) temporary files that are deleted in `finally`.
- Prose is Australian English. Commands, flags and third-party names stay as
  they are.

## Before committing

```sh
dart format lib bin test tool
dart analyze --fatal-infos
dart test
```

Update `CHANGELOG.md` under the next version's `## [X.Y.Z] - Unreleased` heading, the command help, and `doc/` for
any user-visible change. Every fixed bug gets a regression test.
