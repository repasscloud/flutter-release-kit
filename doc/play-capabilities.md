# Google Play: what frk can do through the API

**Capability matrix version 1**, checked against Google's
[Android Publisher API v3 reference](https://developers.google.com/android-publisher/api-ref/rest)
on 2026-12-19.

frk uses only Google's official, documented API. It never drives Play Console
through a browser or calls Play Console's internal endpoints. Anything the API
can't do or confirm stays a Play Console task. `frk publish google check`
lists those tasks, and frk never claims a release is fully handled while any
of them are outstanding.

## What the API covers

| Area | Official API | frk |
| --- | --- | --- |
| Upload an app bundle | [`edits.bundles.upload`](https://developers.google.com/android-publisher/api-ref/rest/v3/edits.bundles/upload) (returns `versionCode`, `sha256`) | `frk publish google upload` checks both against the release record |
| Tracks and releases (status, staged rollout, release notes) | [`edits.tracks`](https://developers.google.com/android-publisher/api-ref/rest/v3/edits.tracks) get, list, update, patch | `upload`, `promote`, `rollout` |
| Read releases without an edit | [`applications.tracks.releases.list`](https://developers.google.com/android-publisher/api-ref/rest/v3/applications.tracks.releases/list) | `auth validate`, `tracks`, every `--dry-run` |
| Commit an edit | [`edits.commit`](https://developers.google.com/android-publisher/api-ref/rest/v3/edits/commit) with `changesNotSentForReview` and `changesInReviewBehavior` | frk sends `ERROR_IF_IN_REVIEW` unless `--cancel-in-review` |
| Listing text: title, short and full description, video | [`edits.listings`](https://developers.google.com/android-publisher/api-ref/rest/v3/edits.listings) | `frk publish google listing pull / diff / apply` |
| Default language and contact email, phone and website | [`edits.details`](https://developers.google.com/android-publisher/api-ref/rest/v3/edits.details) | `listing` (`store/google/details.yaml`) |
| Countries a track reaches | [`edits.countryavailability.get`](https://developers.google.com/android-publisher/api-ref/rest/v3/edits.countryavailability) (read only) | not used yet |
| Screenshots and graphics | `edits.images` (list, upload, delete) | not yet (#22) |
| Testers (Google Groups) | `edits.testers` (get, update, patch) | not yet |
| Data safety form | [`applications.dataSafety`](https://developers.google.com/android-publisher/api-ref/rest/v3/applications/dataSafety): **write only**, as CSV | not yet: the form can't be read back, so frk can't show a diff |

Edits matter: Google's [edits guide](https://developers.google.com/android-publisher/edits)
says that creating an edit invalidates any other edit the same user has open.
So frk opens edits only to change something, after confirmation. Read-only
commands use `applications.tracks.releases.list` instead. The exception is
`listing pull` and `listing diff`: Google offers no other way to read
listings, so these commands say when they open a temporary edit.

## What stays in Play Console

For these tasks, the API documents no method at all, or none that can read
the answer back. Each entry gives:

- **API**: the official method, if any, and what it supports: none,
  write-only (can send, can't read back, so frk can't confirm it) or
  read-only. Every frk call uses the same OAuth scope (`androidpublisher`);
  the service account also needs the Play Console permission that page
  requires.
- **Scope**: what the answer belongs to.
- **Applies**: when the task applies. Otherwise, check it in Play Console and
  record `not_applicable`.
- **Where**: the Play Console path. Play Console has no stable public deep
  links for these pages (its URLs carry your developer and app numbers, which
  the API doesn't give), and its menus move, so search for the last part.

`frk publish google check --json` reports the same fields for each task
(`api_access`, `api_method`, `api_reference`, `scope`, `applies_when`,
`console_path`, `why_manual`).

| Task (`answers.yaml` key) | API | Scope | Applies | Where |
| --- | --- | --- | --- | --- |
| Privacy policy URL (`privacy_policy`) | none (not a field of AppDetails or Listing) | app | every app | Policy and programs → App content → Privacy policy |
| App access (`app_access`) | none | app | every app; give sign-in details if any part needs an account | … → App content → App access |
| Ads (`ads`) | none | app | every app | … → App content → Ads |
| Content rating, IARC (`content_rating`) | none; the rating comes from the questionnaire, per country | app | every app | … → App content → Content rating |
| Target audience and content (`target_audience`) | none | app | every app | … → App content → Target audience and content |
| Data safety (`data_safety`) | [`applications.dataSafety`](https://developers.google.com/android-publisher/api-ref/rest/v3/applications/dataSafety): **write-only** (CSV); frk doesn't send it yet | app | every app | … → App content → Data safety |
| News apps (`news_app`) | none | app | the app publishes news | … → App content → News apps |
| Health apps (`health_apps`) | none | app | the app has health features | … → App content → Health apps |
| Financial features (`financial_features`) | none | app | every app, even "no financial features" | … → App content → Financial features |
| Government apps (`government_apps`) | none | app | the app is made by or for a government | … → App content → Government apps |
| Sensitive permissions (`permissions`) | none | each release that adds one | the bundle requests a sensitive permission (background location, SMS, call log, all files, …) | … → App content → Sensitive permissions |
| Category and tags (`category`) | none | app | every app | Grow users → Store presence → Store settings |
| Price and countries (`pricing_distribution`) | price: none; countries: [`edits.countryavailability.get`](https://developers.google.com/android-publisher/api-ref/rest/v3/edits.countryavailability/get), **read-only**, not used by frk yet | price: app; countries: each track | every app | Monetise with Play → App pricing; each track's Countries/regions |
| First upload of a new app | none: the API works only for apps that already exist | app | new apps | Play Console |

## Recording what you've done

frk can't see the answers in Play Console, so `frk publish google check`
treats each task as outstanding until you record it yourself:

```yaml
# store/google/answers.yaml: your own record; frk does not send it anywhere.
schema_version: 1
tasks:
  privacy_policy: {status: done, matrix: 1, value: "https://example.com/privacy"}
  content_rating: {status: done, matrix: 1, note: "rated PEGI 3, 2026-12-01"}
  news_app: {status: not_applicable, matrix: 1}
```

- `status` is `done` (you completed it in Play Console) or `not_applicable`.
  A task missing from the file is outstanding; frk never assumes.
- `matrix` is the matrix version you checked against. When Google changes
  these requirements, this document and frk move to a new version. Records
  made against an older version are then **stale** and must be checked again.
- `value` is allowed only where frk can check it (today, the privacy policy
  URL, which must be an `https://` address). `note` is free text for you.
- frk never fills in a declaration or answers a questionnaire for you.

### Where an answer's status comes from

`check` shows this for each recorded task (`source` in `--json`):

- **attested**: you recorded it; frk can't check it. This covers most tasks.
- **validated**: you recorded a value and frk checked it locally (the privacy
  policy URL). Play Console may still hold something else.
- **API-confirmed**: Google's API confirmed it. No Play Console task supports
  this today, so frk never reports it. Data safety is write-only and the
  countries are read-only, and frk uses neither yet.

Answers are read strictly. An explicit `false`, `yes`, a missing `matrix`
or an unknown setting is refused, not read as `not_applicable`. An
`answers.yaml` written by a newer frk (a higher `schema_version`) is refused
rather than misread.

## Keeping this current

Each matrix version records the date it was checked. When Google's reference
gains or loses a method for any task above, update this page and
`lib/src/publish/play_capabilities.dart`, and bump the version.
