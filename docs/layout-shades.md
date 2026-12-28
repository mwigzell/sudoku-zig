# Layout shades

Names for the background shades of the page, so layout and colour can be discussed without token names.
A letter names a background shade, not a colour. Nothing is really layered: the shades only give the look
of layers, so what matters is that they are chosen consistently and the shading flows through the page,
with adjacent shades reading as distinct. Values are chosen later; both colour themes apply.

## Layers

| Letter | Shade of |
|---|---|
| A | window background |
| M | menubar background; topmost layer inside the game box, the plate does not extend above it |
| F | game box background (the plate); the board and pad cells inherit it; shows wherever they do not cover it |
| B | legend gutter around the cell matrix |
| C | cell background |
| D | status box background |
| P | pad background (surround of the key grid) |
| E | pad key background |

The scheme is fixed: every layer and band named here exists in the structure. A look is switched off by a value
(a band of 0, or a shade set to its neighbour's colour), never by deleting the part.

## CSS variables

One variable per shade and per line or text colour, in `page.html`. A rule paints with its own element's variable and no
other. To make an element look like another, set its variable where it is defined (`--menu-bg: var(--page-bg)`); never
point a rule at the other element's variable. `page_variables.test.mjs` checks the menubar, the pad and the pad keys. Values live
in `page.html` (a dark and a light set); this table names the variables, not the colours.

### Backgrounds

| Letter | Variable | Notes |
|---|---|---|
| A | `--page-bg` | window background |
| M | `--menu-bg` | |
| F | `--plate-bg` | on a phone set to `var(--page-bg)` |
| B | `--gutter-bg` | |
| C | `--cell-bg` | |
| D | `--status-bg` | |
| P | `--pad-bg` | |
| E | `--key-bg` | |
| E, pressed | `--key-pressed-bg` | `:active` look: `--key-bg` mixed toward `--page-fg` |

### Lines

| Line | Variable | Notes |
|---|---|---|
| Menubar bottom rule (M) | `--menubar-rule` | |
| Board frame | `--frame-border` | |
| Cell lines (C) | `--line-cell` | |
| Region lines | `--line-box` | |
| Status bar outline (D) | `--status-outline` | starts as `--pad-outline`'s colour |
| Pad outline (P) | `--pad-outline` | |
| Pad key border (E) | `--key-border` | |
| Dropdown and dialog borders | `--overlay-border` | |
| Selection ring | `--selection-ring` | |

### Text

| Text | Variable | Notes |
|---|---|---|
| Window and menubar text (A, M) | `--page-fg` | dark `#d4d7de`, light `#262a33` |
| Status bar text (D) | `--status-fg` | dark `#d4d7de`, light `#262a33` |
| Pad key text (E) | `--key-fg` | follows `--status-fg`; disabled keys are dimmed by opacity |
| Legend letters (B) | `--label-fg` | |
| Cell text | `--cell-fg`, `--given-fg`, `--player-fg`, `--mark-fg` | dark `#d4d7de`, `#d4d7de`, `#8fc3ea`, `#9a9ea8`; light `#262a33`, `#262a33`, `#2f5fd0`, `#4a4f5a` |
| Lit digit, lit player digit | `--given-fg-lit`, `--player-fg-lit` | full level above rest: dark `#ffffff`, `#c4e4ff`; light `#000000`, `#1a3fa8` |

Resting foregrounds stay below full brightness so a lit state has room above them. `--label-fg` and the badge text variables
are already well below full or sit on a coloured fill, so they are unchanged.

Variables not listed here (`--board-bg`, `--conflict-bg`, `--region-tint`, badges, `--overlay-bg`, `--status-error`) are not
traced to an element yet; each gets a row before it is changed.

Everything (menubar, board, status, pad) sits inside the game box. The plate never takes width or height
from the board. Lines (outer outline, inner matrix outline, cell lines, heavier region lines) are decided
separately.

## Layout floor

The layout floor is the device minimum: 360x720 portrait and 720x360 landscape (1dp = 1 CSS px on Android). The
layout is designed for exactly that and for anything larger; nothing smaller is calculated, and a viewport below it is
not supported. The floor is those two sizes, not a derived board size or pixel count (an earlier derived floor was an
unprobed estimate). The digit font floor stays. Android text and display scaling is not part of this layout.

## Game box

One box, drawn with no outline of its own (the pad has its own). Portrait is a single container with the parts stacked.
Landscape is a vertical stack of two containers inside the box: a top container, itself a horizontal stack of a
board container and a control container (menubar stacked on the play pad, the menubar's bottom rule between them), and
a bottom container (status bar, full width). The Handedness setting orders the top two: right-handed (the default) puts the
control container left and the board right; left-handed the reverse. Portrait ignores it. That is four containers in all. Parts inside the box line up
exactly with its edges. Each part draws its own line, listed under "Lines". The pad's surround is its own shade P (not the gutter B), so the empty
areas around the keys do not get heavy. Pad keys are always shown, on every platform.

The menubar is inside the box, on web and Android alike; the plate does not extend above it. Its background is
its own variable, `--menu-bg`. It has a 1px rule on its bottom edge
(`--menubar-rule`). The old text menubar cannot be recovered by changing values, an accepted cost since web has no users yet.

The plate F flows out and around the other parts wherever there is room, so the box reads as one plate.
When space is squeezed F is the first thing to give: it shrinks to nothing before the board, pad or status
bar lose size.

## Compact and expanded

Compact means a phone, detected once in `page.html` by one media query: the window's short side (the width in
portrait, the height in landscape) is under 500px. A phone gives up the page margin and every outer F bar, on both axes
together; a larger window is a tablet and gets the F bars. Each sequence below that can compact gives both forms.

Phone is a mode of the page, not a landscape or portrait property: it is how the page tells a phone from a tablet, in either
orientation. The rules aimed at a phone exist to give the board's cells and digits the most room, at the expense of F if
need be (no page margin, no outer F bars but a thin edge above and below the game, F as the window color, no F below the menubar in portrait).

On a phone, F is drawn in the window's own color (`--plate-bg` is `--page-bg`), so it reads as window, not plate. In
landscape a phone keeps one F, the separator between the board and the pad column (0.15 of the board). With the window
color, it splits the two containers, and the menubar floats on the window.

### F size

Where F shows, it is a share of the board's size, so it scales with the board. The ratios are CSS variables in `page.html`
(`--f-outer-ratio` and the ones derived from it):

| Band | Tablet (expanded) | Phone (compact) |
|---|---|---|
| Portrait, beside the board (`--f-side-ratio`) | 0.03 of the board | 0 |
| Portrait, below the menubar | up to 0.03 of the board, from the spare height | 0 |
| Portrait, below the board and the status bar | up to 0.03 of the board, from the spare height | same |
| Portrait, below the pad | up to 0.03 of the board, from the spare height | 0.01 of the board (`--f-edge-ratio`), spare height or not |
| Portrait, above the menubar | 0 | 0.01 of the board (`--f-edge-ratio`) |
| Landscape, outer columns (`--f-h-ratio`) | 0.03 of the board | 0 |
| Landscape, outer rows above and below the game (`--f-outer-v-ratio`) | 0.03 of the board | 0.01 of the board (`--f-edge-ratio`) |
| Landscape, row under the board (`--f-v-ratio`) | 0.03 of the board | 0 |
| Landscape, between the board and the pad column (`--f-mid-ratio`) | 0.03 of the board | 0.15 of the board |

The four portrait bands, below the menubar, the board, the status bar and the pad, share the spare height (what the
window has beyond the board and the parts), each up to its cap; with none (a height-bound window) they are 0. A phone
never has the one below the menubar, even with spare height; its other bands depend on spare height alone, on any window.

The landscape rows only show from a window height of 500px, which is the same line that makes a window a tablet.

## Portrait

One recipe, shown three ways: compressed on both axes, compressed on the width only, and expanded.

The **compressed-width portrait** image is portrait with the width axis compact and room left in height (e.g. 360x720, the
common phone case): the game box fills the width between the A strips and no F beside the board. F shows below the board,
the status bar and the pad, not below the menubar. Reference render: `docs/assets/layout-portrait-compressed-width-360x720.png`.

The **compressed portrait** image is portrait compressed on both axes (e.g. 360x568, the emulator's page): no spare
height, so every F band is 0, as in the compressed landscape image. Reference render:
`docs/assets/layout-portrait-compressed-360x568.png`. With no spare the status bar (D) is one line; a longer message
scrolls inside it, with a scrollbar and a fade at the bottom. The reference render is shot headless, which draws no
scrollbar, so it shows the second line cut off.

The **uncompressed portrait** image is portrait with room beside the board (e.g. 600x900): F shows left and right of the
board, status bar and pad, and F bands sit between the stacked parts. Reference render:
`docs/assets/layout-portrait-uncompressed-600x900.png`.

### Vertical

Top to bottom through the board's centre column and through three pad buttons. The recipe has F below the menubar,
the board, the status bar and the pad. Expanded, those F bands have values; compact (a phone, or a window with no
spare height) gives them 0, and a phone always gives the first one 0:

```
A, M, F, B, C ×9, B, F, D, F, P, E, P, E, P, E, P, F, A
```

### Horizontal

Left to right at board level. In compact mode the board fills the width, so no F sits between A and B:

```
A, B, C ×9, B, A
```

Outside compact mode, F shows beside the board:

```
A, F, B, C ×9, B, F, A
```

Through the pad row, five keys across. In compact mode it is also width-bound:

```
A, P, E, P, E, P, E, P, E, P, E, P, A
```

Outside compact mode:

```
A, F, P, E, P, E, P, E, P, E, P, E, P, F, A
```

## Landscape

Three passes. Handedness (Config, default right-handed) decides the order: right-handed has the pad column left of the board,
left-handed the board left of the pad column. The sequences below are written left-handed (board first); right-handed
reads them with the board and pad column swapped, every F band and layer kept. Read as on web, where there is always window
background: the box is as wide as its columns, so A shows beside it whenever the window is wider than that (on a phone it
usually is not).

### Vertical, through the left container

In compact mode landscape height is the binding constraint for the board, so no plate F above it or
between it and the status bar may take height from the board:

```
A, B, C ×9, B, D, A
```

Outside compact mode, F shows above the board and around the status bar:

```
A, F, B, C ×9, B, F, D, F, A
```

### Vertical, through the right container

The pad column, through one key column. Not height-bound, so F bands may show above and below the column; none sits
between the menubar and the pad. The menubar is M in both orientations; only its placement moves:

```
A, F, M, P, E, P, E, P, E, P, E, P, E, P, F, D, F, A
```

### Horizontal, at board level

Left to right through one board row and the pad row beside it, three key buttons across. `C ×9` is the nine
cells of the row:

```
A, F, B, C ×9, B, F, P, E, P, E, P, E, F, A
```

In landscape a phone's short side is its height, so the phone rule of no page margin there means no A strip above or
below the box (portrait: none beside it beyond the side gutter). Its one F is the separator between the board and the pad column, drawn in the window color:

```
A, B, C ×9, B, F, P, E, P, E, P, E, A
```
Reference renders (compressed vertical): `docs/assets/layout-landscape-compressed-720x360-left.png`, `docs/assets/layout-landscape-compressed-720x360-right.png`.

A phone in landscape keeps all its height for the board. From a window height of 500px (owner's choice; a phone with a
384px short side stays a phone) the vertical is uncompressed: F also shows above the board, between the board and the
status bar, and below the status bar, so F runs all around the board plate.
Reference renders: `docs/assets/layout-landscape-uncompressed-720x520-left.png`, `docs/assets/layout-landscape-uncompressed-720x520-right.png`.

The game box has no aspect ratio of its own. Its width is its columns: F, the board, F, the pad column (0.7 of the board,
`--pad-width-ratio`), F (right-handed: F, the pad column, F, the board, F). The board is sized from the window's room, so a wider web window leaves the box as it is and the
extra width is A either side, the box centred. The pad has five key rows (`--pad-rows`); a sixth would need its key placement
added as well.

## Minimum Layout

The `minimum_layout` setting (Config, default off) gives a phone the largest grid. It only acts when the page's phone
query is true (see Compact and expanded), and it drops the legend gutter (B, the row and column labels) in both
orientations; in landscape it also drops the status bar (D) and its F bands, and greys Hint, whose reasons show in the
status bar. The board's play grid takes the whole frame. Prompts still render. The sequences below are the phone ones
with the layers removed.

### Portrait

Vertical: no gutter rows above and below the board (F is the phone's thin edge; with spare height the F bands between
the parts show as in Portrait):

```
A, F, M, C ×9, D, P, E, P, E, P, E, P, F, A
```

Horizontal: no gutter columns beside the board:

```
A, C ×9, A
```

Reference render: `docs/assets/layout-portrait-compressed-360x568-minimum.png`.

### Landscape

The pad column is unchanged. Through the board's column there is no gutter and no status bar, so the board takes the
whole height less the thin edge above and below:

```
A, F, C ×9, F, A
```

Horizontal, at board level (right-handed, as drawn; left-handed swaps the columns):

```
A, P, E, P, E, P, E, F, C ×9, A
```

Reference render (right-handed only): `docs/assets/layout-landscape-compressed-720x360-right-minimum.png`.

## Lines

Set in `page.html`; the colours are placeholders the owner picks later.

| Part | Line |
|---|---|
| Game box | none |
| Menubar | 1px bottom rule (`--menubar-rule`) |
| Board frame | 1px (`--frame-border`), the matrix has its own cell and region lines |
| Status bar | 1px, `--status-outline`, rounded corners (`--part-radius`) |
| Pad | 1px, `--pad-outline` |
