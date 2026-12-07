# Demo surface for the 24 course requirements

Added 2026-12-07 so the instructor can see every required feature from inside
the app instead of reading source code during the demo.

## Where to tap

- **Home** → first card, **Course requirements** (above the official timetable
  card).
- **Profile** → **Course requirements (demo guide)** row. The card also appears
  on the signed-out profile, so no credentials are needed to show the list.

Each row states what the handout asked for, how this build answers it, where to
tap and an honest caveat. The chips filter to **All 24**, **In the app**
(18 rows) and **Needs a look** (the ERD PDF, the four substitutions still
awaiting teacher sign-off, and the unannounced task).

**Marks:**
- *In the app* - a real flow exists in this build and the row has a **Show me**
  button that switches to that tab or opens the screen.
- *Equivalent* - met with an agreed substitute (Telegram contact share for SMS,
  OSM for Google Maps, GSAP on the guide page for the animation library, a
  generated PDF ticket for Crystal Reports).
- *Outside the app* - not an app screen (ERD PDF), needs an owner action (live
  OpenRouter call), or not announced (R-24).

## R-09 video player fix

A bare `loadRequest(embedUrl)` of a YouTube/Vimeo embed answered **Error 153**
because the hosting document had no HTTP Referer (the guide page runs from
`file:///android_asset`). `BoardProviderEmbed` now loads a generated wrapper
page (`lib/features/board/media/provider_embed_html.dart`) with an `https` base
URL (the project's public GitHub Pages origin) and
`referrerpolicy="strict-origin"`, so the iframe request carries the origin as
its Referer. The widget also shows a loading spinner and keeps an **Open in
browser** fallback under the player.

Verified in desktop Chromium: the same embed URL opened directly as a
top-level document answered **Error 153**, while the wrapper page served from
an `http` origin loaded the player and reported the video title. **Not yet
re-checked on the demo phone** - run one tap-to-play on the next signed build.

The station guide keeps its bundled, licensed WebM clip, which needs no
network and plays from the asset directory.

## Nav icons

All four bottom-nav glyphs come from Flutter's bundled **Material Icons** font
(`uses-material-design: true`), not a third-party icon pack. Home was a
magnifier (a search affordance that duplicated the search field); it is now a
house, so the tab reads Home / Bookings / Board / Profile at a glance.

## Still open

- **R-01 ERD PDF**: not in this repository. The schema to draw is the live one
  created by `supabase/migrations/` (27 tables, 2 views in `public`). Keep the
  PDF in the submission folder.
- **R-05, R-10, R-15, R-20 substitutions**: the instructor must accept the
  substitutes; the cards say so.
- **R-23 live model call**: needs the user's own OpenRouter key on the device.
- **R-24**: the task has not been announced.
