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
(19 rows) and **Needs a look** (the four substitutions still awaiting teacher
sign-off and the unannounced task).

**Marks:**
- *In the app* - a real flow exists in this build and the row has a **Show me**
  button that switches to that tab or opens the screen.
- *Equivalent* - met with an agreed substitute (Telegram contact share for SMS,
  OSM for Google Maps, GSAP on the guide page for the animation library, a
  generated PDF ticket for Crystal Reports).
- *Outside the app* - needs an owner action (live OpenRouter call) or has not
  been announced (R-24).

## R-01 ERD (new)

`docs/architecture/erd.pdf` is a two-page vector PDF (A2 landscape) of the live
schema: 27 tables, 2 views, 45 foreign keys, drawn with the same layout data the
app renders. Page 1 is the diagram, page 2 lists every foreign key, the tables
by area and the verified counts (all 27 tables have RLS, 50 policies, 28
functions, 19 triggers).

Both the PDF and the in-app screen come from one source:
`docs/architecture/schema.json` -> `python scripts/generate_erd.py` ->
`docs/architecture/erd.pdf`, `erd.svg` and `assets/data/erd-layout.json`.
Regenerate after any migration and commit all three outputs. The app shows it
under **Course requirements -> ERD deliverable -> Show me**, with a **Diagram**
view (pinch/drag, fit button) and a **Tables** view that lists every column and
relationship.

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

- **R-05, R-10, R-15, R-20 substitutions**: the instructor must accept the
  substitutes; the cards say so.
- **R-23 live model call**: needs the user's own OpenRouter key on the device.
- **R-24**: the task has not been announced.
