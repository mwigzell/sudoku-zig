The File menu starts, loads and saves games.

- **New** starts a new game at the Default Difficulty.
- **Open** loads a saved game.
- **Save** writes the game to its current file. **Save As** always picks a new file, and asks before it replaces one that exists.
- **Import** reads a puzzle from a file. **Export** writes the board to a file as a puzzle.
- **Settings** opens the settings. See the Settings section.

New, Open, Import and Paste load the board with a game. If the current game has unsaved changes you are asked to save it first.

A puzzle is 81 characters, row by row: 1 to 9 for a filled cell and 0 for an empty one. A puzzle of any other length is rejected.

Import and Paste also read the "Current State" text that [sudoku.coach](https://sudoku.coach) copies, which starts with SCv7_32_. It loads the board as it was played: the clues stay fixed, and your digits and pencil marks come with it.
