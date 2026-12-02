# P43 UI polish pass

Started 2026-12-01 after the database gate closed. Method: capture the real
surfaces first, measure, fix only what the measurements show, then re-measure the
same thing. No redesign on a hunch, and no claim of a fix that was not observed
afterwards.

Surfaces captured: the deployed site (`https://sa-mahi12.github.io/RailMate-BD/`,
index, timetable, post, profile) in the paired browser at 1000 px and again at
390 px and 360 px through a phone-width frame; the Android app on an API 36
emulator (debug APK, `v1.0.0+29` sources) as far as the sign-in gate.

## 1. Defects found and fixed

### 1.1 A portrait clip took the whole screen

| Surface | Measured before | After |
| --- | --- | --- |
| Site, 480x856 MP4 in a feed card | 711 x **1269** px | 711 x 434 px (`min(62vh, 440px)`, `object-fit: contain`) |
| Site, 1080x1920 clip | 711 x **1265** px | capped the same way |
| Site, 848x480 clip | 711 x 403 px | unchanged (below the cap) |
| App, `Image.network(width: infinity, fit: cover)` with no height bound | full width x own ratio (a 1080x1920 photo at 360 dp = 640 dp) | `ConstrainedBox(maxHeight: kBoardMediaMaxHeight)` = 420 dp |
| App, `AspectRatio(controller.value.aspectRatio)` video | full width x own ratio | capped at 420 dp |

Why it mattered: one attachment was taller than the viewport, so the post body,
its actions and the next post were pushed off screen. Nothing is cropped — the
site letterboxes with `contain` and the app caps the box, so a wide clip keeps
its natural height (measured 202.5 dp for 16:9 at 360 dp).

Evidence: `test/board/media_height_cap_test.dart` is a layout test, not a device
test — it seeds the image cache with a 1080x1920 bitmap and a 1600x900 bitmap, so
`Image.network` resolves without a network, then asserts the rendered size
(360x420 capped, 360x202.5 natural).

### 1.2 The timetable was 27 061 px of cards for 126 services

Every card spent a whole row on two chips that never differ between services
(`Eastern Zone` / `Western Zone`, `Intermediate stops not published`), stacked
the departure time above the station, put the Bangla name on its own line, and
printed a separate `Source: ... page N, row N.` line. The banner also repeated
the page header's "not live running status" notice almost verbatim.

| Measure | Before | After |
| --- | --- | --- |
| Page height, 126 services, 1000 px viewport | 27 061 px | 14 543 px |
| Card height | 197 px | 101 px |
| Console errors / horizontal overflow | 0 / 0 | 0 / 0 (also at 390 px and 360 px) |

Each card is now three lines:

```
746  Jamuna Express  যমুনা এক্সপ্রেস
02:00 Tarakandi  →  08:00 Dhaka
No weekly off day published · 6h · Eastern Zone · Eastern PDF p1 r32
```

Only per-service values survive on the card (weekly off, duration, zone,
provenance); exceptions (Phased, International, `next day (inferred)`, stop
counts) stay visible. The constant "intermediate stops are not published" fact
now appears once in the banner, and the duplicated notice is gone from it — the
page header still carries it in full.

### 1.3 The click-to-load embed was a blank teal rectangle

It was a 16:9 flat teal box with a single 13 px line of text and no affordance.
It now shows a play glyph, `Play YouTube video`, and "The provider player loads
only when you press play." inside the same 16:9 frame, so nothing shifts when the
iframe replaces it. The privacy behaviour is unchanged: no provider request
happens until the button is pressed.

### 1.4 The fix that did not ship, and the guard against it

The first attempt edited `site/assets/styles.css`. That file is a build artifact:
the Pages workflow runs `npm run build:css` before deploying, so the deploy
recompiled the unchanged `styles.scss` and served the **old** rules. The live page
proved it (23 893 px, 165 px cards, 1269 px video) while the local copy looked
fixed. The rules now live in `styles.scss`, the CSS is regenerated from it, and
`assets/styles_parity.test.mjs` compiles the Sass and fails when the committed
CSS differs — `npm test` runs before `build:css`, so drift fails CI instead of
deploying a page that only looks fixed locally.

## 2. Measured but deliberately not changed

| Observation | Why it is not a fix here |
| --- | --- |
| App timetable card still uses the 3-chip layout | The site equivalent is fixed and verified; the Flutter card needs a device screenshot to confirm the same three-line layout at real widths, and every screen past the sign-in gate is currently unreachable without the owner's session |
| Welcome screen: ~40% empty teal between the tagline and the sheet, and a teal strip under the white sheet in the gesture area | Cosmetic, and a fix would need the same device pass to judge |
| Secondary card links (`Permalink`, `Open in app`, `Author`) are 26 px tall | Passes WCAG 2.5.8 (24 px minimum); bumping to 32 px is a taste change, not a defect |
| The public board contains a test account's spam-looking attachment ("DROP YOUR LINK: THIS AI FINDS YOUR BUYERS") | Real demo data, not a code defect. Hiding it is a moderation action the owner should ask for |

## 3. Verification actually run

| Command | Result |
| --- | --- |
| `flutter test` (whole suite) | 888 pass |
| `dart analyze lib test` | no issues |
| `dart format --set-exit-if-changed lib test` | 0 changed |
| site `npm test` (node) | 23 pass, including the new Sass/CSS parity test |
| `npm run build:css` | CSS regenerated from the Sass source |
| Live page re-measured after deploy (`c13f22e`) | timetable 126 cards x 101 px = **14 543 px**, 0 console errors; feed videos **434 px** (was 1269), embed 400 px with the play glyph; 1 signed image loaded |

One caveat worth keeping: `styles.css` is served without a `?v=` stamp, so the
browser that already had the old file kept showing the old layout until a
cache-bypassing reload — the same ~10-minute asset-cache behaviour already
recorded for `site/assets/*`. The numbers above are from an `ignoreCache` reload.

Types of evidence are not mixed: the layout numbers above are browser
measurements and widget-test measurements. No device or signed-in app screenshot
exists for these changes yet.

## 4. Still open

1. Signed-in device pass (board editor, My posts, console, block/unblock) — needs
   the owner's session on the emulator.
2. App-side timetable card compaction, then a before/after capture per tab.
3. A release decision. `v1.0.0+29` is preserved.
