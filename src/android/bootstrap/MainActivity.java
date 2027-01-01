package com.wigzell.sudoku_zig;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.ActivityNotFoundException;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Context;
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


import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileNotFoundException;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.util.List;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.Function;

public final class MainActivity extends Activity {
    private static final String LOG_IDENTITY = JniHost.logIdentity();
    private static final int REQUEST_OPEN_DOCUMENT = 2001;
    private static final int REQUEST_CREATE_DOCUMENT = 2002;
    private static final long MIN_LAUNCH_SPLASH_MS = 2000L;
    private static final long SPLASH_BOOT_TIMEOUT_MS = 12000L;
    private static final String MIME_OCTET_STREAM = "application/octet-stream";
    private static final String MIME_TEXT_PLAIN = "text/plain";
    private static final String PLAY_LISTING_URL_PREFIX = "https://play.google.com/store/apps/details?id=";
    private static final String SHARE_TEXT_PREFIX = "Try Sudoku Zig: ";
    private static final String PLAY_APP_URI_PREFIX = "market://details?id=";
    private static final String RATE_FAILED_MSG = "Can't open Google Play. Install the Play Store or a web browser and try again.";
    private static final String[] OPEN_MIME_TYPES = new String[] {
        MIME_OCTET_STREAM,
        MIME_TEXT_PLAIN,
    };
    private static final String[] PUZZLE_MIME_TYPES = new String[] { MIME_TEXT_PLAIN };
    private static final String DEFAULT_SAVE_FILENAME = JniHost.defaultSaveFile();
    private static final String OPENED_FALLBACK_NAME = "opened.sud";
    /** The page's Back: true when it pressed an open dialog's dismiss button or closed the open menu. */
    private static final String PAGE_BACK_JS = "window.__sudokuBack ? window.__sudokuBack() : false";
    /** The log line written when the whole app leaves the screen. */
    private static final String APP_BACKGROUND_LINE = "app moved to the background";
    /** The log line written when the app comes back on screen. */
    private static final String APP_FOREGROUND_LINE = "app moved to the foreground";
    /** Stops the page's one-second beat while the whole app is off screen; absent until the page has booted. */
    private static final String PAGE_IDLE_JS = "window.__sudokuIdle && window.__sudokuIdle()";
    /** Starts the page's beat again on return, redrawing at once. */
    private static final String PAGE_WAKE_JS = "window.__sudokuWake && window.__sudokuWake()";
    /** Tells the page a file another app handed over is waiting; the page then takes it from the bridge. */
    private static final String PAGE_INCOMING_JS = "window.__sudokuIncoming && window.__sudokuIncoming()";
    private static final String DEFAULT_VISIBLE_SAVE_DIR = Environment.DIRECTORY_DOWNLOADS + "/" + JniHost.defaultFolderName();
    private static final String CLIENT_LOG_SCRIPT = "/client_log.js";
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
    private String pendingSystemBarsTheme;
    private boolean webBootReady;
    /** This instance only stood in for the running game and finished at once; it owns nothing to tear down. */
    private boolean duplicateLaunch;
    /** The file another app handed over (a `VIEW` intent), until the page takes it; the adapter only holds it. */
    private final AtomicReference<Uri> incomingFile = new AtomicReference<>();
    /** The text another app shared (a `SEND` intent), until the page takes it; the adapter only holds it. */
    private final AtomicReference<String> incomingText = new AtomicReference<>();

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
        noteIncoming(getIntent());

