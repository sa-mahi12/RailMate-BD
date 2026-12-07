# Database artifacts (R-01)

Everything in this folder is generated. Do not edit the PDF or the SVG by hand.

| File | What it is |
| --- | --- |
| `schema.json` | The live `public` schema of the hosted project: 30 relations (27 tables + the external `auth.users` + 2 views), their columns with `pk`/`uq` flags, 45 foreign keys, and the catalog counts printed on the last page. |
| `erd.pdf` | The submitted artifact. Seven A2-landscape pages: 1 the schema map (one card per area, five labelled arrows, every cross-area key pair), 2-6 one detail page per area (every column, keys inside the area drawn as connectors), 7 every foreign key, a table inventory and the schema facts. Vector text, base-14 fonts, no embedded raster images. |
| `erd.svg` | Page 1 as a standalone SVG, for slides or a quick look in a browser. |
| `../../assets/data/erd-layout.json` | The same pages as drawing operations, replayed by the in-app viewer (`lib/features/project/erd_screen.dart`). Because the app paints the PDF's own operations, the screen and the artifact cannot disagree. |

## Regenerating

```sh
python scripts/generate_erd.py
```

Standard library only - no Graphviz, no LaTeX, no network. It rewrites all three
outputs from `schema.json`, and fails loudly if a foreign key points at a
relation that is not drawn. Typography is fitted per page from a fixed ladder,
so adding a column cannot silently push a box off the page; the test below also
checks that nothing is drawn outside the page.

## Keeping `schema.json` current

`schema.json` is a transcription of the catalog, not a parser of the migration
files: the migrations contain drafts that were reviewed and adjusted when they
were applied. To refresh it after a schema change, read the catalog:

```sql
-- relations and columns
select c.relname, c.relkind, a.attname, format_type(a.atttypid, a.atttypmod)
from pg_class c
join pg_namespace n on n.oid = c.relnamespace
join pg_attribute a on a.attrelid = c.oid and a.attnum > 0 and not a.attisdropped
where n.nspname = 'public' and c.relkind in ('r', 'v')
order by c.relname, a.attnum;

-- foreign keys
select rel.relname, att.attname, frel.relname, fatt.attname
from pg_constraint con
join pg_class rel on rel.oid = con.conrelid
join pg_namespace n on n.oid = rel.relnamespace
join pg_class frel on frel.oid = con.confrelid
join lateral unnest(con.conkey, con.confkey) as k(fnum, tnum) on true
join pg_attribute att on att.attrelid = con.conrelid and att.attnum = k.fnum
join pg_attribute fatt on fatt.attrelid = con.confrelid and fatt.attnum = k.tnum
where con.contype = 'f' and n.nspname = 'public';
```

Then update `capturedOn` and the `facts` block (`relrowsecurity` count,
`pg_policies`, `pg_proc`, non-internal `pg_trigger`) and re-run the generator.
`schema.json` was last checked against the live project through the Supabase MCP
server (the same `pg_class` / `pg_attribute` / `pg_constraint` reads shown above,
plus `pg_index` for the `pk`/`uq` flags), so the diagram describes the database
that actually serves the app rather than the migration drafts.

Only a non-partial single-column unique index is marked `uq`: the partial
indexes (`phone_verifications_one_active_per_user`, `trips_demo_key_unique`, …)
are rules about rows in a state, not table-wide uniqueness, and drawing them as
UQ would overstate the schema.

`test/erd_screen_test.dart` checks that every relation in `schema.json` is drawn
on the map page, that every foreign key names a relation that exists, that each
page is the page the PDF prints, and that nothing is drawn outside the page - so
a stale asset fails CI rather than the demo.

`docs/qa/requirements-demo.md` records what the artifact is for and where the
app shows it.

## Editable copy in Figma

The same map page also exists as a native Figma file, built through the official
Figma MCP server from this same snapshot:

<https://www.figma.com/design/2JWdtNBsME6pJPvdzheawf>

Every card, row and label there is an editable Figma text/rectangle node, not an
imported image, so a slide can be rearranged without touching the PDF. The PDF
remains the submitted artifact; if the schema changes, re-run the generator
first, then update the Figma page.
