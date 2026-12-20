# Publishing to the stores

`frk build` and `frk release` are offline: they make verified, signed files and
never contact a store. Getting a release into a store is a separate step you
ask for, with `frk publish <provider>`:

- every command that would change something in a store supports `--dry-run`;
- production changes need a second confirmation;
- credentials come from the frk store ([storage.md](storage.md)) or, on CI,
  environment variables, and never reach the output.

In 0.3.0, Google Play is covered: uploads, promotion, staged rollouts, the
store listing text and release notes, and a readiness check. App Store
Connect has an access check; uploads arrive in 0.4.0. Screenshots and
graphics are not handled yet (#22). For the release steps around these
commands, see [RELEASING.md, part 6](RELEASING.md#part-6--uploading-to-google-play).

## Google Play

### One-time setup

1. **Service account.** In [Google Cloud](https://console.cloud.google.com/),
   pick or create a project, then IAM & Admin → Service accounts → Create
   service account. It needs no Google Cloud roles. Open it → Keys → Add key →
   JSON, and download the key.
2. **Enable the API.** In the same project, enable the
   [Google Play Android Developer API](https://console.cloud.google.com/apis/library/androidpublisher.googleapis.com).
3. **Play Console access.** In [Play Console](https://play.google.com/console)
   → Users and permissions → Invite new users, invite the service account's
   email address, and give it access to your apps. Google Cloud IAM roles do not
   grant this; only Play Console does. New permissions can take a while to
   apply.
4. **Keep the key in the frk store**, and tell the app which team it belongs
   to:
   ```sh
   frk keys import google --team acme ~/Downloads/<key>.json
   ```
   ```yaml
   # release.yaml
   android:
     application_id: com.example.app
     play:
       team: acme                 # ~/.config/frk/teams/acme/google/
       # service_account: x.json  # only when that folder holds several keys
   ```
   Then delete the downloaded copy, after saving it in your password manager.
5. **Check it:**
   ```sh
   frk publish google auth validate
   ```

The very first upload of a brand-new app must be made in Play Console; the API
only works for apps that already exist there.

### Seeing what is live

```sh
frk publish google tracks
```

lists the releases on each track, with their version codes and review state,
without changing anything (`--track <name>` adds a custom track).

### Uploading a release

```sh
frk release v1.4.0                         # offline: build, sign, record
frk publish google upload --dry-run        # read-only: verify and show the plan
frk publish google upload                  # internal track
frk publish google upload --track production --rollout 10
```

Later, without uploading again:

```sh
frk publish google promote --from internal --to production --rollout 10
frk publish google rollout --percent 50     # production by default
frk publish google rollout --halt           # stop it reaching more users
frk publish google rollout --complete       # everyone
```

Production always needs a second confirmation: typing the application ID, or
`--confirm-production <application-id>` on CI.

### Store listing

The listing text lives in the repository, so changes can be reviewed like
code:

```
store/store.yaml                           schema_version: 1
store/google/details.yaml                  default_language, contact_email, contact_phone, contact_website
store/google/<language>/listing.yaml       title (30), short_description (80), video
store/google/<language>/full_description.txt   up to 4000 characters
store/google/<language>/release_notes.txt      "What's new" for the next upload, up to 500
store/google/.last-pull.json                   what Google Play had at the last pull (commit it)
```

```sh
frk publish google listing pull     # start from what is live (local files only)
frk publish google listing diff     # after editing store/
frk publish google listing apply    # confirm with the application ID
```

A field or language missing from `store/` is not managed by frk, so its
Google Play value is kept. To stop managing something, delete it locally;
nothing is removed remotely. To remove the optional contact website or phone
from Google Play, set it to `""`. Text files end with one newline that is not part
of the value. Screenshots and graphics are not handled yet (#22). Listing
fields frk doesn't manage are reported by `pull` and `diff` and kept as they
are.

Release notes belong to a release, not the listing. `pull` fills
`release_notes.txt` from the newest release on any track, as a starting
point. `upload` sends every language's file when `--release-notes` isn't
given, and `promote` keeps the release's own notes. `diff` and `apply` don't
touch release notes.

`.last-pull.json` holds, for each value, a hash (not the text) of what Google
Play had the last time `store/` and Google Play agreed on it, after a `pull`
or an `apply`. A value frk skipped or kept keeps its earlier hash, so the
difference stays visible until it is settled. With it, `diff` marks a value
that was changed in Play Console since then with `!`:

- **Stale** (`store/` still has the old value): `apply` leaves it alone
  instead of undoing the change. `pull` again to take it.
- **Conflict** (`store/` was edited too): `apply` refuses, until you pull and
  redo the edit, or pass `--force` to send `store/`'s version.

### Before the first release

```sh
frk publish google check
```

lists what frk still needs, and the Play Console tasks (content rating, data
safety, and so on) that Google's API can't do. See
[play-capabilities.md](play-capabilities.md) for what the API covers and how
to record the tasks you have done.

### On CI

Write the key to a private temporary file outside the checkout and set
`FRK_PLAY_SERVICE_ACCOUNT` to its path, or pass `--credentials <path>`.

### What `auth validate` checks

It signs in with the service account (a JWT signed in memory, exchanged for a
short-lived access token that is never printed) and reads the app's production
releases. It opens no edit (a new edit would cancel one this account already
has open), so nothing in Play Console changes. A pass shows the account can see the app; whether it
may release depends on its Play Console permissions, which the API doesn't
report.

## App Store Connect

Uploading and submitting iOS and macOS builds arrives in 0.4.0 (#36). For now,
frk can check that your App Store Connect API key works.

### One-time setup

1. In App Store Connect, open **Users and Access → Integrations → App Store
   Connect API → Team Keys**, and generate a key. Choose **App Manager** if
   frk is to submit for review later; **Developer** can upload but not
   submit. Use a separate key for CI, so it can be revoked on its own.
2. Note the **Key ID** (in the key's row) and the **Issuer ID** (at the top of
   the page). The issuer ID is a UUID; it is not your Apple Developer Team ID.
3. Download the key. Apple allows this only once. Keep it where Apple's own
   tools look for it:

   ```sh
   mkdir -p ~/.appstoreconnect/private_keys
   chmod 700 ~/.appstoreconnect/private_keys
   mv ~/Downloads/AuthKey_<KEY_ID>.p8 ~/.appstoreconnect/private_keys/
   chmod 600 ~/.appstoreconnect/private_keys/AuthKey_<KEY_ID>.p8
   ```

   On Windows, use `%USERPROFILE%\.appstoreconnect\private_keys\`.
4. Tell frk which key to use, in either of two ways:
   - **Environment variables** (the same names fastlane and many scripts use):
     `APP_STORE_CONNECT_KEY_ID`, `APP_STORE_CONNECT_ISSUER_ID`, and optionally
     `APP_STORE_CONNECT_KEY_PATH` if the `.p8` is somewhere else.
   - **The frk store**, shared by every app of a team. Create
     `~/.config/frk/teams/<team>/apple/asc.yaml`:

     ```yaml
     key_id: ABC123DEFG
     issuer_id: 00000000-0000-0000-0000-000000000000
     # key_path: ~/elsewhere/AuthKey_ABC123DEFG.p8   (optional)
     ```

     and point the app at it in `release.yaml`:

     ```yaml
     ios:            # or macos:
       app_store:
         team: acme
         bundle_id: com.example.app
     ```

   Environment variables win when both are set.
5. Check it:

   ```sh
   frk publish apple auth validate
   ```

### What `auth validate` checks

frk signs a 20-minute ES256 token in memory and lists apps with it, filtered to
`bundle_id` when one is set. It reuses the token until a minute before it
expires, then signs a new one, and follows App Store Connect's next-page links
(up to 25 pages of 200 apps) until it finds that exact bundle ID. It follows
links only to App Store Connect's own address, so the token goes nowhere else.
Nothing in App Store Connect changes. The token and the private key are never
printed. frk refuses a key file that other users can read.

Rate limits are retried with Apple's `Retry-After`, then reported; the limit
is per key, so other tools using the same key count too. A network failure is
reported as such, separately from a refused key.

A pass shows that the key works and can see the app. Whether it may submit for
review depends on its role, which the API doesn't report. If Apple refuses the
token, the usual causes are a revoked key, the Team ID used as the issuer ID,
or a wrong clock.

### On CI

Set the three `APP_STORE_CONNECT_*` variables. Write the key to a private (600)
temporary file outside the checkout, point `APP_STORE_CONNECT_KEY_PATH` at it,
and delete it when the job ends.
