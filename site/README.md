# site

The landing page. One static page, no build step: open `index.html`, or serve
the directory.

```bash
python3 -m http.server --directory site 8000
```

Modelled on the sibling `soroban` project's site — same layout, same
theme-before-paint handling, same feature-card pattern — but without Astro.
Soroban's site has a language spec, two test reports and a benchmark page to
generate; this one is a single page, and a framework for a single page is a
dependency and a `node_modules` for no return. If it grows a second page that
has to be generated, that is the moment to reach for Astro.

## Palette

`styles.css` takes its colours from `themes/loblolly-light.json` and
`themes/loblolly-dark.json`, verbatim, so the site is the app's design rather
than something that resembles it. Change a theme file and change these to
match.

## Screenshots

`screenshots/` is empty. Each frame on the page shows a hatched placeholder
naming the file it wants, so a missing shot reads as missing rather than as a
drawing of an app that does not look like that.

Drop in PNGs with these names and the placeholders are replaced:

| File | What it should show |
|---|---|
| `screenshots/plan.png` | The whole window: query left, plan graph centre, analysis right |
| `screenshots/inspector.png` | The Node tab, with the metric groups |
| `screenshots/output.png` | The bottom panel — results grid, JSON outline, or the console |
| `screenshots/themes.png` | Settings ▸ Theme, with the live preview |

Then, in `index.html`, replace the `<div class="shot-pending">` inside that
figure with:

```html
<img src="screenshots/plan.png" alt="…" width="…" height="…" loading="lazy" />
```

Give `width` and `height` the image's real pixel dimensions so the page does
not jump as it loads. A retina capture of the whole window is around
3000×1900; the frame scales it down.

Two shots per view, one per appearance, would let the page follow its own theme
toggle the way soroban's does. That is worth doing once the shots exist — the
markup only needs a second `<img>` and a CSS rule keyed on `data-theme`.
