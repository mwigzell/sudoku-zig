# ADR-0027 — One page layout, from the layout floor up

Date: 2026-12

Records the layout constraints for portrait and landscape. The shade vocabulary, the game box, the layout floor's sizes, the phone/tablet threshold and the F ratios are in `docs/layout-shades.md`; how the page CSS, board fit and the status-bar line rule are built is in `docs/agents/page-css.md`. This ADR does not restate them.

## Decision

- **The layout floor is the device minimum.** The layout is designed for exactly that and for anything larger. Nothing smaller is calculated, not even by a pixel.
- **One layout for web and Android.** Both load the same page and follow one algorithm. Neither platform nor input type is tested to pick a look. A phone is detected once, by one media query on the window's short side; the base rules are the tablet defaults and that query's block overrides them. There is no second detection. The digit font floor stays.
- **Layout is parts and constraints.** The game box, board, pad, status bar and menubar are the same parts in both orientations; only their placement changes, and their look does not. The page centres and the rest hangs off it.
- **The existing board-fit algorithm is extended, not replaced.** The board takes what its neighbours leave, re-fitted continuously, so the layout settles by iteration. New parts join as more constraints and observed neighbours; landscape changes what is subtracted, not the loop.
- **The menubar looks the same on web and Android.** In landscape it sits with the pad. Which side the board takes is the player's Handedness setting; portrait ignores it.
- **The status bar shows two lines in portrait only when the page has a full line of spare height, otherwise one;** in landscape it is always one line. The page measures the spare height rather than guessing from the window size.
- **Dropdowns and dialogs stay inside the viewport**, scrolling inside themselves when taller than the space. The page itself does not scroll.
- **The game box has no outline of its own.** Parts inside line up exactly with its edges; each part draws its own line.
- **The plate is a share of the board, and a phone has almost none.** The game box's own background shows around the parts as a share of the board on a tablet, and on a phone only as a thin edge above and below the game (apart from the landscape separator).
- **The game box has no aspect ratio.** Its width is its columns; a wider window leaves the box as it is and the extra width is window background, on web and Android alike.
- **Android text and display scaling is not part of this layout.**

## Why

- A floor tied to the device minimum has no extra numbers to calculate or to drift; a derived floor earlier in this work (a board size, a pixel count) was an unprobed estimate.
- Two algorithms (web, Android) mean two places to fix one bug, and the page is the same file.

## Consequences

- The text menubar on web is replaced. Web has no users yet; the old look cannot be recovered by changing values.
- A viewport below the layout floor is not supported or designed.
