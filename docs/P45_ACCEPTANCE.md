# P45 - hosted key migration, Telegram schema, storage and release readiness

Date: 2026-12-05
App baseline: `96d7c73` -> executed at `47c8411` (`P45: resolve modern Supabase
keys in Edge Functions, apply Telegram migration`).
Docs baseline: `d3d442e`.

This report records what was actually executed against the hosted project
`psuzlyingfmstnyfvlnj`, what was only verified locally, and what remains an
owner action. Values that are secret are never reproduced here.

## 1. Modern Supabase API keys in Edge Functions

Problem: the four Edge Functions read only the legacy
`SUPABASE_ANON_KEY` / `SUPABASE_SERVICE_ROLE_KEY` names, so retiring the legacy
pair would have broken booking, cancellation and Telegram.

Change (`47c8411`):

- New `supabase/functions/_shared/supabase_keys.ts` resolves
  `SUPABASE_PUBLISHABLE_KEYS` / `SUPABASE_SECRET_KEYS` first, accepts the
  singular modern names, and keeps the legacy names as a documented fallback.
  Missing configuration returns `null` and every caller fails closed with
  `SERVER_MISCONFIGURED`.
- `book-trip`, `cancel-booking`, `telegram-challenge`, `telegram-webhook` use
  the resolver; no function name or value is logged.
- `_shared/supabase_keys_test.ts` covers modern-over-legacy precedence,
  singular modern names, object-valued dictionaries, malformed JSON fallback,
  fail-closed and whitespace-only values (7 tests).
- Every `supabase/functions/*/.env.example` now shows the modern dictionary
  shape with placeholders only.

Observed runtime proof after redeploy (synthetic account
`p45.probe2@example.test`, created and deleted inside this run; its bearer token
was never printed):

| Probe | Result |
|---|---|
| `POST book-trip` valid JWT, placeholder trip | `400 {"code":"INVALID_REQUEST"}` (function body ran) |
| `POST cancel-booking` valid JWT, random booking id | `404 {"code":"NOT_FOUND"}` |
| `GET cancel-booking` | `405 {"code":"METHOD_NOT_ALLOWED"}` |
| `POST telegram-challenge` valid JWT `{"action":"cancel"}` | `200 {"cancelled":0}` |
| `POST telegram-challenge` valid JWT create | `503 {"code":"TELEGRAM_NOT_CONFIGURED"}` |
| `POST telegram-challenge` no bearer | `401` |
| `POST telegram-webhook` no secret header | `500 SERVER_MISCONFIGURED` (secret not set yet) |

`SERVER_MISCONFIGURED` never appeared for the resolved-key path, which is the
observation that the resolver finds a usable key pair on the host.

Deployed versions: `book-trip` v2, `cancel-booking` v2,
`telegram-challenge` v1, `telegram-webhook` v1.

## 2. Telegram phone verification schema and bot

`20261120000001_telegram_phone_verification` was applied through the approved
MCP migration path. It created `public.phone_verifications` and
`public.telegram_webhook_updates` with RLS enabled, one partial unique index per
active challenge, one partial unique index per verified Telegram identity,
read-own policy for `authenticated`, and `anon` fully revoked. The P45 review
also revoked `insert/update/delete` from `authenticated` so the app can only
read its own rows; writes stay service-role only through the functions.

Verified hosted state:

| Check | Result |
|---|---|
| `phone_verifications` exists, RLS on | yes |
| `telegram_webhook_updates` exists, RLS on | yes |
| `phone_verifications` policies | 1 (`select` own) |
| `anon` can select either table | no (`42501 permission denied`) |
| `authenticated` can select `phone_verifications` | yes |
| `authenticated` can insert `phone_verifications` | no |
| rows in either table after the probes | 0 / 0 |

Bot: `@railmate_bd_verify_bot` ("RailMate BD Phone Verification") was created
through BotFather in the owner's signed-in Telegram Web session. Description and
`/start` command were set from the reviewed copy and group joining was disabled.
The token was moved from the BotFather chat straight into the Supabase Edge
Function secrets; it was never printed, logged or written to disk.

Secrets now stored: `TELEGRAM_BOT_TOKEN`, `TELEGRAM_BOT_USERNAME`
(`railmate_bd_verify_bot`), `TELEGRAM_WEBHOOK_SECRET` (32 random bytes).

