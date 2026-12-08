package com.wigzell.sudoku_zig;

import android.app.Activity;
import android.content.ContentUris;
import android.content.ContentValues;
import android.content.Intent;
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import android.content.res.Configuration;
import android.database.Cursor;
import android.provider.DocumentsContract;
import android.graphics.Color;
import android.graphics.Insets;
import android.graphics.drawable.GradientDrawable;
import android.net.Uri;
import android.os.Bundle;
import android.os.Build;
import android.os.Environment;
import android.provider.MediaStore;
import android.os.SystemClock;
import android.provider.OpenableColumns;
import android.util.Base64;
import android.util.Log;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.view.ViewTreeObserver;
import android.view.Window;
import android.view.WindowInsets;
import android.view.WindowInsetsController;
import android.widget.Toast;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.TextView;
import android.webkit.ConsoleMessage;
import android.webkit.WebResourceError;
import android.webkit.WebResourceRequest;
import android.webkit.WebResourceResponse;
import android.webkit.WebChromeClient;
import android.webkit.JavascriptInterface;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.window.OnBackInvokedCallback;
import android.window.OnBackInvokedDispatcher;
import android.window.SplashScreenView;

import org.json.JSONException;
import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileNotFoundException;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.util.List;
import java.util.concurrent.CountDownLatch;
import java.util.function.Function;

public final class MainActivity extends Activity {
    private static final String LOG_IDENTITY = JniHost.logIdentity();
    private static final int REQUEST_OPEN_DOCUMENT = 2001;
    private static final int REQUEST_CREATE_DOCUMENT = 2002;
    private static final long MIN_LAUNCH_SPLASH_MS = 2000L;
    private static final long SPLASH_BOOT_TIMEOUT_MS = 12000L;
    private static final String MIME_OCTET_STREAM = "application/octet-stream";
    private static final String MIME_TEXT_PLAIN = "text/plain";
    private static final String[] OPEN_MIME_TYPES = new String[] {
        MIME_OCTET_STREAM,
        MIME_TEXT_PLAIN,
    };
    private static final String[] PUZZLE_MIME_TYPES = new String[] { MIME_TEXT_PLAIN };
    private static final String DEFAULT_SAVE_FILENAME = "sudoku.sud";
    private static final String OPENED_FALLBACK_NAME = "opened.sud";
    /** The page's flush hook (`flows/autosave.js`); the WebView fires no page hide when the app closes. */
    private static final String FLUSH_ON_CLOSE_JS = "window.__sudokuFlushOnClose && window.__sudokuFlushOnClose();";
    private static final String DISMISS_PROMPT_JS = "window.__sudokuDismissPrompt && window.__sudokuDismissPrompt();";
    private static final String DEFAULT_VISIBLE_SAVE_DIR = Environment.DIRECTORY_DOWNLOADS + "/" + JniHost.defaultFolderName();
    /** Bridge reason: this install may not write the file (an earlier install created it, or its permission is gone). */
    private static final String CLIENT_LOG_SCRIPT = "/client_log.js";
    private static final String REASON_TAKEN = "taken";
    /** Bridge result keys, read by `flows/android_steps.js`. */
    private static final String KEY_OK = "ok";
    private static final String KEY_CANCELLED = "cancelled";
    private static final String KEY_ERROR = "error";
    private static final String KEY_REASON = "reason";
    private static final String KEY_NAME = "name";
    private static final String KEY_BOUND = "bound";
    private static final String KEY_URI = "uri";
    private static final String BOUND_DEFAULT = "default";
    private static final String BOUND_OTHER = "other";
    private static final String KEY_BASE64 = "base64";
    private static final String JSON_FAILED_FALLBACK = "{\"" + KEY_OK + "\":false}";
    /** Failure kinds the bridge reports to JS; core words what the user sees, the kind and detail are logged. */
    private static final String FAILED_SAVE = "save_failed";
    /** Internal sentinel: the bound file's backing is gone, so the caller unbinds and falls back to a fresh file. */
    private static final String FAILED_GONE = "gone";
    private static final String FAILED_OPEN = "open_failed";
    private static final String FAILED_NO_CURRENT_FILE = "no_current_file";
    private static final String FAILED_INTERRUPTED = "interrupted";
    private static final String FAILED_PAYLOAD = "invalid_payload";
    private static final String EXTERNAL_STORAGE_DOCUMENTS_AUTHORITY = "com.android.externalstorage.documents";
    private static final String PRIMARY_VOLUME_DOC_PREFIX = "primary:";
    private static final String THEME_LIGHT = "light";
    private static final String THEME_DARK = "dark";
    private static final int CHROME_LIGHT = Color.parseColor("#eef0f4");
    private static final int CHROME_DARK = Color.parseColor("#16181d");
    private static final int ANDROID_UID_PER_USER_RANGE = 100000;
    /** Shown when the page never came up, so the game could not word it; the reason goes to logcat. */
    private static final String BOOT_FAILED_MSG = "The game could not start. If it keeps failing, update Android System WebView from the Play Store.";
    /** Console prefix for a client-log line the host never got (`client_log.js` `CLIENT_LOG_UNSENT_PREFIX`). */
    private static final String CLIENT_LOG_UNSENT_PREFIX = "client-log unsent";

