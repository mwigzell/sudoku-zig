# ADR-0026 — A save handle is where the app's own file lives

Status: accepted. "The design as shipped" is the decision. "History" keeps the first shape (three
kinds of place, a real file and a bound file) and the reasons it was replaced; nothing in it is
current.
Date: 2026-12-02

## The design as shipped

Core names the file a game is saved to and restored from with one value, `SaveHandle`. Core does
no I/O: a platform reads and writes the file, and tells core only what core needs to apply rules.

- **One file, one write.** A `SaveHandle` names the one file. Autosave writes it once and Auto
  Restore reads the same file: on native through its path, on web through the host to the default
  file, on Android through the bridge to the document the handle's Uri names. There is no
  mirror, no second copy and no restore copy.
- **`SaveHandle { locator, is_default, scheme }`.** The platform answers only `is_default`; the
  replace policy reads it. Core holds no folder kind.
- **Schemes say how the platform reaches the file**, and core never looks inside: `path` (native
  and web: the locator is a path or a name) or `media_store` (Android: the locator is the display
  name and the payload is the document's Uri, opaque to core). The wire is
  `{"locator", "is_default", "scheme"[, "uri"]}`, the same in `config.json` and on the host wire.
- **`FileSession` holds the one current handle** (`saveHandle()`, `setSaveHandle()`); JS and Java
  read it through core (`getCurrentTarget`) and keep no copy of their own. A write ends by
  setting it from the handle the platform reports it wrote; a save flow holds the file it is
  writing as the session's pending file until then. Startup's idle board clears it.
- **The default target is a locator the platform names, never the current file's name.** Its name
  is `DEFAULT_SAVE_FILE`, and core owns the directory name above it, `DEFAULT_FOLDER_NAME`
  (`Sudoku`). The platform picks only the parent and reports `is_default`: native
  `~/.local/share` or `~/Library/Application Support`, web `~/Documents`, Android `Download`.
  So the default file is `~/.local/share/Sudoku/sudoku.sud` (native, Linux), `Documents/Sudoku/sudoku.sud`
  (web) and `Download/Sudoku/sudoku.sud` (Android).
- **Who binds.** Native and Android bind a file the player opens or saves as: the handle becomes
  that file. Web does not: a browser holds no path, so Open and Save As are Import and Export of
  a saved game, read or written once, and the handle stays the default file.
- **Save** is offered only when Auto Save is off, and then writes the handle's file.
- **`config.json` stores the handle as `locator`**, beside `is_default`, `scheme` and `uri`. The
  member was `current_file`; the reader still reads an older file's `current_file` when there is
  no `locator`, and the next write replaces it. Tests start native and the web host from such a
  file, and an Android scenario starts the app with the older config, prefs and game file present.
  The step that stops restoring the file is `forget_locator`.
- **The handle owns its bytes.** `dupe` and `deinit` take the allocator, so a stored copy (the web
  host's session, a config read) is freed in one call and a leak shows in a test.
- **Unknown members are ignored, by design.** A reader of `config.json` skips any member it does
  not know, at the top level and inside `config`; adding a member never needs a version bump.
- `.sud` files do not change.

## History: the first shape (superseded)

Everything below describes the code before the save handle. It is kept for the reasons it records.

### Context

Core names the file a game is saved to with one bare string (`GameWrite { name, replace }`,
`FileSession`'s current file). Each platform gives that string its own meaning, and core cannot
say *where* the file is. Any rule that depends on the place — which file is the app's own, which
the player chose — is decided in an adapter or not at all.

Core does no I/O. It asks a platform to read or write a file and is told what happened, so it
cannot look at a path and learn which folder it is in. The platform classifies the place and
reports the kind; core holds it and applies the rules to it.

What the code does today, per front end:

- **Native.** One file: the saved game, visible to the player, in the default
  folder (`Documents/Sudoku`) or wherever the player opened or saved it. No second copy; the data dir
  holds `config.json` and the current-file pointer only.
- **Web and Android.** Core runs as wasm in a page, and the game it restores at startup is
  *served* to it by the web host (`GET /current-file`, from the host's `current_file`; Android
  starts the same `web_host` from `jni_host.zig`). That file is the **real file**: the one the app
  owns, keeps up to date and restores from. On Android every write puts it in the host's data
  dir; on web it goes there whenever a picker file is bound, and into the visible default folder
  when none is (desktop web).
- The browser cannot let the host read a picked file, and Android's document is written through
  the bridge. So the page or bridge writes a second file for the player, the **bound file**, with
  the same bytes in the same step: one autosave, two writes, the bound file first (`writeGame`,
  `src/wasm/flows/steps.js`). The bound file is a mirror the platform keeps for the player.
  Nothing restores from it. On web it is not remembered across a restart (`fileHandle` starts
  null); Android keeps its binding in `SharedPreferences`.
- Today "this write is the data-dir copy" is a per-request flag (`restoreCopy`,
  `X-Sudoku-Restore-Copy`) and a host-private check (`isRestoreCopyPath`). Core has nothing for
  it, and the host's `current_file` points at the data-dir copy once such a write lands, so
  "current file" can mean either file.

### Decision (first shape)

Core models the file it saves to and restores from — the real file — as a **save target** (now the **save handle**): the
kind of place it lives in, and where in it, as one value (`SaveHandle`), carried wherever core
names a file today.

- **Three kinds of place:** the **default folder** (the visible folder the app made for itself),
  the **data dir** (the app's private folder beside `config.json`, not browsed by the player), and
  **other** (anywhere the player chose, or a place the platform cannot classify). `other` is the
  safe value: a later rule never acts silently on it, except that web reports a picked file as
  the default folder when its name is the default name (see below).
- The locator inside the place stays an opaque string that core never rewrites (a full path on
  native and the web host, a bare name on Android). Core derives the displayed file name from it
  in one helper.
- The platform keeps the real locator and *reports* the kind: with the default-target answer,
  every successful write, an opened file, and the restored game at startup. Platforms classify;
  core owns the type and what each kind means.
- **Core holds the bound file's kind, not its locator.** The bound file is the platform's mirror
  and nothing restores from it, but it is the file the player sees, and Android's "Replace file?"
  check asks about it. So the tuple carries an optional kind for it (`bound_folder`: the default
  folder or other; none when nothing is bound). The platform reports it: the Android bridge from
  its bound entry, web from the picked handle's name, native none.
- **The adapter decides what makes a bound file the default.** Android: the default folder and the
  default name, ownership not required. Web: the browser never reveals a picked file's folder, so
  the name alone decides: the default name reports the default folder, any other name reports
  other. On web, other therefore means an unknown place, not a known one. Cost accepted: a
  same-named file picked from another folder reads as the default file there (Android, which knows
  the folder, keeps it other). Two adapters answering differently is expected: each classifies in
  its own terms and reports a kind from core's vocabulary.
- This changes no behaviour. Rules that act on the place (such as replacing silently) are
  separate decisions.
- **Core trusts the stored kind at startup.** The platform reports the kind when it writes;
  `config.json` keeps `current_file` and gains members beside it for the real file's kind and the
  bound file's kind, read back as-is.
  Core cannot re-derive the kind: on web and Android the host hands the page the fixed string
  `/current-file` and a bare file name at startup, so there is no folder in what core receives. A file
  moved outside the app keeps its stored kind until the next write reports it again.
- `.sud` files do not change.
- **Unknown members are ignored, by design.** A reader of `config.json` skips any member it does not
  know, at the top level and inside `config`. An older app opening a newer `config.json` ignores the
  kind members and keeps working; a newer app reading an older file finds them absent and reads
  `other` (real file) and none (bound file). Adding a member never needs a version bump. A test
  pins the reader's half of this.

### Open (settled by the save handle)

- The two-write autosave is not atomic: if the host write fails after the bound file succeeded,
  the two disagree. This ADR does not change that.

### Consequences (first shape)

- Core can say where the file it works with lives, so later rules about the place are decided
  once in core instead of in each adapter.
- The web host's `restoreCopy` flag and `isRestoreCopyPath` become a reported kind, said once.
- The tuple travels through many files across core, flow, startup, native, web host, wasm and the
  tests; one value carried end to end is the vehicle for that.
- No saved-data change beyond optional `config.json` members (ADR-0018).

### Amendment: one current file

The three kinds above are replaced by one value, `SaveHandle { locator, is_default, scheme }`; the
platform's classifier answers only `is_default`. The rest holds regardless of that shape:

- **`FileSession.current` is the only current file.** Core holds it; JS and Java read it through
  core (`getCurrentTarget`) and never keep a copy of their own. A platform binding (the Android
  bridge's file) mirrors it: set when core sets `current`, cleared when core clears it.
- **A write ends by setting `current`** from the target the platform reports it wrote: the real
  locator and scheme (a URI on Android). A save flow holds the file it is writing as the
  session's `pending` file until then.
- **The default target is a locator the platform names, never the current file's name.** Its name
  is `DEFAULT_SAVE_FILE`; the platform adds its own parent folder and reports `is_default`.
- **`showIdle` clears `current`.** The current target is cleared. New asks nothing and writes the default.