Webhook: registered against
`https://psuzlyingfmstnyfvlnj.supabase.co/functions/v1/telegram-webhook` with
`allowed_updates=["message"]` and the shared secret. `getWebhookInfo` reports the
expected URL, `pending_update_count=0` and no `last_error_message`.

Live negative and positive probes:

| Probe | Result |
|---|---|
| webhook, no secret header | `401 {"code":"UNAUTHORIZED"}` |
| webhook, wrong secret | `401 {"code":"UNAUTHORIZED"}` |
| webhook, correct secret, empty body | `400 {"code":"INVALID_UPDATE"}` (auth passed) |
| challenge create, synthetic user | `200`, `deep_link` host `t.me`, path `/railmate_bd_verify_bot`, 42-char start param |
| challenge cancel | `200 {"cancelled":1}` |
| real Telegram `/start` update | processed once, bot replied in chat, `telegram_webhook_updates` row `completed`, duplicate-safe |

One honest timing detail, checked in the logs rather than guessed: the challenge
was created at `06:07:31Z` and the human tap on **START** arrived at `06:19:50Z`,
so the 5-minute `CHALLENGE_TTL_MS` had already elapsed. The webhook resolved the
challenge by token hash, found it expired, and correctly answered "This
verification link has expired or is not valid. Open the RailMate BD app and tap
Verify with Telegram again." That is the intended expiry path, not a payload
loss: a fresh challenge tapped within 5 minutes is the remaining acceptance
step. The contact-sharing step was deliberately not exercised, so no phone
number was stored and `auth.users.phone_confirmed_at` was not touched.

The full E.164 value is retained server-side because the webhook must validate
and canonicalize the shared number and derive the mask; no client grant exposes
it.

## 3. Migration ledger normalisation

Two ledger entries did not match the repository filenames.

1. `20261103000001_realtime_publication` had its effect live (the
   `supabase_realtime` publication contains `posts`, `post_comments`,
   `post_reactions`, `post_attachments`, `post_ratings`) but had no history row.
   The row was added with `name = realtime_publication` after comparing the
   committed SQL against `pg_publication_tables`.
2. `20261120000001_telegram_phone_verification` was applied through the MCP
   tool, which stamped a timestamp version. The row was then pointed at the
   committed version so the repository and the ledger agree.

No schema was reapplied and no history row was invented for an effect that is
not present. The `supabase_migrations.schema_migrations` ledger now matches the
files in `supabase/migrations/` for both entries.

## 4. Storage

`post-media` is private, 25 MiB per-file limit. Hosted state at review time:

| Measure | Value |
|---|---|
| buckets | 1 (`post-media`) |
| rows in `storage.objects` | 0 |
| `post_attachments` rows | 0 |
| `posts.image_path` non-null | 0 |
| `posts` rows | 0 |

There is therefore no metadata-visible object to compare against
`post_attachments.storage_path`; nothing was deleted. The previously reported
~27 MB of possible orphan bytes are not addressable through the Storage API or
the dashboard because no `storage.objects` row remains - only raw bucket bytes
could still exist. No SQL was run against `storage.objects`. Reclaiming any
such bytes is a project-level storage action for the owner, and it cannot lose
data because both the metadata rows and the referencing tables are empty.

## 5. Local gates at `47c8411`

| Gate | Result |
|---|---|
| `flutter analyze` | No issues found |
| `flutter test` | 912 passed |
| `deno check` (4 functions) | pass |
| Deno tests (`supabase_keys`, `telegram`, webhook handler) | 40 passed |
| `deno fmt --check` (new resolver files) | pass |
| site `node --test` | 23 passed |
| CI `Flutter CI - main only` run 47480147262 | success |

Emulator: `flutter build apk --debug` from the `1.0.0+30` tree installed on
`RailMate_API36` (`versionCode=30`, `versionName=1.0.0`) and launched to the
unauthenticated home screen (`docs/qa/p45/emulator-launch.png`).

### 5.1 Signed-in smoke run on the published binary

Because the artifact the owner installs is the signed x86_64 split, the P45 pass
also ran a signed-in smoke on that exact binary rather than on the debug build.
The installed `base.apk` was pulled back off the emulator and hashed:

`sha256 f99614227ed4b887b46bec593863648ae6a04a36a99a383c72666c90fc257547` =
`./RailMate-BD-1.0.0-x86_64.apk` in the release `SHA256SUMS.txt`. So every
screenshot below comes from the published, signed artifact, not a rebuild.