    private FrameLayout root;
    private WebView webView;
    private long launchSplashShownAtMs;
    /** From Android 12: the window's own splash, and the system splash when the launch showed one. */
    private View launchSplashView;
    private SplashScreenView systemSplashView;
    /** Set once the splash is asked to go; it goes after `MIN_LAUNCH_SPLASH_MS`, which sets `splashReleased`. */
    private boolean splashDismissed = false;
    private boolean splashReleased = false;
    private boolean bootErrorShown = false;
    private final Object pickerLock = new Object();
    private ActivityResultWaiter openWaiter;
    private ActivityResultWaiter saveWaiter;
    /** The current file, guarded by `pickerLock`; null when there is none. */
    private SaveHandle currentFile;
    private String pendingSystemBarsTheme;
    private boolean webBootReady;
    /** While a prompt is open Back dismisses it instead of leaving the app. */
    private boolean promptOpen;
    private OnBackInvokedCallback promptBackCallback;
    /** This instance only stood in for the running game and finished at once; it owns nothing to tear down. */
    private boolean duplicateLaunch;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        // After an installer's Open, the launcher icon stacks a second instance on the running game instead of
        // bringing it forward; finishing this one shows the game that is already running.
        if (!isTaskRoot() && isLauncherIntent(getIntent())) {
            duplicateLaunch = true;
            Log.i(LOG_IDENTITY, "launcher started a second instance over the running game; showing the running one");
            finish();
            return;
        }
        logStartupIdentity();

        webView = new WebView(this);
        webView.setBackgroundColor(Color.parseColor("#16181d"));
        WebSettings settings = webView.getSettings();
        settings.setJavaScriptEnabled(true);
        settings.setDomStorageEnabled(true);
        settings.setCacheMode(WebSettings.LOAD_NO_CACHE);
        webView.clearCache(true);
        webView.addJavascriptInterface(new AndroidFileBridge(), "__SudokuAndroidBridge");
        webView.setWebViewClient(new WebViewClient() {
            @Override
            public void onReceivedError(WebView view, WebResourceRequest request, WebResourceError error) {
                super.onReceivedError(view, request, error);
                if (request == null || !request.isForMainFrame()) return;
                final String msg = error != null ? String.valueOf(error.getDescription()) : "main frame load failed";
                showBootError("webview main-frame error: " + msg);
            }

            @Override
            public void onReceivedHttpError(WebView view, WebResourceRequest request, WebResourceResponse response) {
                super.onReceivedHttpError(view, request, response);
                if (request == null || !request.isForMainFrame()) return;
                final int code = response != null ? response.getStatusCode() : -1;
                showBootError("webview main-frame http error: " + code);
            }
        });
        webView.setWebChromeClient(new WebChromeClient() {
            @Override
            public boolean onConsoleMessage(ConsoleMessage message) {
                if (message == null) return true;
                // The client log posts its lines to the host, which writes them to logcat already; a line the
                // host never got comes back on the console with the unsent prefix and is written here instead.
                if (message.sourceId() != null && message.sourceId().endsWith(CLIENT_LOG_SCRIPT)
                    && !String.valueOf(message.message()).startsWith(CLIENT_LOG_UNSENT_PREFIX)) return true;
                final String rendered =
                    "JS console: " + message.message() + " @ " + message.sourceId() + ":" + message.lineNumber();
                switch (message.messageLevel()) {
                    case ERROR:
                        Log.e(LOG_IDENTITY, rendered);
                        break;
                    case WARNING:
                        Log.w(LOG_IDENTITY, rendered);
                        break;
                    case LOG:
                    case TIP:
                    case DEBUG:
                    default:
                        Log.d(LOG_IDENTITY, rendered);
                        break;
                }
                return true;
            }
        });