        webView = new WebView(this);
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            OnBackInvokedCallback pageBack = this::sendBackToPage;
            getOnBackInvokedDispatcher().registerOnBackInvokedCallback(OnBackInvokedDispatcher.PRIORITY_DEFAULT, pageBack);
        }
        webView.setBackgroundColor(Color.parseColor("#16181d"));
        WebSettings settings = webView.getSettings();
        settings.setJavaScriptEnabled(true);
        settings.setDomStorageEnabled(true);
        settings.setCacheMode(WebSettings.LOAD_NO_CACHE);
        webView.clearCache(true);
        webView.addJavascriptInterface(new AndroidFileBridge(), "__SudokuAndroidBridge");
        SudokuApplication.visibility().addListener(pageIdle);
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

    /** A file arriving while the app runs or sits in the background: hold it, and tell the page if it has booted. */
    @Override
    protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        setIntent(intent);
        if (!noteIncoming(intent)) return;
        // Before boot the page finds the file itself when it wires up; there is nothing to call yet.
        if (webBootReady) webView.evaluateJavascript(PAGE_INCOMING_JS, null);
    }

    /** Hold what another app handed over, a shared text or a file; false when the intent carries neither. */
    private boolean noteIncoming(Intent intent) {
        return noteIncomingText(intent) || noteIncomingFile(intent);
    }

    /** Hold the text a `SEND` intent shares, logging its length only; false when the intent carries none. */
    private boolean noteIncomingText(Intent intent) {
        if (intent == null || !Intent.ACTION_SEND.equals(intent.getAction())) return false;
        final CharSequence shared = intent.getCharSequenceExtra(Intent.EXTRA_TEXT);
        if (shared == null || shared.length() == 0) return false;
        Log.i(LOG_IDENTITY, "incoming text offered: " + shared.length() + " characters");
        incomingText.set(shared.toString());
        return true;
    }

    /** Hold the file a `VIEW` intent names, logging it; false when the intent carries none. */
    private boolean noteIncomingFile(Intent intent) {
        if (intent == null || !Intent.ACTION_VIEW.equals(intent.getAction()) || intent.getData() == null) return false;
        final Uri uri = intent.getData();
        Log.i(LOG_IDENTITY, "incoming file offered: " + uri + " (type " + intent.getType() + ")");
        incomingFile.set(uri);
        return true;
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

    /** The share sheet over a plain-text invitation carrying this app's Play listing link. */
    private void shareApp() {
        final Intent send = new Intent(Intent.ACTION_SEND);
        send.setType(MIME_TEXT_PLAIN);
        send.putExtra(Intent.EXTRA_TEXT, SHARE_TEXT_PREFIX + PLAY_LISTING_URL_PREFIX + getPackageName());
        startActivity(Intent.createChooser(send, null));
    }

    /** Open this app's Play listing in the Play app, else in a browser; tell the player when neither is there. */
    private void rateApp() {
        final String id = getPackageName();
        try {
            startActivity(new Intent(Intent.ACTION_VIEW, Uri.parse(PLAY_APP_URI_PREFIX + id)));
            return;
        } catch (ActivityNotFoundException err) {
            Log.i(LOG_IDENTITY, "expected: no Play app to open the listing, trying a browser (" + err + ")");
        }
        try {
            startActivity(new Intent(Intent.ACTION_VIEW, Uri.parse(PLAY_LISTING_URL_PREFIX + id)));
        } catch (ActivityNotFoundException err) {
            Log.w(LOG_IDENTITY, "could not open the Play listing in the Play app or a browser: " + err);
            new AlertDialog.Builder(this).setMessage(RATE_FAILED_MSG).setPositiveButton(android.R.string.ok, null).show();
        }
    }

    /** Back goes to the page first; when it had nothing open (or has not booted), the system's own Back runs. */
    private void sendBackToPage() {
        webView.evaluateJavascript(PAGE_BACK_JS, handled -> {
            if (!"true".equals(handled)) systemBack();
        });
    }

    @SuppressWarnings("deprecation")
    private void systemBack() {
        super.onBackPressed();
    }

    /**
     * Back before Android 13; later versions use the callback `onCreate` registers.
     * Deprecated since API 33 but still the only Back hook on API 30-32 (minSdk is 30).
     */
    @SuppressWarnings("deprecation")
    @Override
    public void onBackPressed() {
        sendBackToPage();
    }

    /**
     * What the app does when it leaves or returns to the screen: logs the change, and idles the page's one-second beat
     * while it is away so the app does no work in the background.
     */
    private final AppVisibility.Listener pageIdle = new AppVisibility.Listener() {
        @Override
        public void onBackground() {
            Log.i(LOG_IDENTITY, APP_BACKGROUND_LINE);
            webView.evaluateJavascript(PAGE_IDLE_JS, null);
        }

        @Override
        public void onForeground() {
            Log.i(LOG_IDENTITY, APP_FOREGROUND_LINE);
            webView.evaluateJavascript(PAGE_WAKE_JS, null);
        }
    };

    @Override
    protected void onDestroy() {
        SudokuApplication.visibility().removeListener(pageIdle);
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
        SudokuApplication.visibility().setPickerOpen(false);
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

    /**
     * Hide or show the status and navigation bars. A swipe from the screen edge brings them back briefly; the page decides
     * when (a phone in landscape), this only applies it.
     */
    private void applySystemBarsHidden(boolean hidden) {
        final Window window = getWindow();
        if (window == null) return;
        final WindowInsetsController controller = window.getInsetsController();
        if (controller == null) return;
        controller.setSystemBarsBehavior(WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE);
        if (hidden) controller.hide(WindowInsets.Type.systemBars());
        else controller.show(WindowInsets.Type.systemBars());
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

    /** The handle for the file at `uri` that the call just bound as current. */
    private SaveHandle boundHandle(String name, Uri uri) {
        return SaveHandle.made(name, uri, isDefaultFile(uri));
    }

    /** A save to `uri` succeeded and bound it. */
    private BridgeResult savedTo(String name, Uri uri) {
        return BridgeResult.saved(name, boundHandle(name, uri));
    }

    /** An open of `uri` succeeded and bound it. */
    private BridgeResult openedFrom(String name, String base64, Uri uri) {
        return BridgeResult.opened(name, base64, boundHandle(name, uri));
    }

    /**
     * Whether `bound` is the default file: the app's own entry `owned`, or a picked document in the default folder
     * under the default name. A picker returns a file as a document Uri (`primary:Download/Sudoku/<name>`), never
     * equal to MediaStore's Uri for it, so the id decides. The app need not own a picked file to write it: the
     * picker's grant is enough, so ownership does not gate the answer.
     */
    private boolean isDefaultFileEntry(Uri bound, String name, Uri owned) {
        if (owned != null && bound.equals(owned)) return true;
        if (!DEFAULT_SAVE_FILENAME.equals(name)) return false;
        if (!DocumentsContract.isDocumentUri(this, bound)) return false;
        final String defaultDocumentId = PRIMARY_VOLUME_DOC_PREFIX + DEFAULT_VISIBLE_SAVE_DIR + "/" + name;
        return defaultDocumentId.equals(DocumentsContract.getDocumentId(bound));
    }

    /** Whether `bound` is the default file. */
    private boolean isDefaultFile(Uri bound) {
        final String name = displayNameOf(bound, DEFAULT_SAVE_FILENAME);
        final Uri owned = findOwnedDefaultVisible(name);
        final boolean isDefault = isDefaultFileEntry(bound, name, owned);
        Log.d(LOG_IDENTITY, "is default " + isDefault + ": name=" + name + " bound=" + bound + " owned default entry=" + owned);
        return isDefault;
    }

    /** Decode the page's Base64 payload and hand the bytes to `save`; a bad payload fails the call. */
    private static BridgeResult withPayload(String base64, Function<byte[], BridgeResult> save) {
        final byte[] bytes;
        try {
            bytes = Base64.decode(base64, Base64.DEFAULT);
        } catch (IllegalArgumentException err) {
            return BridgeResult.failed(BridgeFailure.PAYLOAD, err);
        }
        return save.apply(bytes);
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
        // The picker is part of the app's own flow, so the app is not off screen while it is open.
        SudokuApplication.visibility().setPickerOpen(true);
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

    /** Every picker starts in the folder of `bound` (the current file, or null), else in the default folder; the player can still browse away. */
    private void startInGameFolder(Intent picker, Uri bound) {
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
    private BridgeResult readViaPicker(String[] mimeTypes, boolean bindsFile, String fallbackName, Uri start) {
        final Intent pick = new Intent(Intent.ACTION_OPEN_DOCUMENT);
        pick.addCategory(Intent.CATEGORY_OPENABLE);
        pick.setType(mimeTypes[0]);
        pick.putExtra(Intent.EXTRA_MIME_TYPES, mimeTypes);
        startInGameFolder(pick, start);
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
            return BridgeResult.failed(BridgeFailure.INTERRUPTED, err);
        }
        if (result == null || result.getData() == null) return BridgeResult.cancelled();
        if (bindsFile) rememberPersistedPermission(result);
        final Uri uri = result.getData();
        final String name = displayNameOf(uri, fallbackName);

        try {
            final byte[] bytes = readAllBytes(uri);
            if (bytes == null) return BridgeResult.failed(BridgeFailure.OPEN);
            final String base64 = Base64.encodeToString(bytes, Base64.NO_WRAP);
            if (!bindsFile) return BridgeResult.opened(name, base64, null);
            return openedFrom(name, base64, uri);
        } catch (IOException err) {
            return BridgeResult.failed(BridgeFailure.OPEN, err);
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

    /** The saved game at `uri` another app handed over: its name and bytes; no file of ours is bound to the sender's Uri. */
    private BridgeResult readIncomingFile(Uri uri) {
        try {
            final byte[] bytes = readAllBytes(uri);
            if (bytes == null) return BridgeResult.failed(BridgeFailure.OPEN);
            final String lastSegment = uri.getLastPathSegment();
            final String name = displayNameOf(uri, lastSegment != null ? lastSegment : OPENED_FALLBACK_NAME);
            Log.i(LOG_IDENTITY, "read the incoming file " + uri + ": " + bytes.length + " bytes");
            return BridgeResult.opened(name, Base64.encodeToString(bytes, Base64.NO_WRAP), null);
        } catch (IOException | SecurityException err) {
            Log.w(LOG_IDENTITY, "could not read the incoming file " + uri + ": " + err);
            return BridgeResult.failed(BridgeFailure.OPEN, err);
        }
    }

    /** Read the current file for restore; a failure says why, and the page then restores from the host's copy. */
    private BridgeResult readCurrentFile(SaveHandle target) {
        final Uri uri = target.existingUri(getContentResolver());
        if (uri == null) return BridgeResult.failed(BridgeFailure.NO_CURRENT_FILE);
        try {
            final byte[] bytes = readAllBytes(uri);
            if (bytes == null) return BridgeResult.failed(BridgeFailure.OPEN);
            Log.i(LOG_IDENTITY, "restore read the current file " + uri);
            return openedFrom(displayNameOf(uri, ""), Base64.encodeToString(bytes, Base64.NO_WRAP), uri);
        } catch (IOException | SecurityException err) {
            Log.w(LOG_IDENTITY, "restore could not read the current file " + uri + ": " + err);
            return BridgeResult.failed(BridgeFailure.OPEN, err);
        }
    }

    /** Write `bytes` to `uri`; null when written, else the failure result. A missing backing file answers `BridgeResult.GONE` so the caller can unbind and fall back. */
    private BridgeResult writeBytes(Uri uri, byte[] bytes) {
        try (OutputStream out = getContentResolver().openOutputStream(uri, "w")) {
            if (out == null) return BridgeResult.failed(BridgeFailure.SAVE);
            out.write(bytes);
            out.flush();
            return null;
        } catch (FileNotFoundException err) {
            Log.i(LOG_IDENTITY, "expected: bound file backing is gone; falling back to a fresh default file (" + err + ")");
            return BridgeResult.GONE;
        } catch (IOException err) {
            return BridgeResult.failed(BridgeFailure.SAVE, err);
        }
    }

    /** Write the saved game to `uri` and bind it; a file this install has no permission for is reported as taken, and a gone file is unbound, deleted, and falls back to the default visible file. */
    private BridgeResult saveBytesTo(Uri uri, byte[] bytes, String fallbackName) {
        final BridgeResult failed;
        try {
            failed = writeBytes(uri, bytes);
        } catch (SecurityException err) {
            Log.w(LOG_IDENTITY, "no permission to write " + uri + ": " + err);
            return BridgeResult.taken(fallbackName);
        }
        if (failed == null) {
            return savedTo(displayNameOf(uri, fallbackName), uri);
        }
        if (failed.isGone()) {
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

    private Intent createDocumentIntent(String suggestedName, String mimeType, Uri start) {
        final Intent create = new Intent(Intent.ACTION_CREATE_DOCUMENT);
        create.addCategory(Intent.CATEGORY_OPENABLE);
        create.setType(mimeType);
        create.putExtra(Intent.EXTRA_TITLE, suggestedName);
        startInGameFolder(create, start);
        create.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
        create.addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION);
        create.addFlags(Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION);
        return create;
    }

    /** Let the player name a new file of `mimeType` and write `bytes` there; a saved game becomes the current file, a puzzle does not. */
    private BridgeResult writeViaCreatePicker(byte[] bytes, String suggestedName, String mimeType, boolean bindsFile, Uri start) {
        final Intent result;
        try {
            result = awaitResultIntent(REQUEST_CREATE_DOCUMENT, createDocumentIntent(suggestedName, mimeType, start));
        } catch (InterruptedException err) {
            Thread.currentThread().interrupt();
            return BridgeResult.failed(BridgeFailure.INTERRUPTED, err);
        }
        if (result == null || result.getData() == null) return BridgeResult.cancelled();
        final Uri uri = result.getData();
        final String name = displayNameOf(uri, suggestedName);
        if (!bindsFile) {
            final BridgeResult failed = writeBytes(uri, bytes);
            // A picker-created file cannot be gone; map it so GONE never reaches the bridge.
            if (failed == null) return BridgeResult.saved(name, null);
            return failed.isGone() ? BridgeResult.failed(BridgeFailure.SAVE) : failed;
        }
        rememberPersistedPermission(result);
        return saveBytesTo(uri, bytes, name);
    }

    /**
     * Writes the default autosave file in shared Downloads/Sudoku (no picker) and makes it the current file.
     * A same-named file this install does not own (left by an earlier install) is never shadowed by a renamed copy;
     * the result reports it so core can ask the user to pick it or choose a new name.
     */
    private BridgeResult saveToDefaultVisible(byte[] bytes, String suggestedName) {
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
            return BridgeResult.failed(BridgeFailure.SAVE, err);
        }
        if (uri == null) return BridgeResult.failed(BridgeFailure.SAVE);
        if (name.equals(displayNameOf(uri, name))) return saveBytesTo(uri, bytes, name);

        try {
            getContentResolver().delete(uri, null, null);
        } catch (RuntimeException err) {
            Log.w(LOG_IDENTITY, "could not delete renamed entry " + uri + ": " + err);
        }
        return BridgeResult.taken(name);
    }

    private BridgeResult saveViaPickExisting(byte[] bytes) {
        final Intent result;
        try {
            result = awaitResultIntent(REQUEST_OPEN_DOCUMENT, pickExistingIntent());
        } catch (InterruptedException err) {
            Thread.currentThread().interrupt();
            return BridgeResult.failed(BridgeFailure.INTERRUPTED, err);
        }
        if (result == null || result.getData() == null) return BridgeResult.cancelled();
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
        startInGameFolder(pick, null);
        pick.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
        pick.addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION);
        pick.addFlags(Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION);
        return pick;
    }

    /** One method per file step (`flows/android_steps.js`), plus the page's boot, theme, prompt and error signals. */
    private final class AndroidFileBridge {
        /** The file the page's SaveHandle JSON names while it is still there; null when it names none. */
        private Uri existingFileOf(String targetJson) {
            return SaveHandle.fromJson(targetJson).existingUri(getContentResolver());
        }

        /** The file `targetJson` names, else a new file the player names. */
        @JavascriptInterface
        public String save(String base64, String suggestedName, String targetJson) {
            final Uri uri = existingFileOf(targetJson);
            return withPayload(base64, bytes -> {
                if (uri != null) return saveBytesTo(uri, bytes, suggestedName);
                return writeViaCreatePicker(bytes, suggestedName, MIME_OCTET_STREAM, true, null);
            }).toJson();
        }

        /** A new file the player names; the picker starts beside the file `targetJson` names. */
        @JavascriptInterface
        public String saveAs(String base64, String suggestedName, String targetJson) {
            final Uri start = existingFileOf(targetJson);
            return withPayload(base64, bytes -> writeViaCreatePicker(bytes, suggestedName, MIME_OCTET_STREAM, true, start))
                .toJson();
        }

        /** The file `targetJson` names, else the default visible file. */
        @JavascriptInterface
        public String autosave(String base64, String suggestedName, String targetJson) {
            final Uri uri = existingFileOf(targetJson);
            return withPayload(base64, bytes -> {
                if (uri == null) return saveToDefaultVisible(bytes, suggestedName);
                return saveBytesTo(uri, bytes, suggestedName);
            }).toJson();
        }

        /** Whether the file `targetJson` names is still there; false when it names none or it was deleted. */
        @JavascriptInterface
        public boolean targetFileExists(String targetJson) {
            return existingFileOf(targetJson) != null;
        }

        /** Whether this install's default visible file is there; another install's file is not seen here and answers taken on write. */
        @JavascriptInterface
        public boolean defaultFileExists(String suggestedName) {
            return findOwnedDefaultVisible(defaultVisibleName(suggestedName)) != null;
        }

        @JavascriptInterface
        public String reclaimFile(String base64) {
            return withPayload(base64, bytes -> saveViaPickExisting(bytes)).toJson();
        }

        /** Pick a saved game; the picker starts beside the file `targetJson` names. */
        @JavascriptInterface
        public String open(String targetJson) {
            final Uri start = existingFileOf(targetJson);
            return readViaPicker(OPEN_MIME_TYPES, true, OPENED_FALLBACK_NAME, start).toJson();
        }

        /** The file another app handed over, once: its Uri as text, or "" when none is waiting. */
        @JavascriptInterface
        public String takeIncomingFile() {
            final Uri uri = incomingFile.getAndSet(null);
            if (uri != null) Log.i(LOG_IDENTITY, "page took the incoming file " + uri);
            return uri == null ? "" : uri.toString();
        }

        /**
         * The text on the system clipboard, or "" when it holds none. The page's own clipboard read is refused
         * by the WebView, so Paste asks here; only the text is logged by length.
         */
        @JavascriptInterface
        public String readClipboard() {
            final ClipboardManager manager = (ClipboardManager) getSystemService(Context.CLIPBOARD_SERVICE);
            final ClipData clip = manager == null ? null : manager.getPrimaryClip();
            if (clip == null || clip.getItemCount() == 0) return "";
            final CharSequence text = clip.getItemAt(0).coerceToText(MainActivity.this);
            final String read = text == null ? "" : text.toString();
            Log.i(LOG_IDENTITY, "page read the clipboard: " + read.length() + " characters");
            return read;
        }

        /** The text another app shared, once: the text itself, or "" when none is waiting. */
        @JavascriptInterface
        public String takeIncomingText() {
            final String text = incomingText.getAndSet(null);
            if (text != null) Log.i(LOG_IDENTITY, "page took the incoming text: " + text.length() + " characters");
            return text == null ? "" : text;
        }

        /** Read the file `uriText` names, reporting its name and bytes and binding nothing. */
        @JavascriptInterface
        public String openIncoming(String uriText) {
            return readIncomingFile(Uri.parse(uriText)).toJson();
        }

        @JavascriptInterface
        public String importPuzzle() {
            return readViaPicker(PUZZLE_MIME_TYPES, false, "", null).toJson();
        }

        @JavascriptInterface
        public String exportPuzzle(String base64, String suggestedName) {
            return withPayload(base64, bytes -> writeViaCreatePicker(bytes, suggestedName, MIME_TEXT_PLAIN, false, null))
                .toJson();
        }

        /** The bytes of the file `targetJson` names for restore, or why there are none. */
        @JavascriptInterface
        public String readCurrentFile(String targetJson) {
            return MainActivity.this.readCurrentFile(SaveHandle.fromJson(targetJson)).toJson();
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

        /** Open the system share sheet with the app's invitation; the player edits the text in the target app. */
        @JavascriptInterface
        public void shareApp() {
            runOnUiThread(() -> MainActivity.this.shareApp());
        }

        /** Open the app's Play listing; the Java side owns the fallbacks and the failure dialog. */
        @JavascriptInterface
        public void rateApp() {
            runOnUiThread(() -> MainActivity.this.rateApp());
        }

        /** Core's save_guard flow ended (the game was saved, discarded or clean): go back as the system does. */
        @JavascriptInterface
        public void saveGuardDone() {
            runOnUiThread(() -> MainActivity.this.systemBack());
        }

        /** Hide or show the system bars as the page asks. */
        @JavascriptInterface
        public void setSystemBarsHidden(boolean hidden) {
            runOnUiThread(() -> applySystemBarsHidden(hidden));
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
