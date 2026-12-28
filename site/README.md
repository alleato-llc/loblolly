# site

The landing page: a static Astro site.

```bash
npm ci
npm run dev        # http://localhost:4321
npm run build      # writes dist/
npm run preview    # serves dist/
```

It matches the sibling `dorado` and `katydid` sites: same framework, palette,
structure, class names and theme handling. It has no Preact, because the theme
toggle is a few lines of plain script. Add it, as they do, when something needs an
island, such as a download button. Links are absolute, so the site has to be served
from the root of its host.

`npm audit` reports advisories against Astro 5, which is the version the siblings
use, and its build dependencies. Clearing them takes a new major version, so that
is a move to make across the sites together.

| Path | What it is |
|---|---|
| `src/pages/index.astro` | The page, with the feature cards and rules as data |
| `src/layouts/Layout.astro` | Head, header, footer, theme before first paint |
| `src/components/` | The theme toggle, and a screenshot in both appearances |
| `src/styles/global.css` | The shared stylesheet |
| `public/` | The icon and the screenshots |

## Palette

`global.css` carries the siblings' palette, value for value, rather than one of
the app's own. If theirs changes, change it here too.

## Screenshots

Real captures in `public/screenshots/`, one light and one dark per view; CSS shows the one matching the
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
