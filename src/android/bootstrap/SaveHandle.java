package com.wigzell.sudoku_zig;

import android.content.ContentResolver;
import android.database.Cursor;
import android.net.Uri;
import android.provider.OpenableColumns;
import android.util.Log;
import org.json.JSONException;
import org.json.JSONObject;

/**
 * Core's SaveHandle as the page hands it over the bridge: one JSON string per call (`save_handle.zig`).
 * Java reads the target the page sends, and builds one for a file it just saved or opened, so the answer
 * carries the whole handle and the page never rebuilds it from loose fields.
 */
final class SaveHandle {
    private static final String LOG_IDENTITY = "SudokuSaveHandle";
    private static final String KEY_LOCATOR = "locator";
    private static final String KEY_IS_DEFAULT = "is_default";
    private static final String KEY_SCHEME = "scheme";
    private static final String KEY_URI = "uri";
    /** The scheme whose target carries the MediaStore or document Uri of a file already made. */
    private static final String SCHEME_MEDIA_STORE = "media_store";

    /** The page holds no file: it names none, so nothing exists to replace or read. */
    static final SaveHandle NONE = new SaveHandle("", false, "", "");

    /** Where the file goes or went: a bare name or a path; for a media store target, its display name. */
    final String locator;
    /** Whether the platform built this target as its own default file. */
    final boolean isDefault;
    /** The target's scheme, as core names it (`path` or `media_store`). */
    final String scheme;
    /** The media store Uri text of a made file; empty for any other scheme. */
    final String uri;

    private SaveHandle(String locator, boolean isDefault, String scheme, String uri) {
        this.locator = locator;
        this.isDefault = isDefault;
        this.scheme = scheme;
        this.uri = uri;
    }

    /**
     * The handle for a file the bridge just saved or opened.
     *
     * @param name the file's display name, which is its locator
     * @param uri the file's media store or document Uri
     * @param isDefault whether the file is the platform's default file
     * @return the media store handle for that file
     */
    static SaveHandle made(String name, Uri uri, boolean isDefault) {
        return new SaveHandle(name, isDefault, SCHEME_MEDIA_STORE, uri.toString());
    }

    /**
     * This handle as core's SaveHandle JSON, the shape the page hands back to core unchanged.
     *
     * @return the JSON text
     * @throws JSONException when a member cannot be encoded
     */
    String toJson() throws JSONException {
        final JSONObject wire = new JSONObject();
        wire.put(KEY_LOCATOR, locator);
        wire.put(KEY_IS_DEFAULT, isDefault);
        wire.put(KEY_SCHEME, scheme);
        if (!uri.isEmpty()) wire.put(KEY_URI, uri);
        return wire.toString();
    }

    /**
     * Read the target the page sent.
     *
     * @param json core's SaveHandle JSON; null or empty when the page holds no file
     * @return the target, or {@link #NONE} when there is none or the page sent text that is not a target
     */
    static SaveHandle fromJson(String json) {
        if (json == null || json.isEmpty()) return NONE;
        try {
            final JSONObject wire = new JSONObject(json);
            return new SaveHandle(
                wire.optString(KEY_LOCATOR, ""),
                wire.optBoolean(KEY_IS_DEFAULT, false),
                wire.optString(KEY_SCHEME, ""),
                wire.optString(KEY_URI, ""));
        } catch (JSONException err) {
            Log.w(LOG_IDENTITY, "the page sent a target the bridge cannot read: " + err);
            return NONE;
        }
    }

    /** The Uri this target names, with no lookup; null when it names none (a plain path says only where a file would go). */
    Uri mediaStoreUri() {
        if (!SCHEME_MEDIA_STORE.equals(scheme) || uri.isEmpty()) return null;
        return Uri.parse(uri);
    }

    /**
     * The Uri of the file this target names while that file is still there.
     *
     * @param resolver the app's content resolver, which says whether the provider still lists the file
     * @return the Uri, or null when the target names no file or the file was deleted outside the app
     */
    Uri existingUri(ContentResolver resolver) {
        final Uri named = mediaStoreUri();
        if (named == null || !isGone(resolver, named)) return named;
        Log.i(LOG_IDENTITY, "target file " + locator + " (" + named + ") is gone; treating it as no file");
        return null;
    }

    /** Whether the provider no longer lists `file`; a file it cannot answer for (e.g. no permission) is not gone. */
    private static boolean isGone(ContentResolver resolver, Uri file) {
        final String[] projection = new String[] { OpenableColumns.DISPLAY_NAME };
        try (Cursor cursor = resolver.query(file, projection, null, null, null)) {
            return cursor != null && !cursor.moveToFirst();
        } catch (RuntimeException err) {
            Log.i(LOG_IDENTITY, "expected: cannot look up bound file " + file + "; keeping it bound (" + err + ")");
            return false;
        }
    }
}
