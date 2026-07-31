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
| canvas vignette | `bg` darkened (more on dark themes, less on light) |
| panel alt | `surface` blended toward `bg` |
| card raised | `surface` lifted toward `ink` |
| secondary text | `muted` lifted 20% toward `ink` |
| tertiary text | secondary blended 45% back toward `panel` |
| syntax | `accent` keyword, `warn` string, `success`+`warn` number, tertiary comment |

## Two derivations that exist because of specific palettes

Both were found by testing every shipped palette rather than by inspection, and
both are worth copying:

**Numbers are `success` shifted 40% toward `warn`, not `success` itself.**
Phosphor defines `accent` and `success` as the same green, so keywords and
numbers would render identically.

**Tertiary text is a fraction of the distance back to the panel, not a fixed
step toward the background.** Nord's `muted` sits only 0.07 luminance above its
`surface`; a fixed step walks straight through the panel and the text
disappears. Scaling by the palette's own contrast cannot.

## Custom themes

Files dropped in `~/Library/Application Support/Loblolly/Themes/` are loaded
alongside the built-ins. A file whose `name` matches a built-in is ignored
rather than overriding it, so a broken custom theme cannot make a shipped one
vanish. Anything that fails to decode is skipped, not fatal — nothing about
styling justifies refusing to start.

## Sanity checks worth porting

Run against every shipped palette, not a sample:

- text separates from its background by a real luminance margin
- the five severity levels are mutually distinct
- the heat ramp varies across its whole range and its ends differ substantially
- syntax colours differ from each other and from the panel
