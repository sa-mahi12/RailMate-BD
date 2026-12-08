# Evaluation APK — one-line edit, one signed APK

This is the short path for the class exercise (R-07 star rating). You change one
line on GitHub, run one workflow, download one APK, and install it over the
existing RailMate BD app. No local Flutter, Android Studio, command line,
AAB, release or credential entry is involved.

- **Edit this file:** https://github.com/sa-mahi12/RailMate-BD/edit/main/lib/features/board/ratings/star_row.dart
- **Workflow:** https://github.com/sa-mahi12/RailMate-BD/actions/workflows/evaluation-apk.yml
- **Release workflow (unchanged):** `.github/workflows/release.yml`

## Student steps

1. Open the edit link. On line 63 change only

   ```dart
   ? const Color(0xFF0E5A66)
   ```

   to

   ```dart
   ? Colors.amber
   ```

   Keep the `:` / `?` structure, the `onPressed`, the 1–5 range and everything
   else exactly as it is. Commit directly to `main` (the exercise does not use
   branches or pull requests).
2. Open **Actions → Evaluation — APK only → Run workflow** on `main`.
   Leave `build_number` empty.
3. When the run finishes, open it and download the **RailMate-Evaluation-APK**
   artifact. GitHub downloads a ZIP; extract `RailMate-BD-Evaluation-<n>.apk`.
4. Open the APK on the phone and install/update. It uses the same application
   ID and the same release signing key; the versionCode is higher than the
   installed build, so Android updates in place and keeps the app data and the
   signed-in session. Do **not** uninstall.
5. In the app: **Board → open a post → tap the stars.** Filled stars are now
   amber; the 1–5 tap, the average/count and realtime updates still work.

## What the workflow does

- Manual dispatch only, `main` only, serialized (`concurrency`) so two runs
  cannot pick the same versionCode. Read-only permissions: it creates no tag,
  release or repository change.
- Reuses the existing signing secrets (`ANDROID_KEYSTORE_BASE64`,
  `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`),
  decodes the keystore to a runner-local file, sets the `RAILMATE_*` variables
  Gradle expects, and deletes the file in an always-run step.
- Reuses the existing repository variables `SUPABASE_URL` and
  `SUPABASE_ANON_KEY` / `SUPABASE_PUBLISHABLE_KEY` (same precedence as
  `lib/core/config/app_config.dart`). A privileged `sb_secret_…` /
  service-role key is rejected before any build. Values are never printed.
- Runs `dart format` and `flutter analyze`, plus the focused rating/board tests
  (`test/board/rating_realtime_test.dart`,
  `test/board/post_engagement_realtime_test.dart`, `test/board_f13_test.dart`).
  The full suite remains in `flutter-ci.yml`.
- Builds exactly one `flutter build apk --release` (universal). No AAB, no
  split APKs.
- Verifies the package id, versionCode, that the certificate SHA-256 matches the
  newest published release APK, and that the Supabase host plus the client key
  are compiled into `libapp.so` (with no secret-key value). It does not print
  the key or the URL's credentials.
- Uploads `RailMate-BD-Evaluation-<n>.apk` as the artifact
  **RailMate-Evaluation-APK**, plus a small checksum/provenance artifact
  **RailMate-Evaluation-Manifest**.

## Version numbers

The workflow first picks a plain build number:

```
max(pubspec build number, highest release tag v*+N, previous evaluation build number) + 1
```

The previous build number is read from the `RailMate-Evaluation-Manifest`
artifact of the newest successful evaluation run, so repeated dispatches keep
increasing instead of colliding. A `build_number` override must be an integer
strictly higher than the newest known build and at most `2099997000`; otherwise
the run fails before building.

The APK's `versionCode` is `3000 + build_number`. That offset is deliberate:
the published release workflow also builds split APKs, where Flutter sets
`versionCode = 1000 x ABI + build` (build 33 arm64 = 2033, build 34 arm64 =
2034). A universal APK with the plain number (35, 36, …) would be a *downgrade*
on that phone and Android would reject it with
`INSTALL_FAILED_VERSION_DOWNGRADE`. `3000 + build_number` always out-ranks an
installed split build, so the exercise APK installs over the current app and
keeps its data.

Because evaluation builds publish no tags, the next **normal release** must use
a `build_number` higher than the evaluation's versionCode (for example 3037
after evaluation versionCode 3036), or the installed app will not be able to
update to it. The run summary prints the exact number to beat.

## What CI cannot prove

There is no Android device or emulator in GitHub Actions, so interactive boot
and sign-in are not executed there. The run summary says so. The owner installs
the artifact on the phone and checks launch, the signed-in session and the star
colour.

## Boundaries

- Evaluation builds are labelled as such; they are not production releases.
- No backend schema, RLS, Edge Function, SMTP, Telegram or OpenRouter change is
  made by this workflow.
- No secret value (service-role key, signing password, SMTP/Telegram token,
  personal OpenRouter key) is embedded in the APK, artifact, source or logs.
  OpenRouter remains BYOK on the device.
- The production release workflow, application ID and app behaviour are
  unchanged.
