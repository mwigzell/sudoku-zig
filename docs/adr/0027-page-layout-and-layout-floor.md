# ADR-0027 — One page layout, from the layout floor up

Status: proposed. Records the layout constraints for portrait and landscape; the shade vocabulary and
the game box are in `docs/layout-shades.md`, which this ADR does not restate.
Date: 2026-12

## Decision

- **The layout floor is the device minimum.** 360x720 portrait and 720x360 landscape (1dp = 1 CSS px
  on Android). The layout is designed for exactly that and for anything larger. Nothing smaller is
  calculated, not even by a pixel.
- **One layout for web and Android.** Both load the same page and follow one algorithm. Neither
  platform nor input type is tested to pick a look. A phone is detected once, by one media query (the
  window's short side under 500px: the width in portrait, the height in landscape); the base rules are the
  tablet defaults and that query's block overrides them. There is no second detection. The digit font floor stays.
- **Layout is parts and constraints.** The game box, board, pad, status bar and menubar are the same
  parts in both orientations; only their placement changes, and their look does not. The page centres
  and the rest hangs off it.
- **The existing board-fit algorithm is extended, not replaced.** The board takes what its neighbours leave
  (`applyBoardSize` in `page.html`), re-fitted each frame by observers on the play area and the neighbouring
  parts, so the layout settles by iteration. New parts (game box, pad column) join as more containing
  constraints and observed neighbours; landscape changes what is subtracted (the pad column's width, not
  its height), not the loop.
- **The menubar looks the same on web and Android**: menu icon, game label, settings gear. In landscape
  it moves above the pad keys. Which side the board takes is the Handedness setting (Config, default
  right-handed: board right, menubar and pad left; left-handed: the reverse); portrait ignores it.
- **The status bar shows two lines in portrait from a window height of 600px, otherwise one.** In landscape it
  is always one line.
- **Dropdowns and dialogs stay inside the viewport**, scrolling inside themselves when taller than the
  space. The page itself does not scroll.
- **The game box has no outline of its own.** Parts inside line up exactly with its edges; each part draws
  its own line (`docs/layout-shades.md`, "Lines").
- **The plate is a share of the board, and a phone has none.** The game box's own background (F) shows around
  the parts as a fixed share of the board on a tablet; on a phone it is 0, apart from the landscape separator
  between the board and the pad column.
- **The game box has no aspect ratio.** Its width is its columns; a wider window leaves the box as it is and
  the extra width is window background, on web and Android alike.
- **Android text and display scaling is not part of this layout.**

## Why

- A floor tied to the device minimum has no extra numbers to calculate or to drift; a derived floor
  earlier in this work (a board size, a pixel count) was an unprobed estimate.
- Two algorithms (web, Android) mean two places to fix one bug, and the page is the same file.

## Consequences

- The text menubar on web is replaced. Web has no users yet; the old look cannot be recovered by
  changing values.
- A viewport below the layout floor is not supported or designed.
