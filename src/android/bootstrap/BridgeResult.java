package com.wigzell.sudoku_zig;

import android.net.Uri;
import android.util.Log;
import org.json.JSONException;
import org.json.JSONObject;

/**
 * What a file-bridge call answered: a saved or opened file, a cancel, a refusal or a failure. Java builds one
 * of these and serializes it once, at the bridge; `flows/android_steps.js` reads the JSON (`AndroidBridgeResult`).
 */
final class BridgeResult {
    private static final String LOG_IDENTITY = "SudokuBridgeResult";
    private static final String KEY_OK = "ok";
    private static final String KEY_CANCELLED = "cancelled";
    private static final String KEY_ERROR = "error";
    private static final String KEY_REASON = "reason";
    private static final String KEY_NAME = "name";
    private static final String KEY_IS_DEFAULT = "is_default";
    private static final String KEY_URI = "uri";
    private static final String KEY_BASE64 = "base64";
    /** Bridge reason: this install may not write the file (an earlier install created it, or its permission is gone). */
    private static final String REASON_TAKEN = "taken";
    private static final String JSON_FAILED_FALLBACK = "{\"" + KEY_OK + "\":false}";

    /** The bound file's backing is gone. Internal: a caller unbinds and falls back; it never reaches the page. */
    static final BridgeResult GONE = new BridgeResult(false, false, null, null, null, null, null, false);

    private final boolean ok;
    private final boolean cancelled;
    /** Why the call failed; the page logs it, core words what the player sees. */
    private final String error;
    /** The refusal kind for a file this install may not write; null otherwise. */
    private final String reason;
    /** The file's display name; null when the call produced no file. */
    private final String name;
    /** The file's bytes, Base64; null unless the call read a file. */
    private final String base64;
    /** The file's MediaStore or document Uri text; null when the call produced no file. */
    private final String uri;
    /** Whether the file is the platform's default file. */
    private final boolean isDefault;

    private BridgeResult(
        boolean ok, boolean cancelled, String error, String reason, String name, String base64, String uri,
        boolean isDefault) {
        this.ok = ok;
        this.cancelled = cancelled;
        this.error = error;
        this.reason = reason;
        this.name = name;
        this.base64 = base64;
        this.uri = uri;
        this.isDefault = isDefault;
    }

    /** A save succeeded: `uri` now holds the game. */
    static BridgeResult saved(String name, Uri uri, boolean isDefault) {
        return new BridgeResult(true, false, null, null, name, null, uri.toString(), isDefault);
    }

    /** A saved game was read from `uri`. */
    static BridgeResult opened(String name, String base64, Uri uri, boolean isDefault) {
        return new BridgeResult(true, false, null, null, name, base64, uri.toString(), isDefault);
    }

    /** The player backed out of a picker. */
    static BridgeResult cancelled() {
        return new BridgeResult(false, true, null, null, null, null, null, false);
    }

    /** The call failed for `kind`. */
    static BridgeResult failed(BridgeFailure kind) {
        return new BridgeResult(false, false, kind.wire, null, null, null, null, false);
    }

    /** The call failed for `kind` with `cause`, which the page logs beside the kind. */
    static BridgeResult failed(BridgeFailure kind, Throwable cause) {
        return new BridgeResult(false, false, kind.wire + ": " + cause, null, null, null, null, false);
    }

    /** This install may not write the file named `name`. */
    static BridgeResult taken(String name) {
        return new BridgeResult(false, false, null, REASON_TAKEN, name, null, null, false);
    }

    /** Whether this is {@link #GONE}. */
    boolean isGone() {
        return this == GONE;
    }

    /** The JSON the page reads: only the members this result has. */
    String toJson() {
        final JSONObject out = new JSONObject();
        try {
            out.put(KEY_OK, ok);
            if (cancelled) out.put(KEY_CANCELLED, true);
            if (error != null) out.put(KEY_ERROR, error);
            if (reason != null) out.put(KEY_REASON, reason);
            if (name != null) out.put(KEY_NAME, name);
            if (base64 != null) out.put(KEY_BASE64, base64);
            if (uri != null) {
                out.put(KEY_IS_DEFAULT, isDefault);
                out.put(KEY_URI, uri);
            }
        } catch (JSONException err) {
            Log.e(LOG_IDENTITY, "bridge result JSON failed: " + err);
            return JSON_FAILED_FALLBACK;
        }
        return out.toString();
    }
}
