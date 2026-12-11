# ADR-0027 — One page layout, from the layout floor up

Status: proposed. Records the layout constraints for portrait and landscape; the shade vocabulary and
the game box are in `docs/layout-shades.md`, which this ADR does not restate.
Date: 2026-12

## Decision

- **The layout floor is the device minimum.** 360x720 portrait and 720x360 landscape (1dp = 1 CSS px
  on Android). The layout is designed for exactly that and for anything larger. Nothing smaller is
  calculated, not even by a pixel.
- **One layout for web and Android.** Both load the same page and follow one algorithm. Neither
  platform nor input type is tested to pick a look. The existing compact mode (a width threshold that
  switches to tighter values when the default stack no longer fits) is the shared mechanism; landscape
  extends it to the height axis and does not add a second mechanism. The digit font floor stays.
- **Layout is parts and constraints.** The game box, board, pad, status bar and menubar are the same
  parts in both orientations; only their placement changes, and their look does not. The page centres
  and the rest hangs off it.
- **The existing board-fit algorithm is extended, not replaced.** The board takes what its neighbours leave
  (`applyBoardSize` in `page.html`), re-fitted each frame by observers on the play area and the neighbouring
  parts, so the layout settles by iteration. New parts (game box, pad column) join as more containing
  constraints and observed neighbours; landscape changes what is subtracted (the pad column's width, not
  its height), not the loop.
- **The menubar looks the same on web and Android**: menu icon, game label, settings gear. In landscape
  it moves above the pad keys.
- **The status bar shows two lines when the vertical space allows, otherwise one.** Orientation does
  not decide it; space does.
- **Dropdowns and dialogs stay inside the viewport**, scrolling inside themselves when taller than the
  space. The page itself does not scroll.
- **The game box has one outline, the same all the way round.** Parts inside line up exactly with its
  edges. There is no per-part line descriptor.
- **The plate gives way first.** The game box's own background shows around the parts when there is room and
  shrinks to nothing before the board, pad or status bar lose size.
- **The game box keeps a fixed aspect ratio.** Widening a web window widens the box only until the ratio
  stops it; the extra width is window background. On Android the box fills the device, ratio allowing.
- **Android text and display scaling is not part of this layout.**

## Why

- A floor tied to the device minimum has no extra numbers to calculate or to drift; a derived floor
  earlier in this work (a board size, a pixel count) was an unprobed estimate.
- Two algorithms (web, Android) mean two places to fix one bug, and the page is the same file.
- Per-part line colours would make the outline depend on what it touches, which no single value change
  could undo.

## Consequences

- The text menubar on web is replaced. Web has no users yet; the old look cannot be recovered by
  changing values.
- A viewport below the layout floor is not supported or designed.
