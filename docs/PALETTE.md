# Palette format

A theme is a JSON file in `themes/`. The format is shared with the sibling
`soroban` project, and the nine semantic roles come from `rime::theme::Palette`
in the sibling `dorado` project, so a palette written for any of them is
readable by the others.

```json
{
  "name": "Dracula",
  "isDark": true,
  "bg":       "#282A36",
  "surface":  "#3A3C4E",
  "ink":      "#F8F8F2",
  "muted":    "#8A99C4",
  "hairline": "#4C4F66",
  "accent":   "#BD93F9",
  "success":  "#50FA7B",
  "warn":     "#FFB86C",
  "danger":   "#FF5555"
}
```

| Field | Meaning |
|---|---|
| `name` | Shown in the picker. Must be unique; duplicates are ignored, not merged. |
| `isDark` | Which appearance the theme belongs to. Decides which picker lists it. |
| `bg` | Window background |
| `surface` | Raised surfaces: panels, cards |
| `ink` | Primary text |
| `muted` | Secondary text and de-emphasised marks |
| `hairline` | Dividers and borders |
| `accent` | Selection and interactive affordances |
| `success` | "Fine" — the low end of both ramps |
| `warn` | "Worth a look" — the middle |
| `danger` | "Wrong" — the top |

Colours are `#RRGGBB` or `#RRGGBBAA`.

## Everything else is derived

Nine roles do not cover what the app draws, so the rest are computed. An
implementation should derive rather than add fields, or themes stop being
portable.

| Derived | From |
|---|---|
| severity ramp | `success` → `warn` → `warn`/`danger` blend → `danger`; `muted` for info |
| heat ramp | `muted`+`success` → `success` → `warn` → `danger`, four stops |
| heat fill | `panel` mixed 20% toward the heat colour (12% when recessed) |
| canvas vignette | `bg` darkened (more on dark themes, less on light) |
| panel alt | `surface` blended toward `bg` |
| card raised | `surface` lifted toward `ink` |
| primary text | `ink`, pushed away from `panel` if it cannot reach 5.5:1 |
| secondary text | primary receded toward `panel` until 4.0:1 |
| tertiary text | primary receded toward `panel` until 2.8:1 |
| syntax | `accent` keyword, `warn` string, `success`+`warn` number, tertiary comment |

## Text greys are derived by contrast, not by ratio

This is the part most worth copying exactly, because the obvious
implementation is wrong in a way that does not show up until someone picks an
unusual theme.

Deriving a grey as "45% of the way from the text colour to the panel" produces
a *different amount of contrast on every palette*, because palettes do not
start from the same place. The same fraction that reads as pleasantly quiet on
GitHub Light lands at 1.56:1 on Solarized Light — invisible. Blend fractions
describe a distance in colour space; legibility is a ratio.

So each grey is derived by walking from the primary text colour toward the
panel and stopping when WCAG contrast falls to its target: 4.0 for secondary,
2.8 for tertiary. Each is additionally capped at a fraction of what primary
actually achieves (70% and 50%), so a deliberately soft palette keeps three
distinguishable levels rather than collapsing them onto one.

Primary itself is `ink`, but pushed away from the panel toward black or white
if `ink` cannot manage 5.5:1. This is a no-op for eight of the ten shipped
palettes and load-bearing for the two Solarized variants, whose body text is
3.6:1 against their own panel — below the WCAG floor before any derivation
happens. Pushing toward a pole rather than substituting a colour keeps the
hue the palette chose.

Measure with WCAG relative luminance (channels linearised, then weighted), not
a Rec. 601 approximation. Gamma matters: two colours the same Rec. 601 distance
apart are readable at one end of the range and invisible at the other, which is
precisely how the bad derivation passed its check.

## Text drawn on top of a fill

Anywhere text sits on a tinted fill — the breakdown pane's bars are the case
here — the fill has to be derived as an **opaque** colour rather than composited
by the view as a translucent overlay. Two reasons, and the second is the real
one: the tint spends contrast the panel would otherwise provide (a 20% heat
tint costs roughly 1.5:1), and an alpha applied in the view puts the resulting
legibility somewhere no test can see it.

20% is about the ceiling. Past that the bars start eating their own labels on
the more saturated palettes.

## One more derivation that exists because of a specific palette

**Numbers are `success` shifted 40% toward `warn`, not `success` itself.**
Phosphor defines `accent` and `success` as the same green, so keywords and
numbers would render identically.

## Custom themes

Files dropped in `~/Library/Application Support/Loblolly/Themes/` are loaded
alongside the built-ins. A file whose `name` matches a built-in is ignored
rather than overriding it, so a broken custom theme cannot make a shipped one
vanish. Anything that fails to decode is skipped, not fatal — nothing about
styling justifies refusing to start.

## Sanity checks worth porting

Run against every shipped palette, not a sample:

- each text grey meets its contrast target against the panel **and** against
  the canvas, measured as a WCAG ratio
- the three greys stay ordered — primary louder than secondary louder than
  tertiary — so the hierarchy survives the derivation
- text over a heat fill still clears its target, across the whole 0…1 range of
  the ramp and both fill strengths
- the five severity levels are mutually distinct
- the heat ramp varies across its whole range and its ends differ substantially
- syntax colours differ from each other and from the panel
