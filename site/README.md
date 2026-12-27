# site

The landing page. One static page, no build step: open `index.html`, or serve
the directory.

```bash
python3 -m http.server --directory site 8000
```

It matches the sibling `dorado` and `katydid` sites: same palette, structure,
class names and theme handling. Those are built with Astro; this is one page, so
the same design is plain HTML and CSS here, with no `node_modules`. If it grows a
page that has to be generated, or a download button that has to look up a
release, that is the moment to move it to their stack.

## Palette

`styles.css` carries the siblings' palette, value for value, rather than one of
the app's own. If theirs changes, change it here too.

## Screenshots

Real captures, one light and one dark per view; CSS shows the one matching the
page's theme. Regenerate them after a visible change to the app:

```bash
swift/scripts/screenshots.py path/to/Loblolly.app
```

| File | What it shows |
|---|---|
| `plan-*.png` | The whole window: query, plan graph, summary |
| `node-*.png` | A selected node, linked to the query, with its metrics |
| `rows-*.png` | A finished run with its rows; needs the test database |

## Keeping it true

The rules table repeats `docs/ARCHITECTURE.md`, and the test count comes from
`swift test`. Nothing checks either, so update them here when they change. After
an edit, look at the page in both themes and at phone width.
