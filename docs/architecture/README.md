# Database artifacts (R-01)

Everything in this folder is generated. Do not edit the PDF or the SVG by hand.

| File | What it is |
| --- | --- |
| `schema.json` | The live `public` schema of the hosted project: 30 relations (27 tables + the external `auth.users` + 2 views), their columns with `pk`/`uq` flags, 45 foreign keys, and the catalog counts printed on page 2. |
| `erd.pdf` | The submitted artifact. Two A2-landscape pages: the diagram, then the foreign-key list, tables by area and schema facts. Vector text, base-14 fonts, no embedded raster images. |
| `erd.svg` | The same diagram as standalone SVG, for slides or a quick look in a browser. |
| `../../assets/data/erd-layout.json` | The same geometry read by the in-app viewer (`lib/features/project/erd_screen.dart`), so the screen and the PDF cannot disagree. |

## Regenerating

```sh
python scripts/generate_erd.py
```

Standard library only - no Graphviz, no LaTeX, no network. It rewrites all three
outputs from `schema.json`, and fails loudly if a foreign key points at a
relation that is not drawn.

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
`pg_policies`, `pg_proc`) and re-run the generator. `test/erd_screen_test.dart`
checks that every relation and foreign key in `schema.json` appears in the
generated layout, so a stale asset fails CI rather than the demo.

`docs/qa/requirements-demo.md` records what the artifact is for and where the
app shows it.
