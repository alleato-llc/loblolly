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
| `src/components/` | The theme toggle, a screenshot in both appearances, and the versions side by side |
| `src/captures/` | What the terminal tool printed, as HTML. Generated |
| `scripts/captures.py` | Makes those, and the pictures of the Rust window |
| `src/styles/global.css` | The shared stylesheet |
| `public/` | The icon and the screenshots |

## Deploying

A push to `main` that touches `site/` deploys it to <https://loblolly.alleato.dev>:
`.github/workflows/deploy-site.yml` runs `salpa deploy`, as set up in the root
`salpa.yaml`. The host is `projects/loblolly` in `nycjv321-infrastructure`.

## Palette

`global.css` carries the siblings' palette, value for value, rather than one of
the app's own. If theirs changes, change it here too.

## Screenshots

Real captures in `public/screenshots/`, one light and one dark per view; CSS shows the one matching the
page's theme. Regenerate them after a visible change to the app:

```bash
swift/scripts/screenshots.py path/to/Loblolly.app    # the Mac app
site/scripts/captures.py                             # the Rust window and the terminal
```

Both show the same plan. The second needs `tmux`, and the Rust tool and window built.

| File | What it shows |
|---|---|
| `plan-*.png` | The whole window: query, plan graph, summary |
| `node-*.png` | A selected node, linked to the query, with its metrics |
| `rows-*.png` | A finished run with its rows; needs the test database |
| `window-*.png` | The Rust window |

## Keeping it true

The rules table repeats `docs/ARCHITECTURE.md`, and the table of versions what the
implementations' READMEs say they have. Nothing checks either, so update them here
when they change. "macOS so far" goes when somebody has run it elsewhere. After
an edit, look at the page in both themes and at phone width.
