# Issues closed in the 0.2.0 triage

On 12 December 2026, 11 issues were closed as **not planned**. Each closing
comment on GitHub gives the reason. To bring one back, reopen it
(`gh issue reopen <n>`). Its labels and description are unchanged, apart from
`status: approved`, which is still on it.

| # | Title | Was in milestone | Why it was closed | Reconsider if… |
| --- | --- | --- | --- | --- |
| [7](https://github.com/repasscloud/flutter-release-kit/issues/7) | Distribute FRK natively on Windows (x64 and ARM64) | v0.4.0 | Merged into #6 | #6 is picked up (it now covers all three OSes) |
| [8](https://github.com/repasscloud/flutter-release-kit/issues/8) | Publish native Linux FRK packages for glibc and Alpine/musl | v0.4.0 | Merged into #6 | #6 is picked up |
| [9](https://github.com/repasscloud/flutter-release-kit/issues/9) | Publish official multi-architecture FRK Docker images | v0.5.0 | Maintenance cost; against local-first | Many people ask to run frk in containers |
| [17](https://github.com/repasscloud/flutter-release-kit/issues/17) | SDK and toolchain detection, pinning and managed installation | v1.0.0 | FVM and puro already do this | People without FVM need more than `frk doctor` |
| [18](https://github.com/repasscloud/flutter-release-kit/issues/18) | Dependency inspection, auditing, licences and SBOM generation | v1.0.0 | Existing tools already do this | You want an SBOM in `dist/` as part of each release |
| [21](https://github.com/repasscloud/flutter-release-kit/issues/21) | Application branding and platform asset generation | v1.0.0 | flutter_launcher_icons and flutter_native_splash already do this | — |
| [22](https://github.com/repasscloud/flutter-release-kit/issues/22) | Version-controlled store listing metadata and localisation | v0.6.0 | Belongs with store publishing, which frk doesn't do | Store uploads are approved (#35–#38) |
| [24](https://github.com/repasscloud/flutter-release-kit/issues/24) | Scheduled remote data and dependency refresh workflows | v0.5.0 | Too app-specific; a local tool has no scheduler | — |
| [28](https://github.com/repasscloud/flutter-release-kit/issues/28) | Optional trusted plugin architecture for FRK extensions | v1.0.0 | Security risk next to signing secrets; maintenance cost | `pre:` commands prove too limited |
| [29](https://github.com/repasscloud/flutter-release-kit/issues/29) | Local multi-project registry and global project selection | v1.0.0 | Replaced by `-C/--directory` | You need to run commands across many apps at once |
| [32](https://github.com/repasscloud/flutter-release-kit/issues/32) | GitHub authentication, environment secrets and variables management | v0.5.0 | `gh secret` / `gh variable` already do this | frk gets a CI-release mode that would need it |

## Closing comments

**#7: Native Windows distribution**
Merged into #6, which now covers native binaries for all three OSes.

**#8: Native Linux packages (glibc and musl)**
Merged into #6. Flutter itself doesn't support musl, so Alpine packages
wouldn't help Flutter users.

**#9: Docker images**
Official images would mean maintaining Flutter and Android SDK images for
several architectures. That's a lot of upkeep for a tool built to run on the
developer's own machine. `dart pub global activate flutter_release_kit` works
in any existing Flutter image (see `doc/ci.md`).

**#17: SDK and toolchain management**
FVM and puro already install and pin SDKs well. Instead, frk now *uses* an
FVM-pinned Flutter (`.fvmrc` → `.fvm/flutter_sdk`) and the `FRK_FLUTTER`
variable (#43). `frk doctor` already checks the tools.

**#18: Dependency audit and SBOM**
`dart pub outdated`, `dart pub deps`, osv-scanner and existing SBOM tools
cover this. frk would only wrap them.

**#21: Icon and splash generation**
flutter_launcher_icons and flutter_native_splash are the established tools for
this, so frk would duplicate them.

**#22: Store listing metadata**
Store listing metadata belongs with store publishing (fastlane supply/deliver
territory), and frk doesn't publish to stores. Reopen this if #35–#38 go ahead.

**#24: Scheduled refresh workflows**
These workflows are very app-specific and need a scheduler, which a local tool
doesn't have. A CI cron job calling the app's own script is the right place.

**#28: Plugin architecture**
Plugin code would run next to signing secrets, which is a large security risk,
and a plugin system is costly to maintain. Small per-target `pre:` commands
cover the common need.

**#29: Multi-project registry**
frk already finds `release.yaml` from any subfolder, and 0.2.0 adds
`-C/--directory <path>` for running against another app (#43).

**#32: GitHub secrets management**
`gh secret set` and `gh variable set` already manage GitHub secrets.
`doc/ci.md` explains how to give a CI job the signing values safely, if you
choose to release from CI.

## Related: parked but still open

These weren't closed. They're labelled so they're easy to find:

- **`status: needs-decision`:** #35 (Google Play), #36 (App Store / TestFlight),
  #37 (Microsoft Store), #38 (GitHub Releases), all waiting on whether frk
  should ever upload. Also #57 (package name and trademarks).
- **`status: deferred`:** #4, #5, #6, #11, #12, #13, #14, #16, #20, #23, #25, #27,
  #33, #39.
- **Open until the docs PR (#44) merges:** #2 (tree-shaking output). Its
  docs-only resolution is in guide section 8.9.
