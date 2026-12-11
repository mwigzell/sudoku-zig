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

Everything (menubar, board, status, pad) sits inside the game box. The plate never takes width or height
from the board. Lines (outer outline, inner matrix outline, cell lines, heavier region lines) are decided
separately.

## Game box

One box with one outline, the same all the way round. Portrait is a single container with the parts stacked.
Landscape is a vertical stack of two containers inside the box: a top container, itself a horizontal stack of a
left container (board) and a right container (menubar stacked on the play pad, no line between them yet), and
a bottom container (status bar, full width). That is four containers in all. Parts inside the box line up
exactly with its edges, so no double line shows; the box does not vary its line by the part it touches, and
there is no per-part line descriptor. The pad's surround is its own shade P (not the gutter B), so the empty
areas around the keys do not get heavy. Pad keys are always shown, on every platform.

The menubar is inside the box with the M background, on web and Android alike; the plate does not extend
above it. Today it has no background and no box. The old look cannot be recovered by changing values, an
accepted cost since web has no users yet.

The plate F flows out and around the other parts wherever there is room, so the box reads as one plate.
When space is squeezed F is the first thing to give: it shrinks to nothing before the board, pad or status
bar lose size.

## Portrait

Two passes.

### Vertical

Top to bottom through the board's centre column and through three pad buttons. Portrait is not height-bound,
so F bands may show between parts:

```
A, M, F, B, C, B, F, D, F, P, E, P, E, P, E, P, F, A
```

### Horizontal

Draft, to confirm. Left to right at board level. The board fills the width, so no F sits between A and B:

```
A, B, C ×9, B, A
```

Draft, to confirm. Through the pad row, five keys across, also width-bound:

```
A, P, E, P, E, P, E, P, E, P, E, P, A
```

## Landscape

Three passes. The left container is the board, the right container the pad column. Read as on web, where there is always window
background: on Android the game box fills the device (aspect ratio allowing), so A may not be visible.

### Vertical, through the left container

Draft, to confirm. Landscape height is the binding constraint for the board, so no plate F above it or
between it and the status bar may take height from the board:

```
A, B, C ×9, B, D, A
```

### Vertical, through the right container

The pad column, through one key column. Not height-bound, so F bands may show. The menubar is M in both
orientations; only its placement moves:

```
A, F, M, F, P, E, P, E, P, E, P, E, P, E, P, (spare row), P, F, D, F, A
```

### Horizontal, at board level

Left to right through one board row and the pad row beside it, three key buttons across. `C ×9` is the nine
cells of the row:

```
A, B, C ×9, B, F, P, E, P, E, P, E, F, A
```

The game box keeps a fixed aspect ratio. Dragging a web window wider widens the box only until the aspect
ratio stops it; beyond that the extra width is A.
