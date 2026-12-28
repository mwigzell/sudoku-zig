# ADR-0026 — A save handle is where the app's own file lives

Date: 2026-12-02

## Decision

Core names the file a game is saved to and restored from with one value, the **save handle**. Core does no I/O: a platform reads and writes the file, and tells core only what core needs to apply rules. The handle's members and shape are in `src/core/save_handle.zig`.

- **One file, one write.** The handle names the one file. Autosave writes it once and Auto Restore reads the same file, each platform reaching it in its own way. There is no mirror, no second copy and no restore copy.
- **The platform answers only whether the file is its default file.** The replace policy reads that. Core holds no folder kind.
- **The scheme says how the platform reaches the file, and core never looks inside** the locator or the platform's opaque payload.
- **The session holds the one current handle.** JS and Java read it through core and keep no copy of their own. A write ends by setting it from the handle the platform reports it wrote; a save flow holds the file it is writing as pending until then. Startup's idle board clears it.
- **The default target is a locator the platform names, never the current file's name.** Core owns the default file name and the directory name above it; the platform picks only the parent and reports whether a file is its default.
- **Who binds.** Native and Android bind a file the player opens or saves as: the handle becomes that file. Web does not: a browser holds no path, so Open and Save As are Import and Export of a saved game, and the handle stays the default file.
- **Save** is offered only when Auto Save is off, and then writes the handle's file.
- **The config file stores the handle**, and still reads the member name an older app wrote, so older files keep working.
- **Unknown members are ignored, by design.** A reader of the config file skips any member it does not know; adding a member never needs a version bump.
- Saved game files do not change.

## Why not the first shape

Core once named the file with a bare string and, on web and Android, kept two files per autosave: the app's own copy that it restores from, and a second "bound" copy for the player, written in the same step. That made "current file" mean either file, left a non-atomic two-write autosave, and pushed place classification (which folder, which file is the app's) into each adapter. A three-kind "place" model (default folder, data dir, other) was tried and replaced by the one handle above: core needs only whether the file is the platform's default, and the platform alone knows where a file lives.
