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

For these, the API documents no method at all, or none that can read the
answer back. They are in Play Console under **App content** unless noted.
Play Console's menus move, so search for the section name.

| Task (`answers.yaml` key) | Where | Why it is manual |
| --- | --- | --- |
| Privacy policy URL (`privacy_policy`) | App content → Privacy policy | no field in AppDetails or Listing |
| App access (`app_access`) | App content → App access | no API |
| Ads (`ads`) | App content → Ads | no API |
| Content rating, IARC (`content_rating`) | App content → Content rating | no API |
| Target audience and content (`target_audience`) | App content → Target audience and content | no API |
| Data safety (`data_safety`) | App content → Data safety | write-only CSV API, not used by frk yet |
| News apps (`news_app`) | App content → News apps | no API |
| Health apps (`health_apps`) | App content → Health apps | no API |
| Financial features (`financial_features`) | App content → Financial features | no API |
| Government apps (`government_apps`) | App content → Government apps | no API |
| Sensitive permissions (`permissions`) | App content → Sensitive permissions | no API |
| Category and tags (`category`) | Store settings | no API |
| Price and countries (`pricing_distribution`) | App pricing; the production track's countries/regions | no API for price; countries read-only |
| First upload of a new app | Play Console | the API works only for apps that already exist |

## Recording what you've done

frk can't see the answers in Play Console, so `frk publish google check`
treats each task as outstanding until you record it yourself:

```yaml
# store/google/answers.yaml: your own record; frk does not send it anywhere.
schema_version: 1
tasks:
  privacy_policy: {status: done, matrix: 1}
  content_rating: {status: done, matrix: 1}
  news_app: {status: not_applicable, matrix: 1}
```

- `status` is `done` (you completed it in Play Console) or `not_applicable`.
  A task missing from the file is outstanding; frk never assumes.
- `matrix` is the matrix version you checked against. When Google changes
  these requirements, this document and frk move to a new version. Records
  made against an older version are then **stale** and must be checked again.
- frk never fills in a declaration or answers a questionnaire for you.

## Keeping this current

Each matrix version records the date it was checked. When Google's reference
gains or loses a method for any task above, update this page and
`lib/src/publish/play_capabilities.dart`, and bump the version.
