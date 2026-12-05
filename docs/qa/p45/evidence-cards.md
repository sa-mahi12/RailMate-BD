# Teacher evidence cards - R-05 and R-10

Prepared 2026-12-05 for the 24-row acceptance matrix. These cards summarise what
an instructor can check; only the instructor can mark either row PASS.

## R-05 - Email and phone verification

**What was built**

- Email: Supabase email OTP/recovery flow, historically demonstrated (P39/P40,
  Mailjet dispatch observed; inbox delivery is the student-side evidence).
- Phone: a Telegram contact-sharing alternative to SMS OTP. Method stored is
  `telegram_contact`; `auth.users.phone_confirmed_at` is never written. No SMS is
  sent and no fake OTP exists.

**How it works**

1. A signed-in user taps **Verify with Telegram** in Profile.
2. `telegram-challenge` (JWT-verified) creates a 5-minute challenge; only the
   SHA-256 of a 32-byte token is stored. The deep link is
   `https://t.me/railmate_bd_verify_bot?start=<token>`.
3. Telegram's bot receives `/start`, binds the sender's Telegram identity to the
   pending challenge, and shows a native **Share my phone number** button
   (`request_contact: true`).
4. Only a contact card the sender owns is accepted; a typed number is rejected.
   The server canonicalises to E.164, stores the masked form for display, and
   records `verified_at`.
5. The app shows **Phone verified** with the masked number; another RailMate
   account cannot read it and a Telegram identity cannot bind twice.

**Hosted state (verified 2026-12-05)**

- Tables `phone_verifications` and `telegram_webhook_updates`, RLS on, `anon`
  revoked, `authenticated` read-own only.
- Functions deployed; bot `@railmate_bd_verify_bot`; webhook registered with
  `pending_update_count=0` and no last error.
- Webhook authentication: missing/wrong secret `401`, correct secret with an
  empty body `400 INVALID_UPDATE`; a real `/start` update was processed exactly
  once and the bot replied.
- Negative paths unit-tested: typed number, foreign contact, group chat, wrong
  Telegram identity, second account binding, duplicate update, cancelled/expired
  challenge, transient failure retry.

**What is not yet done**

- The acceptance tap that shares a real personal number was not performed, so no
  verified row exists yet and no phone number is stored.
- Instructor acceptance of substituting Telegram contact-sharing for SMS.

## R-10 - Map (Google Maps requested, Leaflet/OSM delivered)

**What was built**

- The Station Guide embeds a Leaflet/OpenStreetMap map, bundled with the page and
  rendered in the app's WebView with tiles, markers, popups and a station switch.
- `web-guide/map-provider.js` is shipped byte-identical in the signed APK; the
  optional Google configuration path is unit-tested only.

**Why not Google Maps**

- No Google Maps API key and no billing approval exist.
- Maps JavaScript cannot be authorised for `file:///android_asset` (no usable
  referrer), and an unverified iframe would be a fabrication.
- OSM needs no key and works offline-first from the bundled assets.

**Observed**

- Emulator (`+26`, historical): Dhaka tiles, zoom, marker popup, station switch.
- Emulator (`+30`, 2026-12-05, signed x86_64 split whose SHA256 matches the
  published asset): list -> Dhaka detail -> interactive guide. Leaflet/OSM tiles
  rendered with zoom controls, a pinned marker popup "Dhaka (DAC) DEMONSTRATION
  ONLY" and "Leaflet | © OpenStreetMap" attribution, plus the static-coordinate
  disclaimer. Screenshot: `docs/qa/p45/signed-in/signed-station-guide-map.png`.

**What is not yet done**

- Instructor acceptance of the OSM/secure-origin substitution.

## R-21 - Modern frontend (context)

Signed `v1.0.0+30` installs and launches on the API 36 emulator; a signed-in pass
on the published x86_64 split (SHA256 `f9961422…c257547`, matching
`SHA256SUMS.txt`) covered onboarding, login, home, station guide detail, the
interactive Leaflet guide and the profile with the Telegram verification card
(`docs/qa/p45/signed-in/`). The 26-item physical phone checklist is still
unperformed because no phone is connected.

## R-23 - Generative AI (context)

BYOK flow is code-complete; no OpenRouter provider call was made because no spend
approval exists. Nothing in this report claims a live model response.
