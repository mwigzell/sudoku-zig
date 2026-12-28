# Rating baseline: singles only

`logic.rate` fills naked and hidden singles until they stall; its number is the cells left at the stall
(`Rating.left()`, 0 means singles solve the puzzle). This is that rater's profile against an outside rating,
kept so a new technique in `rate` can be compared with it.

- **Set:** `src/test/fixtures/rated_puzzles.csv`, 1300 puzzles from the Kaggle "3 million Sudoku puzzles with
  ratings" set (CC0; see `third_party/kaggle-sudoku-3m/README.md`). Levels are the whole-number part of that
  set's own difficulty. Levels 1–6: 200 each, evenly spaced through the level's rating. Levels 7 and 8: every
  puzzle the set has (93 and 7). Level 9 and 10 do not exist in the set; level 0 (singles solve it) is not in
  the file.
- **Pinned by:** the test "rating baseline: the calibration set keeps its singles baseline" in
  `src/test/slow/rating_baseline.zig`, run by `zig build verify-slow` (not `verify`). It re-rates every row
  and compares it with the `singles_left` column. After a technique changes `rate`, the test fails; regenerate the column and replace the table below to see the shift.

## Cells left when singles stall, by the set's level

| level | n | mean | p10 | median | p90 | range |
|---|---|---|---|---|---|---|
| 1 | 200 | 34.9 | 23 | 35 | 46 | 13–56 |
| 2 | 200 | 44.6 | 38 | 45 | 51 | 32–58 |
| 3 | 200 | 47.8 | 41 | 49 | 53 | 33–55 |
| 4 | 200 | 50.1 | 45 | 51 | 55 | 33–59 |
| 5 | 200 | 51.5 | 47 | 52 | 55 | 37–58 |
| 6 | 200 | 52.8 | 49 | 53 | 56 | 45–58 |
| 7 | 93 | 53.6 | 50 | 54 | 57 | 47–59 |
| 8 | 7 | 55.0 | 53 | 55 | 57 | 53–57 |

Spearman rank correlation of cells-left with the set's rating over all 1300: 0.73.

## Reading it

- Singles separate easy (0 left) from the rest exactly: every puzzle rated below 1 is solved by singles, none
  rated above is.
- Above that the mean rises with the level, steeply to level 4 and then flattening (51.5, 52.8, 53.6, 55.0).
- The spread within a level is wide (level 1 runs 13–56), so one puzzle's number is a rough signal.
