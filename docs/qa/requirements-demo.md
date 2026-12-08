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
(16 rows), **In the repo** (3 rows: Sass, git history, CI) and **Needs a look**
(the four substitutions still awaiting teacher sign-off and the unannounced
task).

**Marks:**
- *In the app* - a real flow exists in this build and the row has a **Show me**
  button that switches to that tab or opens the screen. Screens open on top of
  the checklist, so Back returns to it; a tab switch leaves a **Checklist**
  action in the snack bar.
- *In the repo* - satisfied by the repository rather than a screen; the card
  names the exact path (compiled Sass files, git history, Actions runs).
- *Equivalent* - met with an agreed substitute (Telegram contact share for SMS,
  OSM for Google Maps, GSAP on the guide page for the animation library, a
  generated PDF ticket for Crystal Reports).
- *Outside the app* - still needs an owner action or has not been announced
  (R-24).

## R-01 ERD

`docs/architecture/erd.pdf` is a seven-page vector PDF (A2 landscape) of the
live schema: 27 tables, 2 views, 45 foreign keys.

- **Page 1, schema map.** One card per area listing its tables and column
  counts, five labelled arrows for the keys that reach accounts/auth, a table
  of all eight area-to-area key pairs, and the counts read from the live
  catalog (27/27 tables with RLS, 50 policies, 47 functions, 23 triggers).
- **Pages 2-6, one area each.** Every column, with PK/UQ marks; keys inside the
  area are drawn as orthogonal connectors routed through the gutter, so no line
  crosses a table. Keys that leave the page are listed at the bottom.
- **Page 7.** All 45 foreign keys, a table inventory, the schema facts and how
  to read the diagram.

Both the PDF and the in-app screen come from one source:
`docs/architecture/schema.json` -> `python scripts/generate_erd.py` ->
`docs/architecture/erd.pdf`, `erd.svg` and `assets/data/erd-layout.json`. The
app replays the PDF's own drawing operations, so the two cannot drift.
Regenerate after any migration and commit all three outputs. The app shows it
under **Course requirements -> ERD deliverable -> Show me**, with a page
selector (Map, Accounts, Rail, Journey Board, Moderation, Verification, All
keys), a **Diagram** view (pinch/drag, fit button) and a **Tables** view that
lists every column and relationship.

## R-09 video player fix

A bare `loadRequest(embedUrl)` of a YouTube/Vimeo embed answered **Error 153**
because the hosting document had no HTTP Referer (the guide page runs from
`file:///android_asset`). `BoardProviderEmbed` now loads a generated wrapper
page (`lib/features/board/media/provider_embed_html.dart`) with an `https` base
URL (the project's public GitHub Pages origin) and
`referrerpolicy="strict-origin"`, so the iframe request carries the origin as
its Referer. The iframe is sandboxed without `allow-top-navigation`, the WebView
refuses any navigation away from the wrapper, and the widget keeps an **Open in
browser** fallback plus a one-line hint under the player.

Verified in desktop Chromium: the same embed URL opened directly as a
top-level document answered **Error 153**, while the wrapper page served from
an `http` origin loaded the player and reported the video title. **Not yet
re-checked on the demo phone** - run one tap-to-play on the next signed build.

The station guide keeps its bundled, licensed WebM clip, which needs no
network and plays from the asset directory. Links inside the guide page (the
OSM attribution, the Wikimedia credit) open in the external browser instead of
replacing the guide WebView.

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

## Demo data window

The hosted timetable is seeded from today through **2027-12-31** by
`refresh_demo_horizon(389)` (32 services, ~12k trips, ~480k seats per full
seed; idempotent, never rewrites a trip or a booked seat). The picker's last
date is `kDemoTimetableEnd`, so every date the app offers is answerable.

To extend later: `select public.refresh_demo_horizon(<days until the new end>)`
as the owner/admin, then update `kDemoTimetableEnd` to match. Past trips are
kept, so existing bookings stay valid.

## Board freshness

Realtime only carries changes made while the client socket is connected; it
does not replay what happened while the app was backgrounded. The shell now
re-reads the newest board page on app resume and when the reader returns to
the Board tab (10-second freshness window, single-flight). Reaction and rating
counts get the same authoritative re-read, and an already-open comment thread
re-reads its first page (silently, keeping the rows on screen). The refresh is
stale-while-revalidate: the current rows stay mounted while the new page is in
flight, so an open comment section stays expanded and a failed refresh shows
its banner over the honest stale rows instead of blanking the feed. A post
created from another account or on the public site therefore appears without a
manual pull-to-refresh. Regression tests:
`test/app/board_feed_freshness_test.dart`, the `resume freshness signal` group
in `test/board/comment_section_test.dart`, and the refresh-keeps-rows tests in
`test/board_f13_test.dart`.

## Booking honesty

* **Local time.** `trips.departure_at` is `timestamptz`; `Trip.fromMap` now
  converts to device-local once, so an 06:40 Dhaka train no longer renders as
  "12:40 AM". The search range is sent as explicit UTC instants, so the day
  boundary is the passenger's midnight, not UTC midnight.
* **Departed trains are labelled, not bookable.** A card whose departure has
  passed shows a `Departed` chip at reduced opacity; tapping it explains the
  departure time instead of opening seat selection. The server already
  refuses these trips (`TRIP_UNAVAILABLE`), so the UI no longer walks the
  passenger through payment to fail at the end.
* **Real failure reasons.** `functions.invoke` surfaces the Edge JSON body on
  `FunctionException.details`; `bookingErrorCode(status, details)` maps it to
  the real code (`SEAT_UNAVAILABLE`, `TRIP_UNAVAILABLE`,
  `IDEMPOTENCY_CONFLICT`, `RATE_LIMITED`, `UNAUTHORIZED`), each with its own
  sentence. Previously every 409 became "check your connection". Unit tests:
  `test/booking/booking_error_code_test.dart`.
