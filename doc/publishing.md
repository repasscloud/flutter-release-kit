# Publishing to the stores

`frk build` and `frk release` are offline: they make verified, signed files and
never contact a store. Getting a release into a store is a separate step you
ask for, with `frk publish <provider>`:

- every command that would change something in a store supports `--dry-run`;
- production changes need a second confirmation;
- credentials come from the frk store ([storage.md](storage.md)) or, on CI,
  environment variables, and never reach the output.

What is available now, and what is coming in 0.3.0, is tracked in milestone
[v0.3.0](https://github.com/repasscloud/flutter-release-kit/milestones).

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
of the value. Screenshots and graphics are not handled yet (#22).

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
