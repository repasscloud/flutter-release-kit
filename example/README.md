# Example

A typical Flutter app with frk set up. See `release.yaml` in this folder.

```sh
dart pub global activate flutter_release_kit

cd my_app
frk init                      # writes release.yaml, adds /dist/ to .gitignore
frk init --gradle             # prints the signing snippet for android/app/build.gradle(.kts)
frk keys init android         # new per-app upload key in ~/.android-keys/my-app/
frk doctor                    # everything should be ✓

frk devices                   # what you can run on
frk run "Pixel 9"             # hot reload (starts the emulator if needed)
frk build --deploy "iPhone 17"

frk release v1.0.0 android --dry-run
frk release v1.0.0 android    # dist/v1.0.0/my-app-1.0.0+N.aab, release commit + tag
frk verify                    # re-check dist/v1.0.0 before uploading
frk install v1.0.0 "Pixel 9"  # try the exact release bundle on a phone
git push origin main v1.0.0

frk release patch android     # next time: v1.0.1, worked out from the last tag
```