A throw-away account (`p45.signin@example.test`, created and deleted in this run,
never the owner's credentials) was used on `RailMate_API36`:

| Surface | Observed | Evidence |
|---|---|---|
| Onboarding | three pages, `DEMONSTRATION ONLY` footer, Skip | `signed-home.png` after login |
| Log in | email + password, real Supabase session | session reached the home tab |
| Home | official-timetable card marked "not live status", academic demo booking, "Not an official Bangladesh Railway booking" | `docs/qa/p45/signed-in/signed-home.png` |
| Station guide | list → Dhaka detail with facilities, static coordinates, demo helpline | `docs/qa/p45/signed-in/signed-station-guide-detail.png` |
| Interactive guide | Leaflet/OpenStreetMap tiles render in the WebView with zoom, a pinned marker popup "Dhaka (DAC) DEMONSTRATION ONLY" and OSM attribution | `docs/qa/p45/signed-in/signed-station-guide-map.png` |
| Profile | `Email verified`; phone section states "Telegram contact sharing - no SMS is sent", "Not verified yet", with the `Verify with Telegram` action | `docs/qa/p45/signed-in/signed-profile.png` |

This is a UI/session observation on the emulator, not the 26-item physical-phone
acceptance. The Telegram tap itself was not exercised here (see section 2).

## 6. Published release v1.0.0+30

Owner authorized publication on 2026-12-05. `release.yml` was dispatched with
`build_number=30` from `375404b` (run `47481425745`, success) and created the
public release `v1.0.0+30`. `v1.0.0+29` and all earlier releases are untouched.

| Check | Observed |
|---|---|
| Release state | `v1.0.0+30`, not draft, not prerelease |
| Assets | 8: universal + 3 split APKs, AAB, `SHA256SUMS.txt`, `release-manifest.json`, `PROVENANCE.md` |
| Universal APK SHA256 | `57e0a16718b8de9d0cf4ce0638a8160551aab1e13f52791903986de9905cb1ad` (matches GitHub digest and `SHA256SUMS.txt`) |
| Bundle | `bd.railmate.railmate_bd`, `versionName=1.0.0`, universal `versionCode=30`, minSdk 24, targetSdk 36 |
| Signature | `apksigner verify --min-sdk-version 24` passes; certificate SHA-256 `37c67c4c…f2f155` - same release certificate as `+28`/`+29` |
| Embedded config | APK contains `psuzlyingfmstnyfvlnj.supabase.co`; no `service_role` string |
| Manifest commit | `375404b371b52c6522d6862fe1b1df5b2bead2e6` |
| Install | signed `x86_64` split installs on `RailMate_API36` and launches to onboarding (`docs/qa/p45/signed-plus30-launch.png`) |

The split APKs report ABI-offset version codes (x86_64 `4030`); the universal
APK, which is what the owner installs, is `30`.

## 7. Remaining owner actions

1. Run the one acceptance step that needs a real personal number: open the app
   with a throw-away test account, start a verification, and tap **Share my phone
   number** only when you consent to that number being stored in the protected
   verification record. Nothing else in the Telegram lane is pending.
2. Legacy JWT keys: the Dashboard has a project-wide `Disable JWT-based API
   keys` button, but it cannot be used yet. `vars.SUPABASE_ANON_KEY` still holds
   the legacy anon JWT: the deployed Pages `assets/config.js` ships it, and the
   signed `+30` universal APK carries both key forms but `AppConfig` reads the
   `SUPABASE_ANON_KEY` define first, so it authenticates with the legacy JWT.
   Disabling now would break the live site and the published build. Retirement
   needs a coordinated change - ship the site and a new release against the
   publishable key, then disable. The four functions already prefer the modern
   dictionaries.
3. Leaked-password protection is **plan-blocked**: the dashboard toggle exists
   (Auth -> Providers -> Email) but saving it returns "available on Pro Plans and
   up". The project stays on the free plan with the toggle off; nothing was
   persisted. Captcha protection was inspected and left off.
4. Keep `backup_prewipe_20261202` unless an explicit drop decision is made.
5. Physical phone acceptance (26 checks).

## 8. What this report does not claim

- No real contact sharing ran, so R-05 stays PARTIAL and no phone number was
  stored; teacher acceptance is still required.
- No physical phone run: the 26-item checklist is untouched.
- No OpenRouter provider call.

Signed `v1.0.0+30` is published from `375404b`; publication does not upgrade any
requirement row by itself.