        launchSplashShownAtMs = SystemClock.elapsedRealtime();
        root = new FrameLayout(this);
        padClearOfSystemBars(root);
        root.addView(
            webView,
            new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT
            )
        );

        webView.loadUrl("about:blank");
        setContentView(root);
        coverLaunch();
        applySystemBarsTheme(THEME_DARK);

        JniHost.startHost(getFilesDir().getAbsolutePath(), new JniHost.ReadyCallback() {
            @Override
            public void onReady(String url) {
                runOnUiThread(() -> webView.loadUrl(url));
            }

            @Override
            public void onError(String message) {
                runOnUiThread(() -> showBootError(message));
            }
        });

        webView.postDelayed(() -> {
            if (splashDismissed) return;
            Log.w(LOG_IDENTITY, "Boot-ready signal not received before timeout; dismissing splash");
            showBootError("Timed out waiting for web boot-ready signal");
        }, SPLASH_BOOT_TIMEOUT_MS);
    }

    private static boolean isLauncherIntent(Intent intent) {
        return intent != null && Intent.ACTION_MAIN.equals(intent.getAction())
            && intent.hasCategory(Intent.CATEGORY_LAUNCHER);
    }

    private void logStartupIdentity() {
        final int uid = getApplicationInfo().uid;
        final int userId = uid / ANDROID_UID_PER_USER_RANGE;
        final File filesDir = getFilesDir();
        final File saveFile = new File(filesDir, DEFAULT_SAVE_FILENAME);
        final String version = appVersionString();
        Log.i(
            LOG_IDENTITY,
            "android identity: package=" + getPackageName() +
                " version=" + version +
                " userId=" + userId +
                " uid=" + uid +
                " filesDir=" + filesDir.getAbsolutePath() +
                " save=" + saveFile.getAbsolutePath() +
                " exists=" + saveFile.exists()
        );
    }

    private String appVersionString() {
        try {
            final PackageInfo info = getPackageManager().getPackageInfo(getPackageName(), 0);
            final String name = info.versionName != null && !info.versionName.isEmpty() ? info.versionName : "0";
            return name + "(" + info.getLongVersionCode() + ")";
        } catch (PackageManager.NameNotFoundException err) {
            Log.w(LOG_IDENTITY, "package info unavailable: " + err);
            return "unknown";
        }
    }

    /** Show the boot failure sentence; `reason` goes to logcat only. */
    private void showBootError(String reason) {
        if (bootErrorShown) return;
        bootErrorShown = true;
        // Core words a refused settings read, which no WebView advice can fix; the page and the toast
        // show that sentence, and this activity's own copy only for a failure core did not word.
        final String coreText = JniHost.startupFailureMessage();
        final String shown = coreText.isEmpty() ? BOOT_FAILED_MSG : coreText;
        // Core already logged the refusal's reason on its own line; repeating its sentence here would
        // carry the same event twice, so this line names only what the activity observed.
        Log.e(LOG_IDENTITY, coreText.isEmpty() ? "boot failed: " + reason : "boot failed: the settings read was refused");
        Toast.makeText(this, shown, Toast.LENGTH_LONG).show();
        webView.loadDataWithBaseURL(null, bootErrorHtml(shown), "text/html", "utf-8", null);
        dismissLaunchSplash();
    }

    /** The boot-failure page, carrying the sentence the player reads. */
    private static String bootErrorHtml(String text) {
        return "<!doctype html><html><head><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"></head>" +
            "<body style=\"margin:0;padding:16px;font-family:sans-serif;background:#16181d;color:#e6e6e6;\">" +
            "<p>" + text + "</p></body></html>";
    }

    @Override
    protected void onStop() {
        super.onStop();
        webView.evaluateJavascript(FLUSH_ON_CLOSE_JS, null);
    }

    /** Route Back to the open prompt, or give it back to the system when none is open. */
    private void setPromptOpen(boolean open) {
        promptOpen = open;
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return;
        if (open && promptBackCallback == null) {
            promptBackCallback = this::dismissPrompt;
            getOnBackInvokedDispatcher().registerOnBackInvokedCallback(OnBackInvokedDispatcher.PRIORITY_DEFAULT, promptBackCallback);
        } else if (!open && promptBackCallback != null) {
            getOnBackInvokedDispatcher().unregisterOnBackInvokedCallback(promptBackCallback);
            promptBackCallback = null;
        }
    }

    private void dismissPrompt() {
        webView.evaluateJavascript(DISMISS_PROMPT_JS, null);
    }

    /** Back before Android 13; later versions use the callback `setPromptOpen` registers. */
    @Override
    @SuppressWarnings("deprecation")
    public void onBackPressed() {
        if (promptOpen) {
            dismissPrompt();
            return;
        }
        super.onBackPressed();
    }

    @Override
    protected void onDestroy() {
        if (duplicateLaunch) {
            super.onDestroy();
            return;
        }
        cancelPendingPicks();
        if (!isChangingConfigurations()) {
            JniHost.stopHost();
        }
        super.onDestroy();
    }

    @Override
    protected void onActivityResult(int requestCode, int resultCode, Intent data) {
        super.onActivityResult(requestCode, resultCode, data);
        synchronized (pickerLock) {
            if (requestCode == REQUEST_OPEN_DOCUMENT && openWaiter != null) {
                openWaiter.complete(resultCode, data);
                openWaiter = null;
                return;
            }
            if (requestCode == REQUEST_CREATE_DOCUMENT && saveWaiter != null) {
                saveWaiter.complete(resultCode, data);
                saveWaiter = null;
                return;
            }
        }
        if (requestCode == REQUEST_CREATE_DOCUMENT && resultCode == RESULT_OK && data != null) {
            deleteIfEmpty(data.getData());
        }
    }

    /** A destroyed activity gets no picker result: end its waiting bridge calls as cancelled. */
    private void cancelPendingPicks() {
        synchronized (pickerLock) {
            if (openWaiter != null) openWaiter.complete(RESULT_CANCELED, null);
            if (saveWaiter != null) saveWaiter.complete(RESULT_CANCELED, null);
            openWaiter = null;
            saveWaiter = null;
        }
    }

    /** The picker creates the document before the app writes it; a create nobody waits for leaves it empty. */
    private void deleteIfEmpty(Uri uri) {
        if (uri == null) return;
        try (Cursor cursor = getContentResolver().query(uri, new String[]{OpenableColumns.SIZE}, null, null, null)) {
            if (cursor == null || !cursor.moveToFirst() || cursor.getLong(0) != 0) return;
            DocumentsContract.deleteDocument(getContentResolver(), uri);
            Log.i(LOG_IDENTITY, "deleted empty document from a pick no call was waiting for: " + uri);
        } catch (RuntimeException | IOException err) {
            Log.w(LOG_IDENTITY, "could not delete empty document " + uri + ": " + err);
        }
    }

    private int dpToPx(int dp) {
        return Math.round(TypedValue.applyDimension(
            TypedValue.COMPLEX_UNIT_DIP,
            dp,
            getResources().getDisplayMetrics()
        ));
    }

    /** From API 35 the window draws under the system bars: keep the game clear of them; the bars show the root's colour. */
    private static void padClearOfSystemBars(View view) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.VANILLA_ICE_CREAM) return;
        view.setOnApplyWindowInsetsListener((v, insets) -> {
            final Insets bars = insets.getInsets(WindowInsets.Type.systemBars() | WindowInsets.Type.displayCutout());
            v.setPadding(bars.left, bars.top, bars.right, bars.bottom);
            return WindowInsets.CONSUMED;
        });
    }

    private void applySystemBarsTheme(String themeName) {
        final boolean lightTheme = THEME_LIGHT.equals(themeName);
        final Window window = getWindow();
        if (window == null) return;
        final int chromeColor = lightTheme ? CHROME_LIGHT : CHROME_DARK;
        root.setBackgroundColor(chromeColor);
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.VANILLA_ICE_CREAM) colourSystemBars(window, chromeColor);
        final WindowInsetsController controller = window.getInsetsController();
        if (controller == null) return;
        final int lightMask = WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS
            | WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS;
        controller.setSystemBarsAppearance(lightTheme ? lightMask : 0, lightMask);
    }

    /** Below API 35 the system bars draw their own colour; from 35 they are transparent and the root's colour shows. */
    @SuppressWarnings("deprecation") // Deprecated from API 35 only; the one way to colour the bars on API 30-34.
    private static void colourSystemBars(Window window, int color) {
        window.setStatusBarColor(color);
        window.setNavigationBarColor(color);
    }

    private String resolveSystemBarsThemeFromSystem() {
        final int mask = getResources().getConfiguration().uiMode & Configuration.UI_MODE_NIGHT_MASK;
        return mask == Configuration.UI_MODE_NIGHT_YES ? THEME_DARK : THEME_LIGHT;
    }

    private void applyDeferredSystemBarsTheme() {
        final String theme =
            pendingSystemBarsTheme != null ? pendingSystemBarsTheme : resolveSystemBarsThemeFromSystem();
        pendingSystemBarsTheme = null;
        applySystemBarsTheme(theme);
    }

    /**
     * From Android 12 the system splash appears only for some launches (not a shell start), so the window draws its own
     * splash beneath it and, when the system splash is there, keeps that too; both go together on release. Before
     * Android 12 every launch has the theme's starting window, so holding the first draw keeps it up.
     */
    private void coverLaunch() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) {
            holdLaunchSplash();
            return;
        }
        launchSplashView = new View(this);
        // The build packages resources without generating R, so the drawable is found by name.
        launchSplashView.setBackgroundResource(getResources().getIdentifier("splash_background", "drawable", getPackageName()));
        root.addView(launchSplashView, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        getSplashScreen().setOnExitAnimationListener(view -> {
            if (splashReleased) view.remove();
            else systemSplashView = view;
        });
    }

    /** Removes the splash views `coverLaunch` keeps on Android 12 and later. */
    private void removeLaunchSplashViews() {
        if (launchSplashView != null) {
            root.removeView(launchSplashView);
            launchSplashView = null;
        }
        if (systemSplashView != null) {
            systemSplashView.remove();
            systemSplashView = null;
        }
    }

    /** Android's launch splash stays up until the window first draws; hold every draw until the splash is released. */
    private void holdLaunchSplash() {
        root.getViewTreeObserver().addOnPreDrawListener(new ViewTreeObserver.OnPreDrawListener() {
            @Override
            public boolean onPreDraw() {
                if (!splashReleased) return false;
                root.getViewTreeObserver().removeOnPreDrawListener(this);
                return true;
            }
        });
    }

    /** Release the splash once it has shown for `MIN_LAUNCH_SPLASH_MS`: the game replaces it. */
    private void dismissLaunchSplash() {
        if (splashDismissed) return;
        splashDismissed = true;
        final long elapsed = SystemClock.elapsedRealtime() - launchSplashShownAtMs;
        final long remaining = Math.max(0L, MIN_LAUNCH_SPLASH_MS - elapsed);
        root.postDelayed(() -> {
            splashReleased = true;
            removeLaunchSplashViews();
            if (webBootReady) applyDeferredSystemBarsTheme();
            root.invalidate();
        }, remaining);
    }

    /** One bridge result object; keys and values alternate. */
    private static String jsonResult(Object... keysAndValues) {
        final JSONObject out = new JSONObject();
        try {
            for (int i = 0; i + 1 < keysAndValues.length; i += 2) out.put((String) keysAndValues[i], keysAndValues[i + 1]);
        } catch (JSONException err) {
            Log.e(LOG_IDENTITY, "bridge result JSON failed: " + err);
            return JSON_FAILED_FALLBACK;
        }
        return out.toString();
    }

    private static String jsonCancelled() {
        return jsonResult(KEY_OK, false, KEY_CANCELLED, true);
    }

    private static String jsonFailed(String reason) {
        return jsonResult(KEY_OK, false, KEY_ERROR, reason);
    }

    private static String jsonFailed(String kind, Throwable cause) {
        return jsonFailed(kind + ": " + cause);
    }

    private static String jsonTaken(String name) {
        return jsonResult(KEY_OK, false, KEY_REASON, REASON_TAKEN, KEY_NAME, name);
    }

    /** A save succeeded; `bound` is the bound file's kind, left out when nothing is bound. */
    private String jsonSaveOk(String name) {
        return jsonResult(KEY_OK, true, KEY_NAME, name, KEY_BOUND, boundKind(), KEY_URI, currentUriText());
    }

    /** An open succeeded; `bound` is the bound file's kind, left out when nothing is bound. */
    private String jsonOpenOk(String name, String base64) {
        return jsonResult(KEY_OK, true, KEY_NAME, name, KEY_BASE64, base64, KEY_BOUND, boundKind(), KEY_URI, currentUriText());
    }

    /** The bound file's Uri as text for the page, null (left out of the answer) when nothing is bound. */
    private String currentUriText() {
        synchronized (pickerLock) {
            return currentFile == null ? null : currentFile.uri.toString();
        }
    }

    /**
     * Whether `bound` is the default file: the app's own entry `owned`, or a picked document in the default folder
     * under the default name. A picker returns a file as a document Uri (`primary:Download/Sudoku/<name>`), never
     * equal to MediaStore's Uri for it, so the id decides. The app need not own a picked file to write it: the
     * picker's grant is enough, so ownership does not gate the kind.
     */
    private boolean isDefaultFileEntry(Uri bound, String name, Uri owned) {
        if (owned != null && bound.equals(owned)) return true;
        if (!DEFAULT_SAVE_FILENAME.equals(name)) return false;
        if (!DocumentsContract.isDocumentUri(this, bound)) return false;
        final String defaultDocumentId = PRIMARY_VOLUME_DOC_PREFIX + DEFAULT_VISIBLE_SAVE_DIR + "/" + name;
        return defaultDocumentId.equals(DocumentsContract.getDocumentId(bound));
    }

    /** `default` for the default file in the default folder, else `other`; null when nothing is bound. */
    private String boundKind() {
        final Uri bound = currentUri();
        if (bound == null) return null;
        final String name = displayNameOf(bound, DEFAULT_SAVE_FILENAME);
        final Uri owned = findOwnedDefaultVisible(name);
        final String kind = isDefaultFileEntry(bound, name, owned) ? BOUND_DEFAULT : BOUND_OTHER;
        Log.d(LOG_IDENTITY, "bound kind " + kind + ": name=" + name + " bound=" + bound + " owned default entry=" + owned);
        return kind;
    }

    /** Decode the page's Base64 payload and hand the bytes to `save`; a bad payload fails the call. */
    private static String withPayload(String base64, Function<byte[], String> save) {
        final byte[] bytes;
        try {
            bytes = Base64.decode(base64, Base64.DEFAULT);
        } catch (IllegalArgumentException err) {
            return jsonFailed(FAILED_PAYLOAD, err);
        }
        return save.apply(bytes);
    }

    /** Make `uri` the current file, named as the provider names it, else `fallbackName`. */
    private void rememberCurrentFile(Uri uri, String fallbackName) {
        if (uri == null) return;
        final SaveHandle handle = new SaveHandle(uri, displayNameOf(uri, fallbackName));
        synchronized (pickerLock) {
            currentFile = handle;
        }
    }

    /**
     * The file the app saves to: where it is (`uri`) and the name the player sees. The one place this pair lives;
     * `config.json` keeps it between runs and the page hands it back at startup.
     */
    private static final class SaveHandle {
        final Uri uri;
        final String name;

        SaveHandle(Uri uri, String name) {
            this.uri = uri;
            this.name = name;
        }
    }

    private String currentNameOr(String fallback) {
        synchronized (pickerLock) {
            if (currentFile != null && !currentFile.name.isEmpty()) return currentFile.name;
        }
        return fallback;
    }

    /** The bound file, or null; a bound file deleted outside the app is unbound here, so nothing asks to replace it. */
    private Uri currentUri() {
        final Uri uri;
        synchronized (pickerLock) {
            uri = currentFile == null ? null : currentFile.uri;
        }
        if (uri == null || !isGone(uri)) return uri;
        Log.i(LOG_IDENTITY, "bound file " + uri + " is gone; unbinding it");
        forgetCurrentFileBinding(uri);
        return null;
    }

    /** Whether the provider no longer lists `uri`; a file it cannot answer for (e.g. no permission) is not gone. */
    private boolean isGone(Uri uri) {
        final String[] projection = new String[] { OpenableColumns.DISPLAY_NAME };
        try (Cursor cursor = getContentResolver().query(uri, projection, null, null, null)) {
            return cursor != null && !cursor.moveToFirst();
        } catch (RuntimeException err) {
            Log.i(LOG_IDENTITY, "expected: cannot look up bound file " + uri + "; keeping it bound (" + err + ")");
            return false;
        }
    }

    /** Drop the binding to `uri`, unless another file was bound meanwhile. */
    private void forgetCurrentFileBinding(Uri uri) {
        synchronized (pickerLock) {
            if (currentFile == null || !uri.equals(currentFile.uri)) return;
            currentFile = null;
        }
    }

    private ActivityResultWaiter beginWaiterFor(int requestCode) {
        final ActivityResultWaiter waiter = new ActivityResultWaiter();
        synchronized (pickerLock) {
            if (requestCode == REQUEST_OPEN_DOCUMENT) {
                openWaiter = waiter;
            } else if (requestCode == REQUEST_CREATE_DOCUMENT) {
                saveWaiter = waiter;
            }
        }
        return waiter;
    }

    private Intent awaitResultIntent(int requestCode, Intent intent) throws InterruptedException {
        final ActivityResultWaiter waiter = beginWaiterFor(requestCode);
        runOnUiThread(() -> startActivityForResult(intent, requestCode));
        waiter.await();
        if (waiter.resultCode != RESULT_OK || waiter.data == null) return null;
        return waiter.data;
    }

    private void rememberPersistedPermission(Intent data) {
        if (data == null || data.getData() == null) return;
        final int grantFlags = data.getFlags()
            & (Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_GRANT_WRITE_URI_PERMISSION);
        try {
            getContentResolver().takePersistableUriPermission(data.getData(), grantFlags);
        } catch (SecurityException err) {
            Log.i(LOG_IDENTITY, "expected: provider offers no persistable grant for " + data.getData() + "; runtime access still works (" + err + ")");
        }
    }

    private String displayNameOf(Uri uri, String fallback) {
        if (uri == null) return fallback;
        Cursor cursor = null;
        try {
            cursor = getContentResolver().query(uri, new String[]{OpenableColumns.DISPLAY_NAME}, null, null, null);
            if (cursor != null && cursor.moveToFirst()) {
                final int idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME);
                if (idx >= 0) {
                    final String name = cursor.getString(idx);
                    if (name != null && !name.isEmpty()) return name;
                }
            }
        } catch (RuntimeException err) {
            Log.w(LOG_IDENTITY, "display name query failed for " + uri + ": " + err);
        } finally {
            if (cursor != null) cursor.close();
        }
        try {
            final String docId = DocumentsContract.getDocumentId(uri);
            if (docId != null) {
                final int sep = docId.lastIndexOf(':');
                final String tail = sep >= 0 ? docId.substring(sep + 1) : docId;
                if (tail != null && !tail.isEmpty()) return tail;
            }
        } catch (RuntimeException err) {
            Log.i(LOG_IDENTITY, "expected: " + uri + " has no document id; using its path (" + err + ")");
        }
        final String segment = uri.getLastPathSegment();
        if (segment != null && !segment.isEmpty()) return segment;
        return fallback;
    }

    /** Every picker starts in the bound file's folder, else in the default folder; the player can still browse away. */
    private void startInGameFolder(Intent picker) {
        final Uri bound = currentUri();
        final Uri folder = bound != null ? folderOf(bound) : null;
        picker.putExtra(DocumentsContract.EXTRA_INITIAL_URI, folder != null ? folder : DocumentsContract.buildDocumentUri(
            EXTERNAL_STORAGE_DOCUMENTS_AUTHORITY, PRIMARY_VOLUME_DOC_PREFIX + DEFAULT_VISIBLE_SAVE_DIR));
    }

    /** The document folder holding `file`, or null when its provider cannot say (e.g. a MediaStore entry). */
    private Uri folderOf(Uri file) {
        if (!DocumentsContract.isDocumentUri(this, file)) return null;
        try {
            final DocumentsContract.Path path = DocumentsContract.findDocumentPath(getContentResolver(), file);
            if (path == null) return null;
            final List<String> ids = path.getPath();
            if (ids == null || ids.size() < 2) return null;
            return DocumentsContract.buildDocumentUri(file.getAuthority(), ids.get(ids.size() - 2));
        } catch (IOException | RuntimeException err) {
            Log.w(LOG_IDENTITY, "folder lookup failed for " + file + ": " + err);
            return null;
        }
    }

    /** Let the player pick a file of `mimeTypes` and read it; a saved game becomes the current file, a puzzle does not. */
    private String readViaPicker(String[] mimeTypes, boolean bindsFile, String fallbackName) {
        final Intent pick = new Intent(Intent.ACTION_OPEN_DOCUMENT);
        pick.addCategory(Intent.CATEGORY_OPENABLE);
        pick.setType(mimeTypes[0]);
        pick.putExtra(Intent.EXTRA_MIME_TYPES, mimeTypes);
        startInGameFolder(pick);
        pick.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
        if (bindsFile) {
            pick.addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION);
            pick.addFlags(Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION);
        }

        final Intent result;
        try {
            result = awaitResultIntent(REQUEST_OPEN_DOCUMENT, pick);
        } catch (InterruptedException err) {
            Thread.currentThread().interrupt();
            return jsonFailed(FAILED_INTERRUPTED, err);
        }
        if (result == null || result.getData() == null) return jsonCancelled();
        if (bindsFile) rememberPersistedPermission(result);
        final Uri uri = result.getData();
        final String name = displayNameOf(uri, fallbackName);

        try {
            final byte[] bytes = readAllBytes(uri);
            if (bytes == null) return jsonFailed(FAILED_OPEN);
            if (bindsFile) rememberCurrentFile(uri, name);
            final String base64 = Base64.encodeToString(bytes, Base64.NO_WRAP);
            return jsonOpenOk(name, base64);
        } catch (IOException err) {
            return jsonFailed(FAILED_OPEN, err);
        }
    }

    /** All the bytes of `uri`; null when the provider has no stream for it. */
    private byte[] readAllBytes(Uri uri) throws IOException {
        try (InputStream in = getContentResolver().openInputStream(uri)) {
            if (in == null) return null;
            final ByteArrayOutputStream out = new ByteArrayOutputStream();
            final byte[] buf = new byte[8192];
            int read;
            while ((read = in.read(buf)) != -1) out.write(buf, 0, read);
            return out.toByteArray();
        }
    }

    /** Read the current file for restore; a failure says why, and the page then restores from the host's copy. */
    private String readCurrentFile() {
        final Uri uri = currentUri();
        if (uri == null) return jsonFailed(FAILED_NO_CURRENT_FILE);
        try {
            final byte[] bytes = readAllBytes(uri);
            if (bytes == null) return jsonFailed(FAILED_OPEN);
            Log.i(LOG_IDENTITY, "restore read the current file " + uri);
            return jsonOpenOk(currentNameOr(""), Base64.encodeToString(bytes, Base64.NO_WRAP));
        } catch (IOException | SecurityException err) {
            Log.w(LOG_IDENTITY, "restore could not read the current file " + uri + ": " + err);
            return jsonFailed(FAILED_OPEN, err);
        }
    }

    /** Write `bytes` to `uri`; null when written, else the failure result. A missing backing file is reported distinctly so the caller can unbind and fall back. */
    private String writeBytes(Uri uri, byte[] bytes) {
        try (OutputStream out = getContentResolver().openOutputStream(uri, "w")) {
            if (out == null) return jsonFailed(FAILED_SAVE);
            out.write(bytes);
            out.flush();
            return null;
        } catch (FileNotFoundException err) {
            Log.i(LOG_IDENTITY, "expected: bound file backing is gone; falling back to a fresh default file (" + err + ")");
            return FAILED_GONE;
        } catch (IOException err) {
            return jsonFailed(FAILED_SAVE, err);
        }
    }

    /** Write the saved game to `uri` and bind it; a file this install has no permission for is reported as taken, and a gone file is unbound, deleted, and falls back to the default visible file. */
    private String saveBytesTo(Uri uri, byte[] bytes, String fallbackName) {
        final String failed;
        try {
            failed = writeBytes(uri, bytes);
        } catch (SecurityException err) {
            Log.w(LOG_IDENTITY, "no permission to write " + uri + ": " + err);
            return jsonTaken(fallbackName);
        }
        if (failed == null) {
            rememberCurrentFile(uri, fallbackName);
            return jsonSaveOk(currentNameOr(fallbackName));
        }
        if (FAILED_GONE.equals(failed)) {
            forgetCurrentFileBinding(uri);
            deleteDanglingEntry(uri);
            return saveToDefaultVisible(bytes, fallbackName);
        }
        return failed;
    }

    /** Remove a MediaStore entry whose backing file is gone, so a fresh default file can take its name. */
    private void deleteDanglingEntry(Uri uri) {
        try {
            getContentResolver().delete(uri, null, null);
        } catch (RuntimeException err) {
            Log.w(LOG_IDENTITY, "could not delete dangling entry " + uri + ": " + err);
        }
    }

    private Intent createDocumentIntent(String suggestedName, String mimeType) {
        final Intent create = new Intent(Intent.ACTION_CREATE_DOCUMENT);
        create.addCategory(Intent.CATEGORY_OPENABLE);
        create.setType(mimeType);
        create.putExtra(Intent.EXTRA_TITLE, suggestedName);
        startInGameFolder(create);
        create.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
        create.addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION);
        create.addFlags(Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION);
        return create;
    }

    /** Let the player name a new file of `mimeType` and write `bytes` there; a saved game becomes the current file, a puzzle does not. */
    private String writeViaCreatePicker(byte[] bytes, String suggestedName, String mimeType, boolean bindsFile) {
        final Intent result;
        try {
            result = awaitResultIntent(REQUEST_CREATE_DOCUMENT, createDocumentIntent(suggestedName, mimeType));
        } catch (InterruptedException err) {
            Thread.currentThread().interrupt();
            return jsonFailed(FAILED_INTERRUPTED, err);
        }
        if (result == null || result.getData() == null) return jsonCancelled();
        final Uri uri = result.getData();
        final String name = displayNameOf(uri, suggestedName);
        if (!bindsFile) {
            final String failed = writeBytes(uri, bytes);
            // A picker-created file cannot be gone; map the sentinel so a raw "gone" never reaches the bridge.
            return failed == null ? jsonSaveOk(name) : (FAILED_GONE.equals(failed) ? jsonFailed(FAILED_SAVE) : failed);
        }
        rememberPersistedPermission(result);
        return saveBytesTo(uri, bytes, name);
    }

    /**
     * Writes the default autosave file in shared Downloads/Sudoku (no picker) and makes it the current file.
     * A same-named file this install does not own (left by an earlier install) is never shadowed by a renamed copy;
     * the result reports it so core can ask the user to pick it or choose a new name.
     */
    private String saveToDefaultVisible(byte[] bytes, String suggestedName) {
        final String name = defaultVisibleName(suggestedName);
        final Uri owned = findOwnedDefaultVisible(name);
        if (owned != null) return saveBytesTo(owned, bytes, name);

        final ContentValues values = new ContentValues();
        values.put(MediaStore.MediaColumns.DISPLAY_NAME, name);
        values.put(MediaStore.MediaColumns.MIME_TYPE, MIME_OCTET_STREAM);
        values.put(MediaStore.MediaColumns.RELATIVE_PATH, DEFAULT_VISIBLE_SAVE_DIR);
        final Uri uri;
        try {
            uri = getContentResolver().insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values);
        } catch (RuntimeException err) {
            return jsonFailed(FAILED_SAVE, err);
        }
        if (uri == null) return jsonFailed(FAILED_SAVE);
        if (name.equals(displayNameOf(uri, name))) return saveBytesTo(uri, bytes, name);

        try {
            getContentResolver().delete(uri, null, null);
        } catch (RuntimeException err) {
            Log.w(LOG_IDENTITY, "could not delete renamed entry " + uri + ": " + err);
        }
        return jsonTaken(name);
    }

    private String saveViaPickExisting(byte[] bytes) {
        final Intent result;
        try {
            result = awaitResultIntent(REQUEST_OPEN_DOCUMENT, pickExistingIntent());
        } catch (InterruptedException err) {
            Thread.currentThread().interrupt();
            return jsonFailed(FAILED_INTERRUPTED, err);
        }
        if (result == null || result.getData() == null) return jsonCancelled();
        rememberPersistedPermission(result);
        final Uri uri = result.getData();
        return saveBytesTo(uri, bytes, displayNameOf(uri, DEFAULT_SAVE_FILENAME));
    }

    /** MediaStore only lists files this install owns, so a hit is ours to overwrite. */
    private static String defaultVisibleName(String suggestedName) {
        return (suggestedName == null || suggestedName.isEmpty()) ? DEFAULT_SAVE_FILENAME : suggestedName;
    }

    private Uri findOwnedDefaultVisible(String name) {
        final String[] projection = new String[] { MediaStore.MediaColumns._ID };
        final String selection =
            MediaStore.MediaColumns.RELATIVE_PATH + "=? AND " + MediaStore.MediaColumns.DISPLAY_NAME + "=?";
        final String[] args = new String[] { DEFAULT_VISIBLE_SAVE_DIR + "/", name };
        try (Cursor cursor = getContentResolver().query(
            MediaStore.Downloads.EXTERNAL_CONTENT_URI, projection, selection, args, null)) {
            if (cursor == null || !cursor.moveToFirst()) return null;
            return ContentUris.withAppendedId(MediaStore.Downloads.EXTERNAL_CONTENT_URI, cursor.getLong(0));
        } catch (RuntimeException err) {
            Log.w(LOG_IDENTITY, "default file lookup failed for " + name + ": " + err);
            return null;
        }
    }

    /** Lets the user grant this install write access to an existing file in the default folder. */
    private Intent pickExistingIntent() {
        final Intent pick = new Intent(Intent.ACTION_OPEN_DOCUMENT);
        pick.addCategory(Intent.CATEGORY_OPENABLE);
        pick.setType(MIME_OCTET_STREAM);
        pick.putExtra(Intent.EXTRA_MIME_TYPES, OPEN_MIME_TYPES);
        startInGameFolder(pick);
        pick.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
        pick.addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION);
        pick.addFlags(Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION);
        return pick;
    }

    /** One method per file step (`flows/android_steps.js`), plus the page's boot, theme, prompt and error signals. */
    private final class AndroidFileBridge {
        /** The bound file, else a new file the player names. */
        @JavascriptInterface
        public String save(String base64, String suggestedName) {
            return withPayload(base64, bytes -> {
                final Uri uri = currentUri();
                if (uri != null) return saveBytesTo(uri, bytes, currentNameOr(suggestedName));
                return writeViaCreatePicker(bytes, suggestedName, MIME_OCTET_STREAM, true);
            });
        }

        @JavascriptInterface
        public String saveAs(String base64, String suggestedName) {
            return withPayload(base64, bytes -> writeViaCreatePicker(bytes, suggestedName, MIME_OCTET_STREAM, true));
        }

        /** The bound file, else the default visible file. */
        @JavascriptInterface
        public String autosave(String base64, String suggestedName) {
            return withPayload(base64, bytes -> {
                final Uri uri = currentUri();
                if (uri == null) return saveToDefaultVisible(bytes, suggestedName);
                return saveBytesTo(uri, bytes, currentNameOr(suggestedName));
            });
        }

        /** Whether this install's default visible file is there; another install's file is not seen here and answers taken on write. */
        @JavascriptInterface
        public boolean defaultFileExists(String suggestedName) {
            return findOwnedDefaultVisible(defaultVisibleName(suggestedName)) != null;
        }

        @JavascriptInterface
        public String reclaimFile(String base64) {
            return withPayload(base64, bytes -> saveViaPickExisting(bytes));
        }

        @JavascriptInterface
        public String open() {
            return readViaPicker(OPEN_MIME_TYPES, true, OPENED_FALLBACK_NAME);
        }

        @JavascriptInterface
        public String importPuzzle() {
            return readViaPicker(PUZZLE_MIME_TYPES, false, "");
        }

        @JavascriptInterface
        public String exportPuzzle(String base64, String suggestedName) {
            return withPayload(base64, bytes -> writeViaCreatePicker(bytes, suggestedName, MIME_TEXT_PLAIN, false));
        }

        /** The page hands back the file the host remembers (`config.json`), so the next save goes there. */
        @JavascriptInterface
        public void setCurrentFile(String uri, String name) {
            if (uri == null || uri.isEmpty()) return;
            rememberCurrentFile(Uri.parse(uri), name);
        }

        /** The current file's bytes for restore, or why there are none. */
        @JavascriptInterface
        public String readCurrentFile() {
            return MainActivity.this.readCurrentFile();
        }

        @JavascriptInterface
        public String currentSudokuFileName() {
            return currentNameOr("");
        }

        /** The current file's Uri as text, or "" when there is none. */
        @JavascriptInterface
        public String currentFileUri() {
            final String uri = currentUriText();
            return uri == null ? "" : uri;
        }

        @JavascriptInterface
        public String currentBoundKind() {
            final String kind = boundKind();
            return kind == null ? "" : kind;
        }

        @JavascriptInterface
        public void setPromptOpen(boolean open) {
            runOnUiThread(() -> MainActivity.this.setPromptOpen(open));
        }

        /** The boot failure sentence; the page shows it instead of the browser's. */
        @JavascriptInterface
        public String bootFailedText() {
            return BOOT_FAILED_MSG;
        }

        @JavascriptInterface
        public void notifyWebBootReady() {
            runOnUiThread(() -> {
                webBootReady = true;
                if (splashReleased) applyDeferredSystemBarsTheme();
                dismissLaunchSplash();
            });
        }

        @JavascriptInterface
        public void setSystemBars(String themeName) {
            final String resolved = THEME_LIGHT.equals(themeName) ? THEME_LIGHT : THEME_DARK;
            runOnUiThread(() -> {
                // The bars stay dark until the splash is gone; releasing the splash applies the held theme.
                if (!webBootReady || !splashReleased) {
                    pendingSystemBarsTheme = resolved;
                    return;
                }
                applySystemBarsTheme(resolved);
            });
        }
    }

    private static final class ActivityResultWaiter {
        private final CountDownLatch done = new CountDownLatch(1);
        private int resultCode = Activity.RESULT_CANCELED;
        private Intent data = null;

        void complete(int code, Intent intent) {
            this.resultCode = code;
            this.data = intent;
            this.done.countDown();
        }

        /** No time bound: the player may take as long as they like in a picker; `onDestroy` ends a wait that can't finish. */
        void await() throws InterruptedException {
            done.await();
        }
    }
}
