# 0.2.0 implementation tracker (temporary)

This file keeps work continuous across sessions. It will be folded into the
CHANGELOG and CONTRIBUTING and then removed before the work is finished.

Approved plan (2026-12-12): all J-decisions on their defaults.

| Decision | Default |
|---|---|
| J1 | Keep the package and repo names, lead with "frk", add the disclaimer, file the naming issue (N13) |
| J2 | No uploads |
| J3 | Stacked PRs; the maintainer merges them |
| J4 | Add an inert publish.yml |
| J5 | No prereleases |
| J6 | Close out-of-scope issues |

## Guard rails

- `script-*.sh`: never touch them, and their sha256 must stay as below. Check this at the end of every phase.
  - d99437f3… script-01.sh
  - 34d14eb1… script-02.sh
  - 917e1d2e… script-03.sh
  - b9d27a74… script-04.sh
- Stage explicit paths only.
- No destructive git commands, no tags, no publishing, no merging.

## Baseline (main @ 13f01d3)

format clean · analyze clean · 30/30 tests · publish dry-run 0 warnings (173 KB).

## Phases

| Phase | Status | Notes |
|---|---|---|
| 0 Baseline | done | branch `overhaul/0.2.0` |
| 1 Organisation and branding | todo | |
| 2 Docs and README | todo | |
| 3 Defects D1–D6 | todo | |
| 4 CommandRunner and architecture | todo | |
| 5 DX (colour, -C, --json, completions, schema) | todo | |
| 6 #1 tree-shake flag, #34 cert expiry | todo | |
| 7 install, verify, manifest, release patch/minor/major, FVM, changelog | todo | |
| 8 CI | todo | |
| 9 Package quality | todo | |
| 10 Verification and reconciliation | todo | |

## Blockers / notes

(none)
