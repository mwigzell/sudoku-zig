# ADR-0025 — New-game persistence is one shared core seam

Status: proposed
Date: 2026-11-27

## Context

"Generate a new game and persist it" is implemented in two places:

- `StartupFlow` (`src/core/flow/startup.zig`) — the startup auto-new path. It calls
  `startNewGameWrite()` → `SaveFlow.newGame(...)`, which writes the accepted game
  immediately. This is the copy #136 fixed.
- `CommandFlow` (`src/core/flow/command.zig`) — the File → New menu path. It calls
  `load(.new_game)` → `noteLoad(.new_game)` → show, and never writes. The `new` command
  is `false` in `commandTriggersAutoSave`, so the game sits unsaved until the first move.

Because the behavior lives in two places, #136 fixed only the `StartupFlow` copy. The
`CommandFlow` copy kept the old "wait for first move" behavior, so the first digit after
File → New autosaves onto an existing target with a `.detached` write context — the #69
guard fires, and the player sees "Replace file?" on their first move.

The two *flows* are legitimately different (startup policy vs. per-command pipeline), but
"new game → persist" is one behavior and should be one seam, not two copies.

## Decision

"Generate and persist a new game" is a single shared core operation. Both `StartupFlow`
and `CommandFlow` call it; neither reimplements it.

The shared operation honors this contract:

- **Auto Save gates the write.** With Auto Save off, nothing is written and the new game
  stays detached (as today).
- **The new-game write reports where it landed; autosave stays silent.** `SaveFlow.newGame` sets `.report = true`, so a new game reports `SAVED_TO_FMT` ("The game was saved to {s}.") after the write — the player's explicit action. A move's autosave uses the silent path (`.report = false`) and reports nothing. The `.report` flag is scoped to the new-game write only; it never leaks onto autosave.
- **Where the new game lands decides whether anything is asked:**
  - the app's own autosave target (the handle's file) — write silently;
  - a file the player named or picked — the existing replace confirmation, once, and act
    on the answer;
  - no target yet — write it, no question.
- **Declining the replace keeps the old file.** The existing `SaveFlow` decline path
  leaves the new game unpersisted and the session detached; the shared operation inherits
  this, so a declined New does not overwrite the player's file.

## Consequences

- A fix to new-game persistence lands once and applies to every path that generates a new
  game; the two flows can no longer diverge.
- The overwrite policy stays centralized in `file_policy.evaluateOverwritePolicy`, which
  decides write-silently / ask-once / write from `(intent, target_exists, write_context)`
  regardless of which flow invoked it.
- File → New now reports `SAVED_TO_FMT` after the write, matching the startup path — a
  deliberate, user-visible change (New confirms it saved, where today it is silent).
- No saved-data change: `SUD0` (ADR-0018) and `config.json`'s shape are untouched.

## Implementation Tracking

- Open issue: [#161](https://github.com/mwigzell/sudoku-zig/issues/161)

## Amendment: every command that puts a game on the board

The seam is not only for New. A game that no file holds yet must be written when it
exists, or Auto Restore would not find it. This holds for every command that puts a game
on the board:

- **New, Import and Paste** put a game on the board that no file holds. With Auto Save on
  each writes it through this seam when its board is acknowledged, and reports where it
  landed. Import and Paste first unbind the old current file: the game belongs to none,
  so it goes to the platform's default target, and the replace question follows the
  policy above. They never write through the old binding.
- **Open that reports its file** (native, Android) binds that file. Its bytes already are
  the game, so nothing is written.
- **Open that reports only a name** (web) holds no file, so the old current file is
  unbound and the game is written like a new game.
- With Auto Save off nothing is written by any of these.

`open`, `import` and `paste` are not autosave commands (`commandTraits`): autosave follows
the player's own changes, and a load writes through this seam instead of through the old
binding.
