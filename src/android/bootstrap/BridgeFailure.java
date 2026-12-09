package com.wigzell.sudoku_zig;

/**
 * Why a file-bridge call failed. The page logs the kind (`wire`) beside any cause; core words what the player sees.
 */
enum BridgeFailure {
    /** A file could not be written. */
    SAVE("save_failed"),
    /** A file could not be read. */
    OPEN("open_failed"),
    /** Restore asked for the current file and the target names none. */
    NO_CURRENT_FILE("no_current_file"),
    /** The call was interrupted while it waited for a picker. */
    INTERRUPTED("interrupted"),
    /** The page's Base64 payload could not be decoded. */
    PAYLOAD("invalid_payload");

    /** The kind as the page reads it in the result's `error` member. */
    final String wire;

    BridgeFailure(String wire) {
        this.wire = wire;
    }
}
