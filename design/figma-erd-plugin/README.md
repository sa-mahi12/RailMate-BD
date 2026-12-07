# Figma: importing the ERD

The diagram is generated, so Figma is an optional finishing step, not a source
of truth. There is nothing to draw by hand.

1. Open the Figma desktop app and sign in (the plugin list only exists once you
   are signed in).
2. **Plugins → Development → Import plugin from manifest…**
3. Choose `design/figma-erd-plugin/manifest.json`.
4. Run **Plugins → Development → RailMate ERD import** and pick
   `docs/architecture/erd.svg`.
5. The page arrives as one frame of editable vector layers. Ungroup it to move
   tables around for a slide.

`erd.svg` is page 1 of the PDF (the schema map). Regenerate it with
`python scripts/generate_erd.py`; do not edit the SVG by hand, because the next
run overwrites it.

The plugin only imports the file you choose: no network access, no repository
access. `docs/architecture/erd.pdf` remains the submitted artifact.
