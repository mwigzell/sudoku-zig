package com.wigzell.sudoku_zig.test;

// File bridge scenarios on a real device: drive the installed app's UI and the system pickers, check MediaStore and the app's files.
import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertNotEquals;
import static org.junit.Assert.assertNotNull;
import static org.junit.Assert.assertTrue;
import static org.junit.Assert.fail;

import android.app.UiAutomation;
import android.content.res.Resources;
import android.graphics.Bitmap;
import android.graphics.Color;
import android.graphics.Rect;
import android.os.Build;
import android.os.ParcelFileDescriptor;
import android.os.RemoteException;
import android.os.SystemClock;
import android.util.Base64;
import android.util.Xml;

import androidx.test.platform.app.InstrumentationRegistry;
import androidx.test.uiautomator.By;
import androidx.test.uiautomator.BySelector;
import androidx.test.uiautomator.Direction;
import androidx.test.uiautomator.UiDevice;
import androidx.test.uiautomator.UiObject2;
import androidx.test.uiautomator.Until;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.io.StringReader;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Set;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

import org.junit.After;
import org.junit.Before;
import org.junit.Rule;
import org.junit.Test;
import org.junit.rules.TestWatcher;
import org.junit.runner.Description;
import org.xmlpull.v1.XmlPullParser;
import org.xmlpull.v1.XmlPullParserException;

public final class FileBridgeTest {
    private static final String APP = "com.wigzell.sudoku_zig";
    /** Pushed by the host script so a test can reinstall the app. */
    private static final String APP_APK_ON_DEVICE = "/data/local/tmp/sudoku-app.apk";
    /** The app's private files and preferences, kept across a reinstall. */
    /** Screenshots and window hierarchies of failed tests; the host script pulls them. */
    private static final String FAILURE_DIR = "/data/local/tmp/sudoku-test-failure";
    private static final String OTHER_FOLDER = "/storage/emulated/0/Download";
    private static final String SAVE_FOLDER_NAME = "Sudoku";
    private static final String SAVE_DIR = "/sdcard/Download/" + SAVE_FOLDER_NAME;
    /** Preferences file an older app kept the bound file in; a newer app must start fine over it. */
    private static final String OLD_BINDING_PREFS = "shared_prefs/sudoku_file_binding.xml";
    private static final String SAVE_RELATIVE_PATH = "Download/Sudoku/";
    private static final String DEFAULT_NAME = "sudoku.sud";
    private static final String DEFAULT_PATH = SAVE_DIR + "/" + DEFAULT_NAME;
    /** A game file kept in the app's own files, offered the way another app offers one. */
    private static final String RECEIVED_NAME = "received.sud";
    /** A sudoku.coach Current State with 25 givens and 28 digits the player entered. */
    private static final String COACH_STATE = "SCv7_32_f2ebakiddf1j037t5uv3c1npbfkjapfcnrhtg89k4o2440j9afccdvnr4j3uiegqfbd9tc95bcfuuaf4aeq57ltsegfl3r6b88ecevksku9thfuife6c6stc5vnq442jdgbffb8gdlrojgt1detj7p89c1s07o104jft5llkgf3p5329hs33019iri9c5mf4e8egcl30n50691jaikh8kfo6676aee6tho84g1g9u2mb9l302h1cjki8ta6uo32ih4j4r9kme74sroqg0fmko9nous4qlm7nakuj8najjshv6e75kk3eid2an1dtloflfiu3p9t8q95ev99ib834g1l4m4ef1r5qg395n6r22oiucej5qoj2tu452oopvan489nnvhs1b6sdn1kipksnuflb64traoqlp5cbsab9v6j75pejf2eauvv96ra8k1ppus85vnrctiqqc";
    private static final String RECEIVED_URI = "file:///data/user/0/" + APP + "/files/" + RECEIVED_NAME;
    private static final Pattern DEFAULT_OR_RENAMED = Pattern.compile("sudoku( \\(\\d+\\))?\\.sud");
    /** Name typed into the create picker; the picker may add " (1)" if its folder already has one. */
    private static final String CHOSEN_NAME = "bridge-test.sud";
    /** A puzzle export is a text file; the name tells it from a saved game. */
    private static final String EXPORT_NAME = "bridge-test-puzzle.txt";
    private static final String CHOSEN_NAME_LIKE = "bridge-test%";
    /** Auto Save on; `%b` is Auto Restore. */
    private static final String AUTO_SAVE_CONFIG_FMT =
        "{\"config\":{\"difficulty\":\"easy\",\"log_level\":\"info\",\"theme\":\"system\",\"show_region\":false,"
            + "\"warn_solvability\":false,\"auto_restore\":%b,\"auto_new\":false,\"auto_save\":true}}";
    /** Auto Save off: Save is on offer and writes the handle's file. */
    private static final String AUTO_SAVE_OFF_CONFIG = AUTO_SAVE_CONFIG_FMT.replace("\"auto_save\":true", "\"auto_save\":false");
    /** Auto New and Auto Save on, Auto Restore on: the solved board offers New game at the win and at launch. */
    private static final String AUTO_NEW_CONFIG =
        "{\"config\":{\"difficulty\":\"easy\",\"log_level\":\"info\",\"theme\":\"system\",\"show_region\":false,"
            + "\"warn_solvability\":false,\"auto_restore\":true,\"auto_new\":true,\"auto_save\":true}}";
    /** Auto Save on, Always Replace off: the app's own default file asks before it is replaced. */
    private static final String ALWAYS_REPLACE_OFF_CONFIG =
        "{\"config\":{\"difficulty\":\"easy\",\"log_level\":\"info\",\"theme\":\"system\",\"show_region\":false,"
            + "\"warn_solvability\":false,\"auto_restore\":false,\"auto_new\":false,\"auto_save\":true,"
            + "\"always_replace\":false}}";
    /** Auto Pencil off: the manual game, where Pencil makes a digit toggle the player's own mark. */
    private static final String AUTO_PENCIL_OFF_CONFIG =
        "{\"config\":{\"difficulty\":\"easy\",\"log_level\":\"info\",\"theme\":\"system\",\"show_region\":false,"
            + "\"warn_solvability\":false,\"auto_restore\":false,\"auto_new\":false,\"auto_save\":true,"
            + "\"auto_pencil\":false}}";
    /** Light theme, nothing to restore. */
    private static final String LIGHT_THEME_CONFIG =
        "{\"config\":{\"difficulty\":\"easy\",\"log_level\":\"info\",\"theme\":\"light\",\"show_region\":false,"
            + "\"warn_solvability\":false,\"auto_restore\":false,\"auto_new\":false,\"auto_save\":false}}";

    /** Theme System, nothing to restore: the page takes its theme from the phone. */
    private static final String SYSTEM_THEME_CONFIG =
        "{\"config\":{\"difficulty\":\"easy\",\"log_level\":\"info\",\"theme\":\"system\",\"show_region\":false,"
            + "\"warn_solvability\":false,\"auto_restore\":false,\"auto_new\":false,\"auto_save\":false}}";

    /** Settings bytes that cannot parse: the store refuses them, so the boot stops before it serves. */
    private static final String CORRUPT_CONFIG = "{\"config\":{";
    /**
     * The advice core's refusal sentence names, which the WebView fallback does not. The exact sentence
     * is pinned by core's own sentence test; Android has no bridge to that constant, so this test pins
     * the rendering path by its distinguishing advice instead of re-spelling the whole copy.
     */
    private static final String SETTINGS_REFUSAL_ADVICE = "Android Settings app";
    /** The app's readiness timeout is 8 s, so a refusal reported later than this came from that timeout. */
    private static final long BOOT_REFUSAL_WAIT_MS = 7_000;

    /** Launch frames are sampled for this long; the splash shows for a minimum time, then gives way to the game.
     * The splash can hold for several seconds (boot-ready plus the minimum), so the watch must outlast it to
     * observe the bars taking the theme after it releases. */
    private static final long LAUNCH_WATCH_MS = 30_000;
    /** Inset from the WebView's corner for sampling the page background. */
    private static final int CORNER_INSET_PX = 4;
    private static final int DARK_RGB_SUM = 120;
    private static final int LIGHT_RGB_SUM = 600;
    private static final Pattern MEDIA_ROW =
        Pattern.compile("_id=(\\d+), _display_name=(.*), owner_package_name=(.*)$");
    private static final Pattern MEDIA_PATH = Pattern.compile("_data=(.*)$");
    /** The current file's name in `config.json`: the last path segment of its `locator` member. */
    private static final Pattern CURRENT_FILE_NAME = Pattern.compile("\"locator\"\\s*:\\s*\"(?:[^\"]*/)?([^\"/]+)\"");
    /** The log line written when the whole app leaves the screen. */
    private static final String APP_BACKGROUND_LOG = "app moved to the background";
    /** The log line written when the app comes back on screen. */
    private static final String APP_FOREGROUND_LOG = "app moved to the foreground";
    /** The menubar's stopwatch time, the one element that shows the clock's text. */
    private static final String STOPWATCH_LABEL = "stopwatch-desktop";
    /** The stopwatch text's minutes and seconds, with an optional leading hours part. */
    private static final Pattern STOPWATCH_TIME = Pattern.compile("(?:(\\d+):)?(\\d+):(\\d+)");
    /** How long the background and foreground lines must stay unchanged to count as settled. */
    private static final long LOG_QUIET_MS = 2_000;
    /** How long the game counts before the app leaves, so the clock has moved off zero. */
    private static final long COUNT_BEFORE_AWAY_MS = 2_000;
    /** How long the clock is watched after the app returns, to see it count. */
    private static final long COUNT_AFTER_RETURN_MS = 2_500;
    /** How long the app stays away; the time counted on return must be well short of it. */
    private static final long AWAY_MS = 6_000;
    /** The host's log line for a write of the current file's pointer. */
    private static final Pattern CURRENT_FILE_WRITE = Pattern.compile("current-file write: ");
    /** The bridge's log line for a restore that read the current file itself. */
    private static final Pattern RESTORE_FROM_CURRENT_FILE = Pattern.compile("restore read the current file");
    /** A line core's generator writes: core's own log lines reach logcat through the client log. */
    private static final Pattern CORE_GENERATION_LOG = Pattern.compile("client-log \\[puzzle_gen\\] generation started");
    /** Core's own line when its cancel poll stopped a run; a Worker that was only terminated writes none. */
    private static final Pattern CORE_GENERATION_STOPPED_LOG =
        Pattern.compile("client-log \\[puzzle_gen\\] expected: generation stopped by the player");
    private static final Pattern JS_READY_LOG = Pattern.compile("client-log \\[startup\\] ready");
    private static final Pattern CONSOLE_COPY_LOG = Pattern.compile("JS console: .*client_log\\.js");
    private static final Pattern BOUNDS = Pattern.compile("\\[(\\d+),(\\d+)\\]\\[(\\d+),(\\d+)\\]");
    private static final String COLUMN_LABELS = "ABCDEFGHI";
    /** A cell's content description ("B3, empty", "C1, 3, given"): column letter, row digit, then the digit or "empty". */
    private static final Pattern CELL_LABEL = Pattern.compile("([A-I])([1-9]), (empty|[1-9])(?:, .*)?");
    private static final int CELL_COL_GROUP = 1;
    private static final int CELL_ROW_GROUP = 2;
    private static final int CELL_VALUE_GROUP = 3;
    /** The value part of a cell label that holds no digit. */
    private static final String CELL_EMPTY = "empty";
    /** The digit a move on a generated board enters; any digit will do, the board's solution is unknown. */
    private static final String ANY_DIGIT = "1";
    /** Where `firstEmptyCellCenter` puts the cell's row and column, after {x, y, pitch}. */
    private static final int CELL_ROW = 3;
    private static final int CELL_COL = 4;
    /**
     * The one puzzle every test plays from (core's `easy_str`), loaded by Import: a test that is not about New or
     * generation never plays a generated game, so its start, its empty cells and its fills are the same on every run.
     */
    private static final String KNOWN_PUZZLE =
        "003020600900305001001806400008102900700000008006708200002609500800203009005010300";
    /** Its solution (core's `base_solution`): a fill that is the solution digit never conflicts, so Solve stays on offer. */
    private static final String KNOWN_SOLUTION =
        "483921657967345821251876493548132976729564138136798245372689514814253769695417382";
    /** How many cells the known puzzle gives; a loaded board shows exactly this many digits. */
    private static final int KNOWN_GIVENS = 32;
    private static final String KNOWN_PUZZLE_NAME = "known-puzzle.txt";
    /** In the default folder, where both pickers open, so the test finds it without navigating. */
    private static final String KNOWN_PUZZLE_PATH = SAVE_DIR + "/" + KNOWN_PUZZLE_NAME;
    /** The marks' CSS floor (8px, which is 8dp in a WebView): the smallest a mark may be drawn. */
    private static final int MARK_FLOOR_DP = 8;
    private static final int DIGIT_COUNT = 9;
    private static final int MARK_GRID = 3;
    /** How far a pixel's RGB sum must differ from its slot's background to count as a mark's ink. */
    private static final int INK_CONTRAST = 150;
    /** Screen reads while the marks draw: few and spaced, since each is a full-screen capture. */
    private static final int MARK_SCREEN_READS = 5;
    private static final long MARK_SCREEN_READ_GAP_MS = 1_000;
    // Page ids: the prompt dialog (core's question, its cancel button on the left, its answer on the right)
    // and the file label in the menu bar.
    private static final String MENU_TOGGLE = "menu-toggle";
    /** The invitation the app shares; spelled out here because Java has no shared text constant to read. */
    private static final String SHARE_TEXT_PREFIX = "Try Sudoku Zig: ";
    private static final String PLAY_LISTING_URL_PREFIX = "https://play.google.com/store/apps/details?id=";
    private static final String PLAY_APP_URI_PREFIX = "market://details?id=";
    /** The sentence the app shows when neither the Play app nor a browser opens. */
    private static final String RATE_FAILED_MSG = "Can't open Google Play. Install the Play Store or a web browser and try again.";
    private static final String PLAY_APP = "com.android.vending";
    /** The apps on the test image that answer an https link. */
    private static final String[] BROWSER_APPS = { "com.android.chrome", "org.chromium.webview_shell" };
    /** The one place this suite pins the unsaved-game question's wording (core's NOT_SAVED_TEXT). */
    private static final String NOT_SAVED_QUESTION = "Your game is not saved.";
    private static final String PUZZLE_LENGTH_SENTENCE = "A puzzle in Simple Line Format must have exactly 81 characters.";
    private static final String NO_PUZZLE_ON_CLIPBOARD_SENTENCE = "There is no puzzle on the clipboard to paste.";
    private static final String ASK_TEXT = "prompt-dialog-text";
    private static final String ASK_OK = "prompt-dialog-button-1";
    private static final String ASK_CANCEL = "prompt-dialog-button-0";
    /** The one button of a message dialog: the same button 0 as Cancel on a question. */
    private static final String ASK_SINGLE_BUTTON = "prompt-dialog-button-0";
    private static final String FILE_LABEL = "current-file-desktop";
    private static final String WEB_VIEW = "android.webkit.WebView";
    // DocumentsUI views: a listed file's name, the create picker's name field, and its Save button.
    private static final String PICKER_ITEM_NAME = "android:id/title";
    private static final String PICKER_FILE_LIST = "com.google.android.documentsui:id/dir_list";
    /** How far up one swipe moves the picker's file list, as a share of its height. */
    private static final float PICKER_SWIPE_PERCENT = 0.5f;
    private static final String PICKER_NAME_FIELD = "android:id/title";
    private static final String PICKER_SAVE = "android:id/button1";
    private static final int PICKER_BACK_LIMIT = 5;
    private static final long UI_WAIT_MS = 20_000;
    /** How far in from the page's top-left corner a tap lands: on a modal's backdrop, clear of its centred box. */
    private static final int BACKDROP_INSET_PX = 8;
    /** The developer option "Don't keep activities". */
    private static final String ALWAYS_FINISH_ACTIVITIES = "always_finish_activities";
    /** Longer than a minute in a picker. */
    private static final long LONG_PICK_MS = 65_000;
    private static final String EMPTY_FILE_HASH = "d41d8cd98f00b204e9800998ecf8427e";
    private static final long GENERATE_WAIT_MS = 180_000;
    /** How long a write the app must not make is given to show up before its absence is believed. */
    private static final long NO_WRITE_WAIT_MS = 3_000;
    private static final long POLL_MS = 250;
    /** The gap between two reads that must agree before a value counts as settled. */
    private static final long SETTLE_MS = 750;
    private static final long NODE_CACHE_WAIT_MS = 2_000;

    private UiDevice device;
    /** Cells this test filled; a clashing digit is not reported in the accessibility text, so track them here. */
    private final Set<String> tappedCells = new HashSet<>();
    /** Whether the board is the known puzzle (or a game saved from it); a game from New is random and has no known solution. */
    private boolean knownGame;

    @Rule
    public final TestWatcher keepFailureScreen = new TestWatcher() {
        @Override
        protected void failed(Throwable e, Description description) {
            try {
                final String base = FAILURE_DIR + "/" + description.getMethodName();
                final ByteArrayOutputStream xml = new ByteArrayOutputStream();
                device.dumpWindowHierarchy(xml);
                sh("mkdir -p " + FAILURE_DIR + "\n"
                    + "screencap -p " + base + ".png\n"
                    + "base64 -d > " + base + ".xml <<'EOF'\n"
                    + Base64.encodeToString(xml.toByteArray(), Base64.DEFAULT)
                    + "EOF\n");
            } catch (IOException | RuntimeException ignored) {
                // The failure itself is what the run reports.
            }
        }
    };

    /** One MediaStore row in the visible save folder. */
    private static final class MediaEntry {
        final long id;
        final String name;
        final String owner;

        MediaEntry(long id, String name, String owner) {
            this.id = id;
            this.name = name;
            this.owner = owner;
        }

        @Override
        public String toString() {
            return name + " (id " + id + ", owner " + owner + ")";
        }
    }

    /** One node of a `dumpWindowHierarchy` snapshot. */
    private static final class SnapshotNode {
        final String resourceId;
        final String className;
        final String text;
        /** The accessibility label (`content-desc`): where the page puts a cell's words. */
        final String description;
        final Rect bounds;

        SnapshotNode(String resourceId, String className, String text, String description, Rect bounds) {
            this.resourceId = resourceId;
            this.className = className;
            this.text = text;
            this.description = description;
            this.bounds = bounds;
        }

        static List<SnapshotNode> parse(String xml) throws IOException {
            final List<SnapshotNode> nodes = new ArrayList<>();
            try {
                final XmlPullParser parser = Xml.newPullParser();
                parser.setInput(new StringReader(xml));
                for (int ev = parser.getEventType(); ev != XmlPullParser.END_DOCUMENT; ev = parser.next()) {
                    if (ev != XmlPullParser.START_TAG || !"node".equals(parser.getName())) continue;
                    final Matcher b = BOUNDS.matcher(attr(parser, "bounds"));
                    if (!b.matches()) continue;
                    nodes.add(new SnapshotNode(
                        attr(parser, "resource-id"),
                        attr(parser, "class"),
                        attr(parser, "text"),
                        attr(parser, "content-desc"),
                        new Rect(Integer.parseInt(b.group(1)), Integer.parseInt(b.group(2)), Integer.parseInt(b.group(3)), Integer.parseInt(b.group(4)))));
                }
            } catch (XmlPullParserException err) {
                throw new IOException("unreadable window hierarchy", err);
            }
            return nodes;
        }

        private static String attr(XmlPullParser parser, String name) {
            final String value = parser.getAttributeValue(null, name);
            return value == null ? "" : value;
        }
    }

    /** A cleared app with Auto Save on, and no default save file, renamed copy or chosen-name file. */
    @Before
    public void freshAppWithAutoSave() throws IOException {
        device = UiDevice.getInstance(InstrumentationRegistry.getInstrumentation());
        sh("am force-stop " + APP + "\n"
            + "pm clear " + APP + "\n"
            + "rm -f " + DEFAULT_PATH + " " + SAVE_DIR + "/sudoku\\ \\(*\\).sud\n");
        deleteChosenNameFiles();
        // The fixed prelude every test starts from: a clean app, Auto New off, and the known puzzle waiting to be imported.
        sh("mkdir -p " + SAVE_DIR + "\n" + "printf '%s' '" + KNOWN_PUZZLE + "' > " + KNOWN_PUZZLE_PATH + "\n");
        writeAutoSaveConfig(false);
        knownGame = false;
    }

    @After
    public void removeChosenNameFiles() throws IOException {
        deleteChosenNameFiles();
        sh("rm -f " + KNOWN_PUZZLE_PATH + "\n");
    }

    /** The page's background as drawn now: a pixel in the WebView's bottom-left corner, clear of the board and pad. */
    private int pageBackgroundRgbSum() {
        final Rect page = need(By.clazz(WEB_VIEW), UI_WAIT_MS).getVisibleBounds();
        final Bitmap frame = InstrumentationRegistry.getInstrumentation().getUiAutomation().takeScreenshot();
        assertNotNull("no screenshot", frame);
        final int sum = rgbSum(frame.getPixel(page.left + CORNER_INSET_PX, page.bottom - CORNER_INSET_PX));
        frame.recycle();
        return sum;
    }

    /** Poll until the page background is dark (or light), since the page applies its theme after it boots. */
    private void awaitPageTheme(boolean dark, String when) {
        final long deadline = SystemClock.uptimeMillis() + UI_WAIT_MS;
        int sum = pageBackgroundRgbSum();
        while (SystemClock.uptimeMillis() < deadline) {
            sum = pageBackgroundRgbSum();
            if (dark ? sum < DARK_RGB_SUM : sum > LIGHT_RGB_SUM) return;
            SystemClock.sleep(POLL_MS);
        }
        fail("the page is not " + (dark ? "dark " : "light ") + when + " (background rgb sum " + sum + ")");
    }

    /** With the app's theme on System the page follows the phone's dark mode, at launch and when the mode flips. */
    @Test
    public void theSystemThemeFollowsThePhonesDarkMode() throws IOException {
        writeConfig(SYSTEM_THEME_CONFIG);
        try {
            sh("cmd uimode night yes\n");
            sh("am force-stop " + APP + "\n");
            launchApp();
            awaitPageTheme(true, "at launch with the phone dark");
            // A dark mode change is not in the manifest's configChanges: the page is created again with the new theme.
            sh("cmd uimode night no\n");
            need(By.res("board"), UI_WAIT_MS);
            awaitPageTheme(false, "after the phone went light");
        } finally {
            sh("cmd uimode night no\n");
        }
    }

    @Test
    public void systemBarsStayDarkUntilTheSplashIsGoneThenTakeTheTheme() throws IOException {
        writeConfig(LIGHT_THEME_CONFIG);
        sh("am start -n " + APP + "/.MainActivity\n");
        final UiAutomation automation = InstrumentationRegistry.getInstrumentation().getUiAutomation();
        final long started = SystemClock.uptimeMillis();
        final long deadline = started + LAUNCH_WATCH_MS;
        boolean sawSplash = false;
        boolean barsLightAtEnd = false;
        while (SystemClock.uptimeMillis() < deadline) {
            if (!APP.equals(device.getCurrentPackageName())) {
                SystemClock.sleep(50);
                continue;
            }
            final Bitmap frame = automation.takeScreenshot();
            if (frame == null) {
                SystemClock.sleep(50);
                continue;
            }
            final int bar = rgbSum(frame.getPixel(frame.getWidth() / 2, 10));
            final int middle = rgbSum(frame.getPixel(20, frame.getHeight() / 2));
            final boolean splash = middle < DARK_RGB_SUM;
            frame.recycle();
            if (splash) {
                sawSplash = true;
                assertFalse(
                    "the system bars took the light theme while the splash was showing (bar " + bar
                        + ", middle " + middle + ", " + (SystemClock.uptimeMillis() - started) + " ms after launch)",
                    bar > LIGHT_RGB_SUM);
            }
            // Latch: once the bars go light after the splash, that fact holds; the last frame is not special.
            barsLightAtEnd = barsLightAtEnd || (!splash && bar > LIGHT_RGB_SUM);
            SystemClock.sleep(50);
        }
        assertTrue("the splash was never seen", sawSplash);
        assertTrue("the system bars did not take the light theme after the splash", barsLightAtEnd);
    }

    @Test
    public void theGameSitsBetweenTheSystemBars() throws IOException {
        launchApp();
        final Rect page = need(By.clazz(WEB_VIEW), UI_WAIT_MS).getVisibleBounds();
        final int statusBar = systemDimension("status_bar_height");
        assertTrue("the page starts under the status bar: top " + page.top + ", bar " + statusBar, page.top >= statusBar);
        // Gesture navigation's bar is shorter than `navigation_bar_height`; the page must stop short of the screen's bottom.
        assertTrue("the page runs under the navigation bar: bottom " + page.bottom + ", screen " + device.getDisplayHeight(),
            page.bottom < device.getDisplayHeight());
    }

    /** Help → Share Me opens the system share sheet over the invitation text with this app's Play link. */
    @Test
    public void shareMeOpensTheShareSheetWithThePlayLink() throws IOException {
        launchApp();
        openMenu("Help");
        need(By.res("help-share"), UI_WAIT_MS).click();
        // The sheet is another app's window; its preview carries the text the app handed it.
        need(By.textContains(SHARE_TEXT_PREFIX + PLAY_LISTING_URL_PREFIX + APP), UI_WAIT_MS);
        assertFalse("the game is behind the share sheet", device.hasObject(By.res(MENU_TOGGLE)));
        device.pressBack();
        need(By.res(MENU_TOGGLE), UI_WAIT_MS);
    }

    /**
     * Help → Rate Me tries the Play app (`market://`), then a browser (`https://`), then tells the player. Each
     * step is forced by disabling the apps that would answer; the intent a step sent is read off the activity stack.
     */
    @Test
    public void rateMeFallsBackFromThePlayAppToABrowserToADialogAndLogsTheFailure() throws IOException {
        launchApp();
        try {
            tapRateMe();
            need(By.pkg(PLAY_APP), UI_WAIT_MS);
            assertTrue("the Play app got the market intent", startedIntentsText().contains(PLAY_APP_URI_PREFIX + APP));
            device.pressBack();

            sh("pm disable-user --user 0 " + PLAY_APP + "\n");
            tapRateMe();
            need(By.pkg(BROWSER_APPS[0]), UI_WAIT_MS);
            // The system log shortens an https data URI to its host, so the listing's path is not readable here.
            assertTrue("a browser got the https intent", startedIntentsText().contains("dat=https://play.google.com/"));
            device.pressBack();

            for (String browser : BROWSER_APPS) sh("pm disable-user --user 0 " + browser + "\n");
            tapRateMe();
            need(By.text(RATE_FAILED_MSG), UI_WAIT_MS);
            final String logged = sh("logcat -d | grep -c 'could not open the Play listing'\n").trim();
            assertEquals("the failure is logged once", "1", logged);
        } finally {
            sh("pm enable " + PLAY_APP + "\n");
            for (String browser : BROWSER_APPS) sh("pm enable " + browser + "\n");
        }
    }

    /** Clear the log, then tap Help → Rate Me, so the log holds only what that tap did. */
    private void tapRateMe() throws IOException {
        need(By.res(MENU_TOGGLE), UI_WAIT_MS);
        sh("logcat -c\n");
        openMenu("Help");
        need(By.res("help-rate"), UI_WAIT_MS).click();
    }

    /** The activity starts the system logged since the log was last cleared: each carries its action and data URI. */
    private static String startedIntentsText() throws IOException {
        return sh("logcat -d | grep 'ActivityTaskManager: START'\n");
    }

    @Test
    public void backLeavesTheApp() throws IOException {
        launchApp();
        device.pressBack();
        assertTrue("Back left the app", device.wait(Until.gone(By.pkg(APP)), UI_WAIT_MS));
    }

    @Test
    public void backOnAnUnsavedGameAsksAndDontSaveLeavesTheAppWritingNothing() throws IOException {
        writeConfig(String.format(AUTO_SAVE_OFF_CONFIG, false));
        launchApp();
        startKnownGame();
        fillAnEmptyCell();

        device.pressBack();
        assertEquals("core's question for a game with unwritten changes", NOT_SAVED_QUESTION,
            need(By.res(ASK_TEXT), UI_WAIT_MS).getText());
        need(By.res(ASK_CANCEL), UI_WAIT_MS).click();
        assertTrue("Don't save went back", device.wait(Until.gone(By.pkg(APP)), UI_WAIT_MS));
        assertEquals("Don't save wrote nothing", 0, defaultOrRenamedEntries().size());
    }

    @Test
    public void backOnAnUnsavedGameAsksAgainAfterACancelledSaveThenSaveLeavesTheApp() throws IOException {
        writeConfig(String.format(AUTO_SAVE_OFF_CONFIG, false));
        launchApp();
        startKnownGame();
        fillAnEmptyCell();

        device.pressBack();
        need(By.res(ASK_TEXT), UI_WAIT_MS);
        need(By.res(ASK_OK), UI_WAIT_MS).click();
        need(By.res(PICKER_SAVE), UI_WAIT_MS);
        backOutOfPicker();
        assertEquals("a cancelled Save picker asks again", NOT_SAVED_QUESTION,
            need(By.res(ASK_TEXT), UI_WAIT_MS).getText());

        need(By.res(ASK_OK), UI_WAIT_MS).click();
        saveInCreatePicker(CHOSEN_NAME);
        awaitChosenNamePath();
        assertTrue("a Save that landed went back", device.wait(Until.gone(By.pkg(APP)), UI_WAIT_MS));
    }

    /**
     * Back destroys the activity while the process lives on: on Android 11 by itself, on later versions with
     * "Don't keep activities". Launching without waiting lets a hung teardown fail the board check instead of the shell.
     */
    @Test
    public void reopeningAfterBackShowsTheGame() throws IOException {
        final String keepSetting = sh("settings get global " + ALWAYS_FINISH_ACTIVITIES + "\n").trim();
        sh("settings put global " + ALWAYS_FINISH_ACTIVITIES + " 1\n");
        try {
            launchApp();
            device.pressBack();
            assertTrue("Back left the app", device.wait(Until.gone(By.pkg(APP)), UI_WAIT_MS));
            sh("am start -n " + APP + "/.MainActivity\n");
            need(By.res("board"), UI_WAIT_MS);
        } finally {
            sh("settings put global " + ALWAYS_FINISH_ACTIVITIES + " " + ("1".equals(keepSetting) ? "1" : "0") + "\n");
        }
    }

    @Test
    public void backAnswersAnOpenPromptWithItsCancelButtonAndStaysInTheApp() throws IOException {
        // Always Replace off, so the replace question this test presses Back on is still asked.
        writeConfig(ALWAYS_REPLACE_OFF_CONFIG);
        launchApp();
        startKnownGame();
        fillAnEmptyCell();
        awaitDefaultEntry();
        awaitBoundName();
        final String firstGameHash = fileHash(DEFAULT_PATH);

        newEasyGame();
        need(By.res(ASK_TEXT), UI_WAIT_MS);
        device.pressBack();
        assertTrue("Back closed the prompt", device.wait(Until.gone(By.res(ASK_TEXT)), UI_WAIT_MS));
        assertEquals("Back stayed in the app", APP, device.getCurrentPackageName());
        assertEquals("cancelling the replace leaves the file", firstGameHash, fileHash(DEFAULT_PATH));

        device.pressBack();
        assertTrue("with no prompt open Back leaves the app", device.wait(Until.gone(By.pkg(APP)), UI_WAIT_MS));
    }

    /**
     * Help → Game Controls (a one-entry section) opens straight to its entry; Back there returns to the contents, Back on the contents closes the viewer
     * and leaves the game in place, and the contents lists Game Controls with Android's own text.
     */
    @Test
    public void backInAHelpEntryShowsTheContentsAndBackOnTheContentsClosesTheViewer() throws IOException {
        launchApp();
        openMenu("Help");
        need(By.res("help-section-game_controls"), UI_WAIT_MS).click();
        need(By.res("help-viewer-close"), UI_WAIT_MS);
        need(By.res("help-viewer-contents"), UI_WAIT_MS);
        need(By.textContains("You play by touch"), UI_WAIT_MS);

        device.pressBack();
        need(By.clazz("android.widget.Button").text("The Rules"), UI_WAIT_MS);
        assertTrue("the viewer is still open", device.hasObject(By.res("help-viewer-close")));

        device.pressBack();
        assertTrue("Back on the contents closed the viewer",
            device.wait(Until.gone(By.res("help-viewer-close")), UI_WAIT_MS));
        assertEquals("Back stayed in the app", APP, device.getCurrentPackageName());
        need(By.res(MENU_TOGGLE), UI_WAIT_MS);
    }

    @Test
    public void aTapOnTheBackdropClosesTheAboutDialogButATapInsideItDoesNot() throws IOException {
        launchApp();
        openAbout();
        need(By.res("about-modal-title"), UI_WAIT_MS).click();
        assertTrue("a tap inside the box left About open", device.hasObject(By.res("about-modal-dismiss")));

        final Rect page = need(By.clazz(WEB_VIEW), UI_WAIT_MS).getVisibleBounds();
        device.click(page.left + BACKDROP_INSET_PX, page.top + BACKDROP_INSET_PX);
        assertTrue("a tap on the backdrop closed About",
            device.wait(Until.gone(By.res("about-modal-dismiss")), UI_WAIT_MS));
        assertEquals("the tap stayed in the app", APP, device.getCurrentPackageName());
        need(By.res(MENU_TOGGLE), UI_WAIT_MS);
    }

    /**
     * A game paused by the menubar's pause icon with Auto Save on is written, so the app killed while paused
     * restores paused: the Game Paused dialog holds the board with only Play, and the time is the time of the pause.
     */
    @Test
    public void aGamePausedInTheTimeDialogRestoresPausedAfterTheAppIsKilled() throws IOException {
        writeAutoSaveConfig(true);
        launchApp();
        startKnownGame();
        need(By.res("stopwatch-pause"), UI_WAIT_MS).click();
        assertTrue("the dialog shows Play only", device.wait(Until.gone(By.res(ASK_OK)), UI_WAIT_MS));
        String pausedText = need(By.res(ASK_TEXT), UI_WAIT_MS).getText();

        sh("am force-stop " + APP + "\n");
        launchAppToDialog();
        String restoredText = need(By.res(ASK_TEXT), UI_WAIT_MS).getText();
        assertEquals("the time is held at the pause", pausedText, restoredText);
        assertFalse("Play is the only button", device.hasObject(By.res(ASK_OK)));
        need(By.res(ASK_CANCEL), UI_WAIT_MS).click();
        need(By.res(MENU_TOGGLE), UI_WAIT_MS);
    }

    /** Home takes the whole app off screen and relaunching brings it back: one line each, no more. */
    @Test
    public void goingHomeAndReturningLogsOneBackgroundLineAndOneForegroundLine() throws IOException {
        launchApp();
        startKnownGame();
        awaitAppLinesQuiet();
        final int background = appLineCount(APP_BACKGROUND_LOG);
        final int foreground = appLineCount(APP_FOREGROUND_LOG);

        device.pressHome();
        awaitLineCountAbove(APP_BACKGROUND_LOG, background);
        assertEquals("one background line", background + 1, appLineCount(APP_BACKGROUND_LOG));
        assertEquals("no foreground line while away", foreground, appLineCount(APP_FOREGROUND_LOG));

        launchApp();
        awaitLineCountAbove(APP_FOREGROUND_LOG, foreground);
        assertEquals("one foreground line", foreground + 1, appLineCount(APP_FOREGROUND_LOG));
        assertEquals("still one background line", background + 1, appLineCount(APP_BACKGROUND_LOG));
    }

    /** A picker is part of the app's own flow, so opening one and coming back logs no background or foreground line. */
    @Test
    public void openingAPickerAndComingBackLogsNoBackgroundOrForegroundLine() throws IOException {
        writeAutoSaveConfig(false);
        launchApp();
        startKnownGame();
        awaitAppLinesQuiet();
        final int background = appLineCount(APP_BACKGROUND_LOG);
        final int foreground = appLineCount(APP_FOREGROUND_LOG);

        openMenu("File");
        need(By.res("file-save-as"), UI_WAIT_MS).click();
        needPickerItem(DEFAULT_NAME);
        backOutOfPicker();
        need(By.res(MENU_TOGGLE), UI_WAIT_MS);
        awaitAppLinesQuiet();

        assertEquals("no background line", background, appLineCount(APP_BACKGROUND_LOG));
        assertEquals("no foreground line", foreground, appLineCount(APP_FOREGROUND_LOG));
    }

    /** The stopwatch stops counting while the app is off screen: the time away is not on the clock when it returns. */
    @Test
    public void theStopwatchPausesWhileTheAppIsInTheBackground() throws IOException {
        launchApp();
        startKnownGame();
        SystemClock.sleep(COUNT_BEFORE_AWAY_MS);
        awaitAppLinesQuiet();
        final long before = stopwatchSeconds();
        final int background = appLineCount(APP_BACKGROUND_LOG);
        final int foreground = appLineCount(APP_FOREGROUND_LOG);

        device.pressHome();
        awaitLineCountAbove(APP_BACKGROUND_LOG, background);
        SystemClock.sleep(AWAY_MS);
        launchApp();
        awaitLineCountAbove(APP_FOREGROUND_LOG, foreground);

        final long returned = stopwatchSeconds();
        final long counted = returned - before;
        assertTrue("the clock counted " + counted + " s of a " + AWAY_MS / 1000 + " s absence",
            counted < AWAY_MS / 1000);
        SystemClock.sleep(COUNT_AFTER_RETURN_MS);
        assertTrue("the clock does not count again after the return", stopwatchSeconds() > returned);
    }

    /**
     * With Auto Save on, leaving the app writes the game. Killed while away, it restores counting from the time it
     * left with: no Game Paused dialog, and the time away is not on the clock.
     */
    @Test
    public void aBackgroundWritesTheGameAndItRestoresCountingFromTheSavedTime() throws IOException {
        writeAutoSaveConfig(true);
        launchApp();
        startKnownGame();
        SystemClock.sleep(COUNT_BEFORE_AWAY_MS);
        awaitAppLinesQuiet();
        final long before = stopwatchSeconds();
        final int background = appLineCount(APP_BACKGROUND_LOG);

        device.pressHome();
        awaitLineCountAbove(APP_BACKGROUND_LOG, background);
        awaitDefaultFileWritten();
        SystemClock.sleep(AWAY_MS);
        sh("am force-stop " + APP + "\n");

        launchApp();
        final long restored = stopwatchSeconds();
        assertTrue("the restored clock " + restored + " s is behind the " + before + " s it left with", restored >= before);
        assertTrue("the restored clock counted the time away: " + (restored - before) + " s",
            restored - before < AWAY_MS / 1000);
        SystemClock.sleep(COUNT_AFTER_RETURN_MS);
        assertTrue("the restored clock does not count", stopwatchSeconds() > restored);
    }

    /** A pause the Time dialog holds is not played by the return: Game Paused is still up and its time has not moved. */
    @Test
    public void aGamePausedInTheTimeDialogStaysPausedWhenTheAppReturnsFromTheBackground() throws IOException {
        launchApp();
        startKnownGame();
        need(By.res("stopwatch-pause"), UI_WAIT_MS).click();
        assertTrue("the dialog shows Play only", device.wait(Until.gone(By.res(ASK_OK)), UI_WAIT_MS));
        final String pausedText = need(By.res(ASK_TEXT), UI_WAIT_MS).getText();
        awaitAppLinesQuiet();
        final int foreground = appLineCount(APP_FOREGROUND_LOG);

        device.pressHome();
        SystemClock.sleep(AWAY_MS);
        launchAppToDialog();
        awaitLineCountAbove(APP_FOREGROUND_LOG, foreground);
        SystemClock.sleep(COUNT_AFTER_RETURN_MS);

        assertFalse("Play is the only button", device.hasObject(By.res(ASK_OK)));
        need(By.res(ASK_CANCEL), UI_WAIT_MS).click();
        need(By.res(MENU_TOGGLE), UI_WAIT_MS);
        final long counted = stopwatchSeconds() - secondsIn(pausedText);
        assertTrue("the clock counted " + counted + " s behind the dialog while the app was away",
            counted < AWAY_MS / 1000);
    }

    /** Wait until the default save file exists: the autosave of a background is written by the host after the pause. */
    private void awaitDefaultFileWritten() throws IOException {
        final long deadline = SystemClock.uptimeMillis() + UI_WAIT_MS;
        while (sh("ls " + DEFAULT_PATH + " 2>&1\n").contains("No such file")) {
            if (SystemClock.uptimeMillis() > deadline) fail("the background wrote no game file");
            SystemClock.sleep(POLL_MS);
        }
    }

    /** The seconds the menubar's stopwatch shows now, whatever its hours and minutes. */
    private long stopwatchSeconds() {
        return secondsIn(need(By.res(STOPWATCH_LABEL), UI_WAIT_MS).getText());
    }

    /** The seconds a stopwatch text reads, whatever its hours and minutes. */
    private static long secondsIn(String text) {
        final Matcher time = STOPWATCH_TIME.matcher(text);
        assertTrue("the stopwatch label reads a time: " + text, time.find());
        final long hours = time.group(1) == null ? 0 : Long.parseLong(time.group(1));
        return hours * 3600 + Long.parseLong(time.group(2)) * 60 + Long.parseLong(time.group(3));
    }

    /** Game Info opens core's prompt dialog with the facts; Back answers its OK and stays in the app. */
    @Test
    public void backClosesTheGameInfoDialogAndStaysInTheApp() throws IOException {
        launchApp();
        startKnownGame();
        openMenu("View");
        need(By.text("Game Info"), UI_WAIT_MS).click();
        need(By.res(ASK_TEXT), UI_WAIT_MS);
        need(By.textContains("Givens: " + KNOWN_GIVENS), UI_WAIT_MS);

        device.pressBack();
        assertTrue("Back closed Game Info", device.wait(Until.gone(By.res(ASK_TEXT)), UI_WAIT_MS));
        assertEquals("Back stayed in the app", APP, device.getCurrentPackageName());
        need(By.res(MENU_TOGGLE), UI_WAIT_MS);
    }

    @Test
    public void backClosesAnOpenSettingsDialogAndStaysInTheApp() throws IOException {
        launchApp();
        need(By.res("settings-gear"), UI_WAIT_MS).click();
        need(By.res("settings-modal-title"), UI_WAIT_MS);
        device.pressBack();
        assertTrue("Back closed Settings", device.wait(Until.gone(By.res("settings-modal-title")), UI_WAIT_MS));
        assertEquals("Back stayed in the app", APP, device.getCurrentPackageName());

        device.pressBack();
        assertTrue("with nothing open Back leaves the app", device.wait(Until.gone(By.pkg(APP)), UI_WAIT_MS));
    }

    @Test
    public void firstAutosaveCreatesAndBindsTheDefaultFileThenRewritesTheSameEntry() throws IOException {
        launchApp();
        startKnownGame();

        fillAnEmptyCell();
        final MediaEntry created = awaitDefaultEntry();
        assertEquals(APP, created.owner);
        assertEquals(DEFAULT_NAME, awaitBoundName());
        awaitStoredIsDefault(true);
        assertEquals(DEFAULT_NAME, awaitFileLabel(DEFAULT_NAME));
        final String firstHash = fileHash(DEFAULT_PATH);

        fillAnEmptyCell();
        awaitFileHashOtherThan(DEFAULT_PATH, firstHash);
        final List<MediaEntry> after = defaultOrRenamedEntries();
        assertEquals("one save entry after the rewrite: " + after, 1, after.size());
        assertEquals("the rewrite reuses the entry", created.id, after.get(0).id);
    }

    @Test
    public void theDefaultEntryIsStoredAsTheDefaultFile() throws IOException {
        launchApp();
        startKnownGame();

        fillAnEmptyCell();
        awaitDefaultEntry();
        awaitStoredIsDefault(true);
    }

    @Test
    public void theBoundFilesUriIsStoredInConfigJsonAsAMediaStoreTarget() throws IOException {
        launchApp();
        startKnownGame();

        fillAnEmptyCell();
        awaitDefaultEntry();
        awaitStoredMediaStoreUri();
    }

    /** Leaves the preferences file an older build kept its bound file in, naming a file that is gone. */
    private void writeOldBindingPrefs() throws IOException {
        final String oldPrefs = "<?xml version='1.0' encoding='utf-8' standalone='yes' ?><map>"
            + "<string name=\"current_uri\">content://media/external/file/999999</string>"
            + "<string name=\"current_name\">old.sud</string></map>";
        sh("run-as " + APP + " mkdir -p shared_prefs\n"
            + "echo '" + oldPrefs + "' | run-as " + APP + " sh -c 'cat > " + OLD_BINDING_PREFS + "'\n");
    }

    @Test
    public void anOlderAppsBindingPrefsAreIgnoredAndTheGameStillSavesToTheDefaultFile() throws IOException {
        writeOldBindingPrefs();
        launchApp();
        startKnownGame();

        fillAnEmptyCell();
        awaitDefaultEntry();
        assertEquals(DEFAULT_NAME, awaitBoundName());
    }

    @Test
    public void anOlderBuildsConfigPrefsAndGameFileLeaveTheAppStartingAndPlayable() throws IOException {
        writeConfig(String.format(AUTO_SAVE_CONFIG_FMT, true).replace("}}", "},\"current_file\":\"old.sud\"}"));
        sh("run-as " + APP + " sh -c 'echo SUD0 older game > files/old.sud'\n");
        writeOldBindingPrefs();
        launchAppToDialog();
        assertTrue("the app is still running with the older files present", !sh("pidof " + APP + "\n").trim().isEmpty());

        // The older name is not a file this build can read back, so core asks; Keep leaves the file alone.
        need(By.res(ASK_TEXT).textContains("old.sud"), UI_WAIT_MS);
        need(By.res(ASK_CANCEL), UI_WAIT_MS).click();
        assertTrue("Keep leaves the older game file", savedGamesInAppFiles().contains("old.sud"));

        startKnownGame();
        fillAnEmptyCell();
        awaitDefaultEntry();
    }

    @Test
    public void aPickedFileIsStoredAsNotTheDefaultFile() throws IOException {
        reachTakenAskAfterReinstall();

        need(By.res(ASK_CANCEL), UI_WAIT_MS).click();
        saveInCreatePicker(CHOSEN_NAME);
        awaitChosenNamePath();
        awaitStoredIsDefault(false);
    }

    @Test
    public void autosaveAfterAnotherNewGameRewritesTheBoundFile() throws IOException {
        launchApp();
        startKnownGame();
        fillAnEmptyCell();
        final MediaEntry created = awaitDefaultEntry();
        awaitBoundName();
        final String firstGameHash = fileHash(DEFAULT_PATH);

        newEasyGame();
        // Always Replace is on by default: the new game rewrites the default entry with no question.
        awaitFileHashOtherThan(DEFAULT_PATH, firstGameHash);
        final List<MediaEntry> after = defaultOrRenamedEntries();
        assertEquals("one save entry after the new game: " + after, 1, after.size());
        assertEquals("the new game is written to the same entry", created.id, after.get(0).id);
        assertEquals(DEFAULT_NAME, awaitFileLabel(DEFAULT_NAME));
        awaitStoredIsDefault(true);
    }

    @Test
    public void reinstallWithTheDefaultFileLeftAsksInsteadOfWritingARenamedCopy() throws IOException {
        final String earlierHash = reachTakenAskAfterReinstall();

        final String question = need(By.res(ASK_TEXT), UI_WAIT_MS).getText();
        assertTrue("the question names the file: " + question, question.contains(DEFAULT_NAME));
        final List<MediaEntry> entries = defaultOrRenamedEntries();
        assertEquals("only the earlier install's file: " + entries, 1, entries.size());
        assertEquals(DEFAULT_NAME, entries.get(0).name);
        // Only renamed copies count: the player's own files may share the folder.
        assertEquals("no renamed copy on disk", "", sh("ls " + SAVE_DIR + "/sudoku\\ \\(*\\).sud 2>/dev/null\n"));
        assertEquals("the earlier file is untouched", earlierHash, fileHash(DEFAULT_PATH));
        assertEquals("nothing is bound before the user answers", "", boundNameNow());
    }

    @Test
    public void aLostBindingWithItsOwnDefaultFileLeftAsksBeforeReplacingIt() throws IOException {
        // Always Replace off, so the question this test proves is still asked for the default file.
        writeConfig(ALWAYS_REPLACE_OFF_CONFIG);
        launchApp();
        startKnownGame();
        fillAnEmptyCell();
        awaitDefaultEntry();
        awaitBoundName();
        final String earlierHash = fileHash(DEFAULT_PATH);

        // Only the stored file is lost: the file is still this install's own, so writing it needs no reclaim.
        sh("am force-stop " + APP + "\n");
        writeConfig(ALWAYS_REPLACE_OFF_CONFIG);
        tappedCells.clear();
        launchApp();
        newEasyGame();

        final String question = need(By.res(ASK_TEXT), UI_WAIT_MS).getText();
        assertTrue("the question names the file: " + question, question.contains(DEFAULT_NAME));
        need(By.res(ASK_CANCEL), UI_WAIT_MS).click();
        assertTrue("declining closed the question", device.wait(Until.gone(By.res(ASK_TEXT)), UI_WAIT_MS));
        assertEquals("declining opened no picker", APP, device.getCurrentPackageName());
        assertEquals("declining leaves the file", earlierHash, fileHash(DEFAULT_PATH));
        assertEquals("nothing is bound", "", boundNameNow());
    }

    @Test
    public void aBoundFileDeletedOutsideTheAppIsNotAskedAboutWhenANewGameWritesOverIt() throws IOException {
        // Always Replace off, so a file that is there is asked about; this test proves a gone one is not.
        writeConfig(ALWAYS_REPLACE_OFF_CONFIG);
        launchApp();
        startKnownGame();
        fillAnEmptyCell();
        final MediaEntry deleted = awaitDefaultEntry();
        awaitBoundName();

        sh("rm -f " + DEFAULT_PATH + "\n");
        final long deadline = SystemClock.uptimeMillis() + UI_WAIT_MS;
        while (!defaultOrRenamedEntries().isEmpty()) {
            if (SystemClock.uptimeMillis() > deadline) fail("the deleted file is still listed");
            SystemClock.sleep(POLL_MS);
        }
        // A new game is a detached write: core asks before replacing a file that is there, not one that is gone.
        newEasyGame();

        final MediaEntry created = awaitDefaultEntry();
        assertNotEquals("a new entry replaces the deleted one", deleted.id, created.id);
        assertFalse("nothing asks to replace a file that is gone", device.hasObject(By.res(ASK_TEXT)));
        assertEquals(DEFAULT_NAME, awaitBoundName());
    }

    @Test
    public void aBoundFileDeletedOutsideTheAppIsUnboundAndTheNextMoveWritesANewDefaultFile() throws IOException {
        launchApp();
        startKnownGame();
        fillAnEmptyCell();
        final MediaEntry deleted = awaitDefaultEntry();
        awaitBoundName();

        sh("rm -f " + DEFAULT_PATH + "\n");
        final long deadline = SystemClock.uptimeMillis() + UI_WAIT_MS;
        while (!defaultOrRenamedEntries().isEmpty()) {
            if (SystemClock.uptimeMillis() > deadline) fail("the deleted file is still listed");
            SystemClock.sleep(POLL_MS);
        }
        fillAnEmptyCell();

        final MediaEntry created = awaitDefaultEntry();
        assertNotEquals("a new entry replaces the deleted one", deleted.id, created.id);
        assertFalse("nothing asks to replace a file that is gone", device.hasObject(By.res(ASK_TEXT)));
        assertEquals(DEFAULT_NAME, awaitBoundName());
        awaitStoredIsDefault(true);
        assertEquals(DEFAULT_NAME, awaitFileLabel(DEFAULT_NAME));
    }

    @Test
    public void pickItWritesTheEarlierFileBindsItAndKeepsAutosavingThere() throws IOException {
        final String earlierHash = reachTakenAskAfterReinstall();

        need(By.res(ASK_OK), UI_WAIT_MS).click();
        needPickerItem(DEFAULT_NAME).click();
        final String pickedHash = awaitFileHashOtherThan(DEFAULT_PATH, earlierHash);
        assertEquals(DEFAULT_NAME, awaitBoundName());
        assertEquals(DEFAULT_NAME, awaitFileLabel(DEFAULT_NAME));
        // The file is in the default folder under the default name, so it is the default file even though
        // this install did not create it: the picker's URI grant, not MediaStore ownership, lets us write it.
        awaitStoredIsDefault(true);

        fillAnEmptyCell();
        awaitFileHashOtherThan(DEFAULT_PATH, pickedHash);
        assertEquals("no renamed copy: " + defaultOrRenamedEntries(), 1, defaultOrRenamedEntries().size());
    }

    @Test
    public void newNameWritesTheChosenFileBindsItAndLeavesTheEarlierFile() throws IOException {
        final String earlierHash = reachTakenAskAfterReinstall();

        need(By.res(ASK_CANCEL), UI_WAIT_MS).click();
        saveInCreatePicker(CHOSEN_NAME);
        final String chosenPath = awaitChosenNamePath();
        final String chosenName = chosenPath.substring(chosenPath.lastIndexOf('/') + 1);
        assertEquals(chosenName, awaitBoundName());
        assertEquals(chosenName, awaitFileLabel(chosenName));
        awaitStoredIsDefault(false);
        final String chosenHash = fileHash(chosenPath);

        fillAnEmptyCell();
        awaitFileHashOtherThan(chosenPath, chosenHash);
        assertEquals("the earlier file is untouched", earlierHash, fileHash(DEFAULT_PATH));
    }

    @Test
    public void backingOutOfEitherPickerAsksAgain() throws IOException {
        reachTakenAskAfterReinstall();
        final String question = need(By.res(ASK_TEXT), UI_WAIT_MS).getText();

        need(By.res(ASK_OK), UI_WAIT_MS).click();
        needPickerItem(DEFAULT_NAME);
        backOutOfPicker();
        assertEquals("asked again after backing out of Pick it", question, need(By.res(ASK_TEXT), UI_WAIT_MS).getText());

        need(By.res(ASK_CANCEL), UI_WAIT_MS).click();
        need(By.res(PICKER_SAVE), UI_WAIT_MS);
        backOutOfPicker();
        assertEquals("asked again after backing out of New name", question, need(By.res(ASK_TEXT), UI_WAIT_MS).getText());
        assertEquals("nothing is bound", "", boundNameNow());
    }

    @Test
    public void anIdleStartupForgetsTheBoundFileSoNewWritesTheDefault() throws IOException {
        launchApp();
        startKnownGame();
        openMenu("File");
        need(By.res("file-save-as"), UI_WAIT_MS).click();
        saveInCreatePicker(CHOSEN_NAME);
        final String chosenPath = awaitChosenNamePath();
        final String chosenName = chosenPath.substring(chosenPath.lastIndexOf('/') + 1);
        assertEquals(chosenName, awaitBoundName());
        final String savedHash = fileHash(chosenPath);

        // Auto Restore is off, so the idle startup forgets the bound file: New writes the default.
        sh("am force-stop " + APP + "\n");
        launchApp();
        newEasyGame();
        assertEquals(DEFAULT_NAME, awaitFileLabel(DEFAULT_NAME));
        awaitStoredIsDefault(true);
        assertEquals("the chosen file is untouched", savedHash, fileHash(chosenPath));
    }

    @Test
    public void autoRestoreReopensTheBoundFileAndTheNextMoveWritesIt() throws IOException {
        writeAutoSaveConfig(true);
        launchApp();
        startKnownGame();
        openMenu("File");
        need(By.res("file-save-as"), UI_WAIT_MS).click();
        saveInCreatePicker(CHOSEN_NAME);
        final String chosenPath = awaitChosenNamePath();
        final String chosenName = chosenPath.substring(chosenPath.lastIndexOf('/') + 1);
        assertEquals(chosenName, awaitBoundName());
        final String savedHash = fileHash(chosenPath);
        // Auto Save wrote the default file before Save As re-bound; drop it so the assertion below
        // still means "the restore + move wrote the chosen file, not a fresh default".
        sh("rm -f " + DEFAULT_PATH + "\n");

        sh("am force-stop " + APP + "\n");
        sh("logcat -c\n");
        launchApp();
        assertEquals("the restored game is labelled with its file", chosenName, awaitFileLabel(chosenName));
        awaitLog(RESTORE_FROM_CURRENT_FILE);
        awaitStoredIsDefault(false);
        tappedCells.clear();
        fillAnEmptyCell();
        awaitFileHashOtherThan(chosenPath, savedHash);
        assertFalse("a restored game continues its file without asking", device.hasObject(By.res(ASK_TEXT)));
        assertEquals("no default file after the restart: " + defaultOrRenamedEntries(), 0, defaultOrRenamedEntries().size());
    }

    /** The bound file is the only copy of the game: autosave leaves nothing in the app's files, and restore reads that file. */
    @Test
    public void restoreReadsTheBoundFileAndTheAppKeepsNoCopyOfTheGame() throws IOException {
        writeAutoSaveConfig(true);
        launchApp();
        startKnownGame();
        openMenu("File");
        need(By.res("file-save-as"), UI_WAIT_MS).click();
        saveInCreatePicker(CHOSEN_NAME);
        final String chosenPath = awaitChosenNamePath();
        final String chosenName = chosenPath.substring(chosenPath.lastIndexOf('/') + 1);
        assertEquals(chosenName, awaitBoundName());
        final String savedHash = fileHash(chosenPath);
        tappedCells.clear();
        fillAnEmptyCell();
        awaitFileHashOtherThan(chosenPath, savedHash);
        assertEquals("no copy of the game in the app's files after an autosave", new ArrayList<String>(), savedGamesInAppFiles());

        sh("am force-stop " + APP + "\n");
        launchApp();
        assertEquals("the restored game is labelled with its file", chosenName, awaitFileLabel(chosenName));
        assertFalse("a restored game continues its file without asking", device.hasObject(By.res(ASK_TEXT)));
        assertEquals("no copy of the game in the app's files after the restart", new ArrayList<String>(), savedGamesInAppFiles());
    }

    /** The saved-game files in the app's private files directory; empty when the bound file is the only copy. */
    private List<String> savedGamesInAppFiles() throws IOException {
        final List<String> found = new ArrayList<>();
        for (String line : sh("run-as " + APP + " ls files 2>/dev/null\n").split("\n")) {
            final String name = line.trim();
            if (name.endsWith(".sud")) found.add(name);
        }
        return found;
    }

    @Test
    public void withNoBoundFileSaveAsStartsInTheDefaultFolderNotWhereThePickerWasLast() throws IOException {
        launchApp();
        startKnownGame();
        // The app writes its default file: that is what puts an entry in the default folder for the picker to show.
        fillAnEmptyCell();
        awaitDefaultEntry();
        openMenu("File");
        need(By.res("file-save-as"), UI_WAIT_MS).click();
        needPickerItem(DEFAULT_NAME);
        device.pressBack();
        needPickerItem(SAVE_FOLDER_NAME);
        saveInCreatePicker(CHOSEN_NAME);
        final String chosenPath = awaitChosenNamePath();
        assertEquals("saved in the folder above the default folder", OTHER_FOLDER + "/" + CHOSEN_NAME, chosenPath);
        awaitStoredIsDefault(false);

        sh("am force-stop " + APP + "\n");
        writeAutoSaveConfig(false);
        launchApp();
        startKnownGame();
        openMenu("File");
        need(By.res("file-save-as"), UI_WAIT_MS).click();
        needPickerItem(DEFAULT_NAME);
        assertFalse("the picker is in the default folder, not the folder above it",
            device.hasObject(By.res(PICKER_ITEM_NAME).text(SAVE_FOLDER_NAME)));
        backOutOfPicker();
    }

    @Test
    public void picksThatTakeOverAMinuteSaveAndOpenThePickedFile() throws IOException {
        launchApp();
        startKnownGame();
        // The app writes its own default file first: that is what creates its folder, so both files this test
        // picks between are the app's own and nothing here writes to the device's storage by hand.
        fillAnEmptyCell();
        awaitDefaultEntry();
        assertEquals(DEFAULT_NAME, awaitFileLabel(DEFAULT_NAME));

        openMenu("File");
        need(By.res("file-save-as"), UI_WAIT_MS).click();
        need(By.res(PICKER_SAVE), UI_WAIT_MS);
        SystemClock.sleep(LONG_PICK_MS);
        saveInCreatePicker(CHOSEN_NAME);
        final String chosenPath = awaitChosenNamePath();
        final String chosenName = chosenPath.substring(chosenPath.lastIndexOf('/') + 1);
        assertEquals("a slow Save As binds the file", chosenName, awaitBoundName());
        assertNotEquals("a slow Save As writes the game", EMPTY_FILE_HASH, fileHash(chosenPath));
        assertEquals("the label follows the bound file", chosenName, awaitFileLabel(chosenName));
        awaitStoredIsDefault(false);

        openMenu("File");
        need(By.res("file-open"), UI_WAIT_MS).click();
        final UiObject2 listed = needPickerItem(DEFAULT_NAME);
        SystemClock.sleep(LONG_PICK_MS);
        listed.click();
        assertEquals("a slow Open loads the picked file", DEFAULT_NAME, awaitFileLabel(DEFAULT_NAME));
        openMenu("Edit");
        need(By.res("edit-solve"), UI_WAIT_MS).click();
        awaitStoredIsDefault(true);
    }

    @Test
    public void newOnAnUnsavedGameAsksFirstAndDontSaveWritesNothingWhileSaveWritesTheFile() throws IOException {
        writeConfig(String.format(AUTO_SAVE_OFF_CONFIG, false));
        launchApp();
        startKnownGame();
        fillAnEmptyCell();

        chooseNewEasy();
        assertEquals("core's question for a game with unwritten changes", NOT_SAVED_QUESTION,
            need(By.res(ASK_TEXT), UI_WAIT_MS).getText());
        need(By.res(ASK_CANCEL), UI_WAIT_MS).click();
        continueGeneration();
        assertEquals("Don't save wrote nothing", 0, defaultOrRenamedEntries().size());

        tappedCells.clear();
        moveOnGeneratedGame();
        chooseNewEasy();
        need(By.res(ASK_TEXT), UI_WAIT_MS);
        need(By.res(ASK_OK), UI_WAIT_MS).click();
        need(By.res(PICKER_SAVE), UI_WAIT_MS);
        backOutOfPicker();
        assertEquals("a cancelled Save picker asks again", NOT_SAVED_QUESTION,
            need(By.res(ASK_TEXT), UI_WAIT_MS).getText());

        need(By.res(ASK_OK), UI_WAIT_MS).click();
        saveInCreatePicker(CHOSEN_NAME);
        awaitChosenNamePath();
        continueGeneration();
    }

    private void chooseNewEasy() {
        openMenu("File");
        need(By.res("file-new"), UI_WAIT_MS).click();
        need(By.text("Easy").clickable(true), UI_WAIT_MS).click();
    }

    @Test
    public void cancelDuringGenerationIsHeardByCoreAndKeepsTheBoard() throws IOException {
        launchApp();
        startKnownGame();
        sh("logcat -c\n");
        openMenu("File");
        need(By.res("file-new"), UI_WAIT_MS).click();
        need(By.text("Hard").clickable(true), UI_WAIT_MS).click();
        // Cancel only once core is running: before that no poll exists to hear it.
        awaitLog(CORE_GENERATION_LOG);
        need(By.res("generating-modal-cancel"), UI_WAIT_MS).click();

        awaitLog(CORE_GENERATION_STOPPED_LOG);
        assertTrue("the generating modal closed", device.wait(Until.gone(By.res("generating-modal-cancel")), UI_WAIT_MS));
        assertEquals("Cancel kept the known board", KNOWN_GIVENS, filledCellCount());
    }

    @Test
    public void saveIsUnavailableWhileAutoSaveIsOn() throws IOException {
        launchApp();
        startKnownGame();
        openMenu("File");
        assertFalse("Save is disabled while Auto Save is on", need(By.res("file-save"), UI_WAIT_MS).isEnabled());
    }

    @Test
    public void saveWritesTheHandlesFileWhileAutoSaveIsOff() throws IOException {
        writeConfig(String.format(AUTO_SAVE_OFF_CONFIG, false));
        launchApp();
        startKnownGame();
        openMenu("File");
        need(By.res("file-save-as"), UI_WAIT_MS).click();
        saveInCreatePicker(CHOSEN_NAME);
        final String chosenPath = awaitChosenNamePath();
        final String chosenHash = fileHash(chosenPath);

        fillAnEmptyCell();
        SystemClock.sleep(NO_WRITE_WAIT_MS);
        assertEquals("a move does not write the file while Auto Save is off", chosenHash, fileHash(chosenPath));

        openMenu("File");
        final UiObject2 save = need(By.res("file-save"), UI_WAIT_MS);
        assertTrue("Save is on offer while Auto Save is off", save.isEnabled());
        save.click();
        awaitFileHashOtherThan(chosenPath, chosenHash);
        assertEquals("Save wrote the handle's file, not a second one", 0, defaultOrRenamedEntries().size());
    }

    @Test
    public void exportingAPuzzleLeavesTheBoundFileAlone() throws IOException {
        writeAutoSaveConfig(true);
        launchApp();
        startKnownGame();
        // An import writes nothing: the first move is what creates and binds the default file.
        fillAnEmptyCell();
        awaitStoredIsDefault(true);
        final String boundBefore = awaitBoundName();

        openMenu("File");
        need(By.res("file-export"), UI_WAIT_MS).click();
        saveInCreatePicker(EXPORT_NAME);
        final String exportedPath = awaitChosenNamePath();
        assertTrue("the puzzle is a text file: " + exportedPath, exportedPath.endsWith(".txt"));

        assertEquals("the export bound no file", boundBefore, awaitBoundName());
        awaitStoredIsDefault(true);
    }

    @Test
    public void openingTheDefaultFileStoresItAsTheDefaultFileInPlaceOfThePickedFile() throws IOException {
        writeAutoSaveConfig(true);
        launchApp();
        startKnownGame();
        fillAnEmptyCell();
        awaitDefaultEntry();
        openMenu("File");
        need(By.res("file-save-as"), UI_WAIT_MS).click();
        saveInCreatePicker(CHOSEN_NAME);
        final String chosenPath = awaitChosenNamePath();
        awaitStoredIsDefault(false);
        final String chosenHash = fileHash(chosenPath);
        final String defaultHash = fileHash(DEFAULT_PATH);

        openMenu("File");
        need(By.res("file-open"), UI_WAIT_MS).click();
        needPickerItem(DEFAULT_NAME).click();
        awaitFileLabel(DEFAULT_NAME);
        // Solve fills the board with correct digits and autosaves it: a real move, not a guessed digit.
        openMenu("Edit");
        need(By.res("edit-solve"), UI_WAIT_MS).click();
        awaitStoredIsDefault(true);
        awaitFileHashOtherThan(DEFAULT_PATH, defaultHash);
        assertEquals("the autosave after Open leaves the file Open left behind alone", chosenHash, fileHash(chosenPath));

        sh("am force-stop " + APP + "\n");
        launchApp();
        assertEquals("a restart restores the opened file", DEFAULT_NAME, awaitFileLabel(DEFAULT_NAME));
    }

    @Test
    public void openingAFileBindsItAndWritesNothingAtLoad() throws IOException {
        writeAutoSaveConfig(true);
        launchApp();
        startKnownGame();
        fillAnEmptyCell();
        awaitDefaultEntry();
        openMenu("File");
        need(By.res("file-save-as"), UI_WAIT_MS).click();
        saveInCreatePicker(CHOSEN_NAME);
        awaitChosenNamePath();
        // The same bytes written again hash alike, so a write at load shows only in the modified time.
        final long defaultModified = modifiedSeconds(DEFAULT_PATH);
        SystemClock.sleep(NO_WRITE_WAIT_MS);

        openMenu("File");
        need(By.res("file-open"), UI_WAIT_MS).click();
        needPickerItem(DEFAULT_NAME).click();
        awaitFileLabel(DEFAULT_NAME);
        SystemClock.sleep(NO_WRITE_WAIT_MS);
        assertEquals("Open wrote nothing to the opened file", defaultModified, modifiedSeconds(DEFAULT_PATH));
        awaitStoredIsDefault(true);
    }

    @Test
    public void aSudFileAnotherAppSendsOpensWhenTheAppIsNotRunning() throws IOException {
        saveReceivedGameInAppFiles();
        viewReceivedFile();
        awaitReceivedGameOnBoard();
        assertEquals("the game is named for the received file", RECEIVED_NAME, awaitFileLabel(RECEIVED_NAME));
    }

    @Test
    public void theFirstChangeAfterAReceivedFileWritesAFileOfItsNameAndTheLoadWritesNothing() throws IOException {
        saveReceivedGameInAppFiles();
        viewReceivedFile();
        awaitReceivedGameOnBoard();
        awaitFileLabel(RECEIVED_NAME);
        SystemClock.sleep(NO_WRITE_WAIT_MS);
        assertFalse("the load wrote no file", sh("ls " + SAVE_DIR + "\n").contains(RECEIVED_NAME));
        fillAnEmptyCell();
        final long deadline = SystemClock.uptimeMillis() + UI_WAIT_MS;
        while (!sh("ls " + SAVE_DIR + "\n").contains(RECEIVED_NAME)) {
            if (SystemClock.uptimeMillis() > deadline) fail("the first change wrote no " + RECEIVED_NAME);
            SystemClock.sleep(POLL_MS);
        }
    }

    @Test
    public void aSudFileAnotherAppSendsOpensInTheRunningAppAndShowsNoSecondInstance() throws IOException {
        saveReceivedGameInAppFiles();
        launchApp();
        assertEquals("nothing is on the board before the file arrives", 0, filledCellCount());
        device.pressHome();
        viewReceivedFile();
        awaitReceivedGameOnBoard();
        device.pressBack();
        assertTrue("one instance: Back leaves the app", device.wait(Until.gone(By.pkg(APP)), UI_WAIT_MS));
    }

    @Test
    public void aSudFileAnotherAppSendsAsksFirstWhenTheRunningAppHoldsUnsavedPlay() throws IOException {
        saveReceivedGameInAppFiles();
        writeConfig(String.format(AUTO_SAVE_OFF_CONFIG, false));
        launchApp();
        startKnownGame();
        fillAnEmptyCell();
        device.pressHome();
        viewReceivedFile();
        need(By.text("Your game is not saved."), UI_WAIT_MS);
    }

    @Test
    public void aCoachStateAnotherAppSharesLoadsTheBoardAsPlayed() throws IOException {
        launchApp();
        assertEquals("nothing is on the board before the text arrives", 0, filledCellCount());
        device.pressHome();
        shareText(COACH_STATE);
        awaitCoachStateOnBoard();
    }

    @Test
    public void aCoachStateSharedWhileTheAppIsStoppedStartsTheAppOnTheBoardAsPlayed() throws IOException {
        sh("am force-stop " + APP + "\n");
        shareText(COACH_STATE);
        awaitCoachStateOnBoard();
    }

    @Test
    public void aCoachStateSharedOverUnsavedPlayAsksFirst() throws IOException {
        writeConfig(String.format(AUTO_SAVE_OFF_CONFIG, false));
        launchApp();
        startKnownGame();
        fillAnEmptyCell();
        device.pressHome();
        shareText(COACH_STATE);
        need(By.text(NOT_SAVED_QUESTION), UI_WAIT_MS);
    }

    @Test
    public void sharedTextThatIsNotABoardShowsCoresSentenceAndKeepsTheGame() throws IOException {
        launchApp();
        startKnownGame();
        device.pressHome();
        shareText("not a puzzle");
        need(By.text(PUZZLE_LENGTH_SENTENCE), UI_WAIT_MS);
        need(By.res(ASK_SINGLE_BUTTON), UI_WAIT_MS).click();
        awaitFilledCells(KNOWN_GIVENS);
    }

    @Test
    public void pasteReadsACoachStateFromTheSystemClipboardWhichTheWebViewRefusesToRead() throws IOException {
        launchApp();
        assertEquals("nothing is on the board before Paste", 0, filledCellCount());
        putOnClipboard(COACH_STATE);
        openMenu("Edit");
        need(By.res("edit-paste"), UI_WAIT_MS).click();
        awaitCoachStateOnBoard();
    }

    @Test
    public void pasteWithNothingOnTheClipboardShowsCoresSentenceAndKeepsTheGame() throws IOException {
        launchApp();
        startKnownGame();
        clearClipboard();
        openMenu("Edit");
        need(By.res("edit-paste"), UI_WAIT_MS).click();
        need(By.text(NO_PUZZLE_ON_CLIPBOARD_SENTENCE), UI_WAIT_MS);
        need(By.res(ASK_SINGLE_BUTTON), UI_WAIT_MS).click();
        awaitFilledCells(KNOWN_GIVENS);
    }

    @Test
    public void copyPutsThePuzzleOnTheSystemClipboardAndPasteReadsItBack() throws IOException {
        launchApp();
        startKnownGame();
        clearClipboard();
        openMenu("Edit");
        need(By.res("edit-copy"), UI_WAIT_MS).click();
        fillAnEmptyCell();
        awaitFilledCells(KNOWN_GIVENS + 1);
        openMenu("Edit");
        need(By.res("edit-paste"), UI_WAIT_MS).click();
        // Paste loads what Copy stored: the puzzle as it was before the move.
        awaitFilledCells(KNOWN_GIVENS);
    }

    @Test
    public void aGameFileAnotherAppHandsOverAsAnOpaqueProviderUriOpens() throws IOException {
        launchApp();
        startKnownGame();
        fillAnEmptyCell();
        awaitDefaultEntry();
        awaitStoredMediaStoreUri();
        final String providerUri = storedContentUri();
        // A fresh config keeps the restart from restoring the file itself, so the board shows what the intent brought.
        sh("am force-stop " + APP + "\n");
        writeConfig(String.format(AUTO_SAVE_OFF_CONFIG, false));
        final String started = sh("am start -W -a android.intent.action.VIEW -d " + providerUri
            + " -t application/octet-stream -p " + APP + "\n");
        assertFalse("the manifest offers the app for an opaque provider Uri: " + started, started.contains("Error"));
        awaitFilledCells(KNOWN_GIVENS + 1);
    }

    /** Share `text` to the app the way another app's share sheet does, without naming the activity. */
    private void shareText(String text) throws IOException {
        final String started = sh("am start -W -a android.intent.action.SEND -t text/plain -p " + APP
            + " --es android.intent.extra.TEXT '" + text + "'\n");
        assertFalse("the manifest offers the app for shared text: " + started, started.contains("Error"));
    }

    /** The coach state's board is showing: D1 holds a digit the player entered, A1 the player's marks 2 and 9. */
    private void awaitCoachStateOnBoard() {
        need(By.desc("D1, 7"), UI_WAIT_MS);
        need(By.desc("A1, empty, candidates 2 9"), UI_WAIT_MS);
    }

    /** Wait until `count` cells show a digit. */
    private void awaitFilledCells(int count) throws IOException {
        final long deadline = SystemClock.uptimeMillis() + UI_WAIT_MS;
        while (filledCellCount() != count && SystemClock.uptimeMillis() < deadline) SystemClock.sleep(POLL_MS);
        assertEquals("cells showing a digit", count, filledCellCount());
    }

    /** The content Uri `config.json` stores for the bound file. */
    private String storedContentUri() throws IOException {
        final Matcher stored = Pattern.compile("\"uri\"\\s*:\\s*\"(content://[^\"]+)\"")
            .matcher(sh("run-as " + APP + " cat files/config.json 2>/dev/null\n"));
        assertTrue("config.json stores a content Uri", stored.find());
        return stored.group(1);
    }

    /** Put `text` on the system clipboard the way another app's Copy would. */
    private static void putOnClipboard(String text) {
        onClipboard(manager -> manager.setPrimaryClip(android.content.ClipData.newPlainText("coach", text)));
    }

    /** Leave nothing on the system clipboard. */
    private static void clearClipboard() {
        onClipboard(android.content.ClipboardManager::clearPrimaryClip);
    }

    /** Run `action` on the system clipboard from the main thread, as the manager requires. */
    private static void onClipboard(java.util.function.Consumer<android.content.ClipboardManager> action) {
        final android.content.Context context = InstrumentationRegistry.getInstrumentation().getTargetContext();
        InstrumentationRegistry.getInstrumentation().runOnMainSync(() -> {
            final Object service = context.getSystemService(android.content.Context.CLIPBOARD_SERVICE);
            action.accept((android.content.ClipboardManager) service);
        });
    }

    /** The board starts empty in these scenarios, so a filled cell is the received game showing. */
    private void awaitReceivedGameOnBoard() throws IOException {
        final long deadline = SystemClock.uptimeMillis() + UI_WAIT_MS;
        while (filledCellCount() == 0) {
            if (SystemClock.uptimeMillis() > deadline) fail("the received game did not reach the board");
            SystemClock.sleep(POLL_MS);
        }
    }

    /** Play a game, copy its saved file into the app's own files as the file another app would send, stop the app. */
    private void saveReceivedGameInAppFiles() throws IOException {
        sh("rm -f " + SAVE_DIR + "/" + RECEIVED_NAME + "\n");
        launchApp();
        startKnownGame();
        fillAnEmptyCell();
        awaitDefaultEntry();
        sh("cat " + DEFAULT_PATH + " | run-as " + APP + " sh -c 'cat > files/" + RECEIVED_NAME + "'\n"
            + "am force-stop " + APP + "\n");
    }

    /** Fire the intent a file manager fires, without naming the activity so the manifest's filter must match. */
    private void viewReceivedFile() throws IOException {
        final String started = sh("am start -W -a android.intent.action.VIEW -d " + RECEIVED_URI
            + " -t application/octet-stream -p " + APP + "\n");
        assertFalse("the manifest offers the app for a .sud: " + started, started.contains("Error"));
    }

    @Test
    public void aPickerResultForADestroyedPageLeavesNoEmptyFileAndTheAppKeepsWorking() throws IOException {
        try {
            launchApp();
            startKnownGame();
            openMenu("File");
            need(By.res("file-save-as"), UI_WAIT_MS).click();
            need(By.res(PICKER_SAVE), UI_WAIT_MS);
            // A dark mode change is not in the manifest's configChanges: the page is destroyed and created again.
            sh("cmd uimode night yes\n");
            saveInCreatePicker(CHOSEN_NAME);
            need(By.res("board"), UI_WAIT_MS);
            need(By.res(MENU_TOGGLE), UI_WAIT_MS);
            awaitNoChosenNameFile();

            openMenu("File");
            need(By.res("file-save-as"), UI_WAIT_MS).click();
            need(By.res(PICKER_SAVE), UI_WAIT_MS);
        } finally {
            sh("cmd uimode night no\n");
        }
        backOutOfPicker();
    }

    /** Open the About dialog from the Help menu and wait for its OK button. */
    private void openAbout() {
        openMenu("Help");
        need(By.res("help-about"), UI_WAIT_MS).click();
        need(By.res("about-modal-dismiss"), UI_WAIT_MS);
    }

    /** Each element named lies wholly on the screen as it is now. */
    private void assertFitsScreen(String when, String... ids) {
        final Rect screen = new Rect(0, 0, device.getDisplayWidth(), device.getDisplayHeight());
        for (String id : ids) {
            final Rect bounds = need(By.res(id), UI_WAIT_MS).getVisibleBounds();
            assertTrue(id + " is not fully on the screen " + when + ": " + bounds + " in " + screen, screen.contains(bounds));
        }
    }

    /** Rotating to landscape and back with a dialog open keeps the dialog, the game and a layout that fits. */
    @Test
    public void rotatingWithADialogOpenKeepsTheGameAndTheLayoutFits() throws IOException, RemoteException {
        launchApp();
        startKnownGame();
        fillAnEmptyCell();
        // Opening and closing a dialog alone changes what the board shows, so the baseline is taken after one round.
        openAbout();
        need(By.res("about-modal-dismiss"), UI_WAIT_MS).click();
        final int filledBefore = settledFilledCellCount();
        // The page behind an open dialog is inert, so the board and pad are checked with the dialog closed.
        try {
            openAbout();
            device.setOrientationLeft();
            device.waitForIdle();
            assertTrue("the screen is not landscape", device.getDisplayWidth() > device.getDisplayHeight());
            assertFitsScreen("in landscape with the dialog", "about-modal-dismiss");
            need(By.res("about-modal-dismiss"), UI_WAIT_MS).click();
            assertFitsScreen("in landscape", "board", "play-pad");
            final Rect board = need(By.res("board"), UI_WAIT_MS).getVisibleBounds();
            final Rect pad = need(By.res("play-pad"), UI_WAIT_MS).getVisibleBounds();
            // Default Handedness is right: the board sits on the right and the controls (the pad) on the left.
            assertTrue("the pad is not left of the board in landscape: " + pad + " vs " + board, pad.right <= board.left);
            device.setOrientationNatural();
            device.waitForIdle();
            assertFitsScreen("back in portrait", "board", "play-pad");
            openAbout();
            assertFitsScreen("back in portrait with the dialog", "about-modal-dismiss");
            need(By.res("about-modal-dismiss"), UI_WAIT_MS).click();
        } finally {
            device.unfreezeRotation();
        }
        assertEquals("the game survives the rotation", filledBefore, settledFilledCellCount());
    }

    /** Whether the WebView reaches the screen's top and bottom, which it does only while the system bars are hidden. */
    private boolean webViewFillsScreenHeight() {
        final Rect page = need(By.clazz(WEB_VIEW), UI_WAIT_MS).getVisibleBounds();
        return page.top == 0 && page.bottom == device.getDisplayHeight();
    }

    /** Poll until the WebView fills the screen's height (or no longer does), since the page reports its layout after the rotation. */
    private void awaitSystemBars(boolean hidden, String when) {
        final long deadline = SystemClock.uptimeMillis() + UI_WAIT_MS;
        while (SystemClock.uptimeMillis() < deadline) {
            if (webViewFillsScreenHeight() == hidden) return;
            SystemClock.sleep(POLL_MS);
        }
        fail((hidden ? "the system bars stayed visible " : "the system bars stayed hidden ") + when);
    }

    /** A phone in landscape hides the status and navigation bars so the board gets the whole screen; portrait shows them again. */
    @Test
    public void aPhoneInLandscapeHidesTheSystemBars() throws IOException, RemoteException {
        launchApp();
        try {
            device.setOrientationLeft();
            device.waitForIdle();
            awaitSystemBars(true, "in landscape");
            device.setOrientationNatural();
            device.waitForIdle();
            awaitSystemBars(false, "back in portrait");
        } finally {
            device.unfreezeRotation();
        }
    }

    @Test
    public void coreAndJsLogLinesReachLogcat() throws IOException {
        sh("logcat -c\n");
        launchApp();
        newEasyGame();
        awaitLog(CORE_GENERATION_LOG);
        awaitLog(JS_READY_LOG);
        assertFalse("the WebView does not copy the client log's lines too", CONSOLE_COPY_LOG.matcher(sh("logcat -d\n")).find());
    }

    /** A file named like the owned default entry but in the folder above it is the player's own: not the default file. */
    @Test
    public void aSameNamedFileInAnotherFolderIsStoredAsNotTheDefaultFile() throws IOException {
        launchApp();
        startKnownGame();
        fillAnEmptyCell();
        awaitDefaultEntry();
        final String sameNamePath = OTHER_FOLDER + "/" + DEFAULT_NAME;
        sh("cp " + DEFAULT_PATH + " " + sameNamePath + "\n");
        try {
            openMenu("File");
            need(By.res("file-open"), UI_WAIT_MS).click();
            needPickerItem(DEFAULT_NAME);
            // Back goes up one folder: out of the default folder into the one holding the same-named copy.
            device.pressBack();
            needPickerItem(SAVE_FOLDER_NAME);
            needPickerItem(DEFAULT_NAME).click();
            awaitFileLabel(DEFAULT_NAME);
            openMenu("Edit");
            need(By.res("edit-solve"), UI_WAIT_MS).click();
            awaitStoredIsDefault(false);
        } finally {
            sh("rm -f " + sameNamePath + "\n");
        }
    }

    /**
     * The win dialog's Keep branch: winning by play with auto_new on offers Keep / New game; Keep stays on the
     * solved board, autosaves it, and the next launch then offers New game from the restored solved board.
     */
    @Test
    public void winningAndKeepingStaysSolvedThenTheRelaunchOffersNewGame() throws IOException {
        writeConfig(AUTO_NEW_CONFIG);
        launchAppToDialog();
        // auto_new on with no file auto-generates at boot; acknowledge it to reach a fresh game.
        continueGeneration();
        sh("logcat -c\n");
        // Remember an empty cell before Solve, so it is known non-given (Solve fills it, so it can be cleared).
        final int[] cell = firstEmptyCellCenter();
        openMenu("Edit");
        need(By.res("edit-solve"), UI_WAIT_MS).click();
        // Solve fills the board quietly; clear the remembered cell and undo the clear to win by play, which offers Keep / New game.
        clearAndRefillCell(cell);
        // The win dialog offers Keep / New game; Keep stays on the solved board and autosaves it.
        need(By.res(ASK_CANCEL), UI_WAIT_MS).click();
        awaitLog(CURRENT_FILE_WRITE);

        sh("am force-stop " + APP + "\n");
        launchAppToDialog();
        // The restored board is solved, so auto_new on asks whether to start a new game.
        need(By.res(ASK_TEXT), UI_WAIT_MS);
    }

    /**
     * The win dialog's New game branch: winning by play with auto_new on offers Keep / New game; New game
     * generates the next game, leaving the solved board behind.
     */
    @Test
    public void winningAndChoosingNewGameGeneratesTheNextGame() throws IOException {
        writeConfig(AUTO_NEW_CONFIG);
        launchAppToDialog();
        // auto_new on with no file auto-generates at boot; acknowledge it to reach a fresh game.
        continueGeneration();
        sh("logcat -c\n");
        // Remember an empty cell before Solve, so it is known non-given (Solve fills it, so it can be cleared).
        final int[] cell = firstEmptyCellCenter();
        openMenu("Edit");
        need(By.res("edit-solve"), UI_WAIT_MS).click();
        // Solve fills the board quietly; clear the remembered cell and undo the clear to win by play, which offers Keep / New game.
        clearAndRefillCell(cell);
        // New game (rightmost) generates the next game.
        need(By.res(ASK_OK), UI_WAIT_MS).click();
        continueGeneration();
        // Always Replace is on by default: the new game's first autosave replaces the boot game's file silently.
        // The new board has empty cells: it is not the solved board.
        firstEmptyCellCenter();
    }

    /** A new game's first autosave over an existing file asks first; answer Replace. */
    private void replaceWhenAsked(String name) {
        final String question = need(By.res(ASK_TEXT), UI_WAIT_MS).getText();
        assertTrue("the replace question names " + name + ": " + question, question.contains(name));
        need(By.res(ASK_OK), UI_WAIT_MS).click();
    }

    /** DocumentsUI's Back first walks up the folder tree; press it until the app is in front again. */
    private void backOutOfPicker() {
        for (int i = 0; i < PICKER_BACK_LIMIT && !APP.equals(device.getCurrentPackageName()); i++) {
            device.pressBack();
            device.waitForIdle();
        }
        assertEquals("the picker closed", APP, device.getCurrentPackageName());
    }

    /**
     * Play until the default file exists, reinstall the app (the file stays, owned by the earlier install), then play
     * again until the app asks what to do. Returns the earlier file's hash.
     */
    private String reachTakenAskAfterReinstall() throws IOException {
        launchApp();
        startKnownGame();
        fillAnEmptyCell();
        awaitDefaultEntry();
        final String earlierHash = fileHash(DEFAULT_PATH);

        reinstallApp();
        writeConfig(ALWAYS_REPLACE_OFF_CONFIG);
        tappedCells.clear();

        launchApp();
        // The import itself meets the earlier install's file and asks.
        importKnownPuzzle();
        need(By.res(ASK_OK), UI_WAIT_MS);
        return earlierHash;
    }

    /** Uninstall and install the app; its files stay, owned by no install. */
    private void reinstallApp() throws IOException {
        final String reinstalled = sh("pm uninstall " + APP + "\n" + "pm install -t " + APP_APK_ON_DEVICE + "\n");
        assertTrue("reinstall: " + reinstalled, reinstalled.trim().endsWith("Success"));
    }


    /** A system dimension in pixels, e.g. a system bar's height. */
    private static int systemDimension(String name) {
        final Resources system = Resources.getSystem();
        return system.getDimensionPixelSize(system.getIdentifier(name, "dimen", "android"));
    }

    private static int rgbSum(int color) {
        return Color.red(color) + Color.green(color) + Color.blue(color);
    }

    private void writeAutoSaveConfig(boolean autoRestore) throws IOException {
        writeConfig(String.format(AUTO_SAVE_CONFIG_FMT, autoRestore));
    }

    private void writeConfig(String config) throws IOException {
        sh("run-as " + APP + " mkdir -p files\n"
            + "echo '" + config + "' | run-as " + APP + " sh -c 'cat > files/config.json'\n");
    }

    private void launchApp() throws IOException {
        sh("am start -W -n " + APP + "/.MainActivity\n");
        need(By.res("board"), UI_WAIT_MS);
        need(By.res(MENU_TOGGLE), UI_WAIT_MS);
    }

    /**
     * Start the app for a test whose launch opens a dialog: the page behind a dialog is inert, so the board and the menu
     * are not in the accessibility tree until the test has answered it. The test waits for its own dialog next.
     */
    private void launchAppToDialog() throws IOException {
        sh("am start -W -n " + APP + "/.MainActivity\n");
    }

    /** Press the hamburger so the menu titles show, then open the titled menu. */
    private void openMenu(String title) {
        need(By.res(MENU_TOGGLE), UI_WAIT_MS).click();
        need(By.text(title), UI_WAIT_MS).click();
    }

    /**
     * Start the game every test plays from: Import the known puzzle and wait until its givens are on the board.
     * Core writes nothing for an import, so the default file appears only after the test's first move.
     */
    private void startKnownGame() throws IOException {
        importKnownPuzzle();
        final long deadline = SystemClock.uptimeMillis() + UI_WAIT_MS;
        while (filledCellCount() != KNOWN_GIVENS && SystemClock.uptimeMillis() < deadline) SystemClock.sleep(POLL_MS);
        assertEquals("the known puzzle's givens are on the board", KNOWN_GIVENS, filledCellCount());
    }

    /** File → Import of the known puzzle, without waiting for the board: for a test where a question opens over it. */
    private void importKnownPuzzle() {
        openMenu("File");
        need(By.res("file-import"), UI_WAIT_MS).click();
        needPickerItem(KNOWN_PUZZLE_NAME).click();
        tappedCells.clear();
        knownGame = true;
    }

    /**
     * Start a game with File → New → Easy. The puzzle is generated at random, so only a test of New or of generation
     * uses this, and it never fills a digit afterwards: nothing is known about the board.
     */
    private void newEasyGame() {
        openMenu("File");
        need(By.res("file-new"), UI_WAIT_MS).click();
        need(By.text("Easy").clickable(true), UI_WAIT_MS).click();
        continueGeneration();
        tappedCells.clear();
        knownGame = false;
    }

    /** Wait for the generation modal's Continue and tap it until it closes. */
    private void continueGeneration() {
        // Before Android 14 the node cache can keep Continue disabled after it is enabled, so tap until the modal closes.
        final BySelector continueButton = By.res("generating-modal-continue");
        final UiObject2 cont = need(continueButton, UI_WAIT_MS);
        final long deadline = SystemClock.uptimeMillis() + GENERATE_WAIT_MS;
        while (!device.wait(Until.gone(continueButton), NODE_CACHE_WAIT_MS)) {
            assertTrue("generating modal did not close within " + GENERATE_WAIT_MS + " ms", SystemClock.uptimeMillis() < deadline);
            cont.click();
        }
        // A generated game has replaced the board: its digits are random, so the known solution no longer applies.
        knownGame = false;
    }

    /**
     * In DocumentsUI's create picker (whichever folder it opens in), type `name` and save. The name field is
     * focused when the dialog opens, so a raised IME can sit over the Save button and swallow the click.
     */
    private void saveInCreatePicker(String name) throws IOException {
        need(By.res(PICKER_SAVE), UI_WAIT_MS);
        need(By.res(PICKER_NAME_FIELD).clazz("android.widget.EditText"), UI_WAIT_MS).setText(name);
        hideIme();
        need(By.res(PICKER_SAVE), UI_WAIT_MS).click();
    }

    /**
     * Take a raised IME down before the picker is touched. BACK closes the IME first and only reaches the dialog
     * when none is up, so this is a no-op on a device whose keyboard never shows.
     */
    private void hideIme() throws IOException {
        if (sh("dumpsys input_method | grep -m1 'mInputShown=true'\n").isEmpty()) return;
        device.pressBack();
        device.waitForIdle();
        assertTrue("the IME came down before Save",
            sh("dumpsys input_method | grep -m1 'mInputShown=true'\n").isEmpty());
    }

    @Test
    public void pencilModeMarksACellWithAllNineMarksInsideItAtLeastTheFloorSize() throws IOException {
        writeConfig(AUTO_PENCIL_OFF_CONFIG);
        launchApp();
        startKnownGame();
        final int[] cell = firstEmptyCellCenter();
        device.click(cell[0], cell[1]);
        final UiObject2 pad = need(By.res("play-pad"), UI_WAIT_MS);
        // UiAutomator sees no text or description on the pressed-state toggles; Pencil is the first on the pad (Region is the second).
        pad.findObject(By.clazz("android.widget.ToggleButton")).click();
        for (int d = 1; d <= DIGIT_COUNT; d++) {
            need(By.res("play-pad"), UI_WAIT_MS).findObject(By.text(String.valueOf(d))).click();
        }
        final int half = cell[2] / 2;
        final Rect cellRect = new Rect(cell[0] - half, cell[1] - half, cell[0] + half, cell[1] + half);
        final int floorPx = Math.round(MARK_FLOOR_DP * Resources.getSystem().getDisplayMetrics().density);
        assertTrue("a mark's slot in " + cellRect + " is under " + floorPx + "px", cellRect.width() / MARK_GRID >= floorPx);
        // WebView does not report a cell's marks to accessibility, so read them off the screen.
        int inked = 0;
        for (int read = 0; read < MARK_SCREEN_READS && inked < DIGIT_COUNT; read++) {
            device.waitForIdle();
            SystemClock.sleep(MARK_SCREEN_READ_GAP_MS);
            inked = inkedMarkSlots(cellRect);
        }
        assertEquals("marks drawn in the nine slots of " + cellRect, DIGIT_COUNT, inked);
    }

    /** A boot that refuses its settings says so when it fails, not when the app's readiness poll gives up. */
    @Test
    public void aRefusedSettingsFileIsReportedWhenTheBootFailsNotAfterTheReadinessTimeout() throws IOException {
        writeConfig(CORRUPT_CONFIG);
        try {
            final long started = SystemClock.uptimeMillis();
            sh("am start -n " + APP + "/.MainActivity\n");

            need(By.textContains(SETTINGS_REFUSAL_ADVICE), UI_WAIT_MS);
            final long elapsed = SystemClock.uptimeMillis() - started;
            assertTrue("the refusal took " + elapsed + " ms, the pace of the readiness timeout",
                elapsed < BOOT_REFUSAL_WAIT_MS);
            awaitLog(Pattern.compile("config file does not parse"));
        } finally {
            // The app cannot start on this file; a missing one plays on the defaults.
            sh("run-as " + APP + " rm -f files/config.json\n");
        }
    }

    /** How many of the cell's nine mark slots have ink in their middle, against the slot's own corner as background. */
    private int inkedMarkSlots(Rect cellRect) {
        final Bitmap frame = InstrumentationRegistry.getInstrumentation().getUiAutomation().takeScreenshot();
        assertNotNull("no screenshot", frame);
        final int slot = cellRect.width() / MARK_GRID;
        final int inset = slot / 4;
        int inked = 0;
        for (int k = 0; k < DIGIT_COUNT; k++) {
            final int left = cellRect.left + (k % MARK_GRID) * slot;
            final int top = cellRect.top + (k / MARK_GRID) * slot;
            final int background = rgbSum(frame.getPixel(left + inset / 2, top + inset / 2));
            boolean ink = false;
            for (int y = top + inset; y < top + slot - inset && !ink; y++) {
                for (int x = left + inset; x < left + slot - inset && !ink; x++) {
                    ink = Math.abs(rgbSum(frame.getPixel(x, y)) - background) > INK_CONTRAST;
                }
            }
            if (ink) inked++;
        }
        frame.recycle();
        return inked;
    }

    /** One window hierarchy snapshot, parsed. */
    private List<SnapshotNode> windowNodes() throws IOException {
        device.waitForIdle();
        final ByteArrayOutputStream xml = new ByteArrayOutputStream();
        device.dumpWindowHierarchy(xml);
        return SnapshotNode.parse(xml.toString(StandardCharsets.UTF_8.name()));
    }

    /** Tap the first empty cell not yet tapped (found from the row and column labels); selecting it is itself written. */
    private void tapAnEmptyCell() throws IOException {
        final int[] cell = firstEmptyCellCenter();
        tappedCells.add(cell[0] + "," + cell[1]);
        device.click(cell[0], cell[1]);
    }

    /** Tap the first empty cell not yet tapped and enter its solution digit on the play pad: a correct fill, never a conflict. */
    private void fillAnEmptyCell() throws IOException {
        assertTrue("fills need the known puzzle: a game from New has no known solution", knownGame);
        final int[] cell = firstEmptyCellCenter();
        tappedCells.add(cell[0] + "," + cell[1]);
        device.click(cell[0], cell[1]);
        need(By.res("play-pad"), UI_WAIT_MS).findObject(By.text(solutionDigit(cell))).click();
    }

    /**
     * A move on a board from New, whose digits are random: enter a digit in the first empty cell. It may clash with a
     * given, which turns Solve off, so a test that makes this move never uses Solve afterwards.
     */
    private void moveOnGeneratedGame() throws IOException {
        assertFalse("a known game takes fillAnEmptyCell", knownGame);
        final int[] cell = firstEmptyCellCenter();
        tappedCells.add(cell[0] + "," + cell[1]);
        device.click(cell[0], cell[1]);
        need(By.res("play-pad"), UI_WAIT_MS).findObject(By.text(ANY_DIGIT)).click();
    }

    /** The solution digit of the cell `firstEmptyCellCenter` found, as the pad's button text. */
    private static String solutionDigit(int[] cell) {
        final int index = cell[CELL_ROW] * COLUMN_LABELS.length() + cell[CELL_COL];
        return KNOWN_SOLUTION.substring(index, index + 1);
    }

    /**
     * The first empty cell not yet tapped, as {centre x, centre y, cell pitch, row, column}. Reads one hierarchy snapshot (live WebView
     * nodes are replaced while the board redraws); a snapshot taken mid-rebuild may lack the board, so take another.
     */
    private int[] firstEmptyCellCenter() throws IOException {
        // Cells arrive in board order, row by row, so the first untapped empty one is the first empty cell.
        for (SnapshotNode n : boardCellNodes()) {
            final Matcher label = CELL_LABEL.matcher(n.description);
            if (!label.matches() || !CELL_EMPTY.equals(label.group(CELL_VALUE_GROUP))) continue;
            final int x = n.bounds.centerX();
            final int y = n.bounds.centerY();
            if (tappedCells.contains(x + "," + y)) continue;
            final int row = label.group(CELL_ROW_GROUP).charAt(0) - '1';
            final int col = label.group(CELL_COL_GROUP).charAt(0) - 'A';
            return new int[] { x, y, n.bounds.width(), row, col };
        }
        fail("the board has no empty cell");
        return null;
    }

    /**
     * The board's cell nodes in board order, from one hierarchy snapshot: a cell is the node whose content description is core's
     * cell label ("C1, 3, given"). A snapshot taken while the board redraws may lack it, so take another.
     */
    private List<SnapshotNode> boardCellNodes() throws IOException {
        final long deadline = SystemClock.uptimeMillis() + UI_WAIT_MS;
        List<SnapshotNode> nodes;
        Rect board;
        do {
            nodes = windowNodes();
            board = null;
            for (SnapshotNode n : nodes) {
                if ("board".equals(n.resourceId)) board = n.bounds;
            }
            if (board == null) SystemClock.sleep(POLL_MS);
        } while (board == null && SystemClock.uptimeMillis() < deadline);
        assertNotNull("the board is not shown", board);
        final List<SnapshotNode> cells = new ArrayList<>();
        for (SnapshotNode n : nodes) {
            if (board.contains(n.bounds) && CELL_LABEL.matcher(n.description).matches()) cells.add(n);
        }
        return cells;
    }

    /** The digit count once it has stopped changing: two reads a moment apart agree, so a digit still being drawn is counted. */
    private int settledFilledCellCount() throws IOException {
        final long deadline = SystemClock.uptimeMillis() + UI_WAIT_MS;
        int previous = filledCellCount();
        while (SystemClock.uptimeMillis() < deadline) {
            SystemClock.sleep(SETTLE_MS);
            final int now = filledCellCount();
            if (now == previous) return now;
            previous = now;
        }
        fail("the digit count on the board never settled");
        return previous;
    }

    /** How many cells of the board show a digit now, from one hierarchy snapshot. */
    private int filledCellCount() throws IOException {
        int count = 0;
        for (SnapshotNode n : boardCellNodes()) {
            final Matcher label = CELL_LABEL.matcher(n.description);
            if (label.matches() && !CELL_EMPTY.equals(label.group(CELL_VALUE_GROUP))) count++;
        }
        return count;
    }

    /** Clear the cell Solve filled at `cell` and undo the clear, so the board returns to solved and the win dialog fires. */
    private void clearAndRefillCell(int[] cell) throws IOException {
        final int x = cell[0];
        final int y = cell[1];
        device.click(x, y);
        // Clear enables only once the tapped cell is selected; wait for it, then clear.
        final BySelector clearButton = By.desc("Clear selected cell");
        final long deadline = SystemClock.uptimeMillis() + UI_WAIT_MS;
        UiObject2 clear;
        while ((clear = need(By.res("play-pad"), UI_WAIT_MS).findObject(clearButton)) != null && !clear.isEnabled() && SystemClock.uptimeMillis() < deadline) {
            device.click(x, y);
            SystemClock.sleep(POLL_MS);
        }
        assertNotNull("Clear is not enabled after tapping the cell", clear);
        clear.click();
        device.waitForIdle();
        // Undo the clear: the board returns to solved, which fires the win dialog.
        need(By.res("play-pad"), UI_WAIT_MS).findObject(By.desc("Undo")).click();
    }

    /** UiAutomator's node cache can keep a stale copy of the page; it is cleared between short waits. */
    private UiObject2 need(BySelector selector, long timeoutMs) {
        final UiAutomation automation = InstrumentationRegistry.getInstrumentation().getUiAutomation();
        final long deadline = SystemClock.uptimeMillis() + timeoutMs;
        UiObject2 found;
        while ((found = device.wait(Until.findObject(selector), NODE_CACHE_WAIT_MS)) == null
            && SystemClock.uptimeMillis() < deadline) {
            // Only Android 14+ keeps a node cache that can go stale behind a WebView update.
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) automation.clearCache();
        }
        assertNotNull("not shown within " + timeoutMs + " ms: " + selector, found);
        return found;
    }

    /**
     * A picker entry by name. Other files in the folder can push it under the navigation bar, and the file list
     * does not report itself scrollable while its header can still collapse, so a swipe brings the entry up.
     */
    private UiObject2 needPickerItem(String name) {
        final BySelector item = By.res(PICKER_ITEM_NAME).text(name);
        final long deadline = SystemClock.uptimeMillis() + UI_WAIT_MS;
        UiObject2 found;
        while ((found = device.wait(Until.findObject(item), NODE_CACHE_WAIT_MS)) == null
            && SystemClock.uptimeMillis() < deadline) {
            final UiObject2 list = device.findObject(By.res(PICKER_FILE_LIST));
            if (list != null) list.swipe(Direction.UP, PICKER_SWIPE_PERCENT);
        }
        assertNotNull("not listed within " + UI_WAIT_MS + " ms: " + item, found);
        return found;
    }

    private String awaitFileLabel(String expected) {
        device.wait(Until.hasObject(By.res(FILE_LABEL).text(expected)), UI_WAIT_MS);
        return need(By.res(FILE_LABEL), UI_WAIT_MS).getText();
    }

    private MediaEntry awaitDefaultEntry() throws IOException {
        final long deadline = SystemClock.uptimeMillis() + UI_WAIT_MS;
        List<MediaEntry> entries = defaultOrRenamedEntries();
        while (entries.isEmpty() && SystemClock.uptimeMillis() < deadline) {
            SystemClock.sleep(POLL_MS);
            entries = defaultOrRenamedEntries();
        }
        assertEquals("exactly the default save entry: " + entries, 1, entries.size());
        assertEquals(DEFAULT_NAME, entries.get(0).name);
        return entries.get(0);
    }

    private List<MediaEntry> defaultOrRenamedEntries() throws IOException {
        final String out = sh("content query --uri content://media/external/downloads"
            + " --projection _id:_display_name:owner_package_name"
            + " --where \"relative_path='" + SAVE_RELATIVE_PATH + "'\"\n");
        final List<MediaEntry> entries = new ArrayList<>();
        for (String line : out.split("\n")) {
            final Matcher m = MEDIA_ROW.matcher(line.trim());
            if (!m.find()) continue;
            if (!DEFAULT_OR_RENAMED.matcher(m.group(2)).matches()) continue;
            entries.add(new MediaEntry(Long.parseLong(m.group(1)), m.group(2), m.group(3)));
        }
        return entries;
    }

    /** Paths of files the create picker saved under the chosen name, wherever its folder was. */
    private List<String> chosenNamePaths() throws IOException {
        final String out = sh("content query --uri content://media/external/file --projection _data"
            + " --where \"_display_name LIKE '" + CHOSEN_NAME_LIKE + "'\"\n");
        final List<String> paths = new ArrayList<>();
        for (String line : out.split("\n")) {
            final Matcher m = MEDIA_PATH.matcher(line.trim());
            if (m.find()) paths.add(m.group(1));
        }
        return paths;
    }

    private String awaitChosenNamePath() throws IOException {
        final long deadline = SystemClock.uptimeMillis() + UI_WAIT_MS;
        List<String> paths = chosenNamePaths();
        while (paths.isEmpty() && SystemClock.uptimeMillis() < deadline) {
            SystemClock.sleep(POLL_MS);
            paths = chosenNamePaths();
        }
        assertEquals("one file under the chosen name: " + paths, 1, paths.size());
        return paths.get(0);
    }

    private void awaitNoChosenNameFile() throws IOException {
        final long deadline = SystemClock.uptimeMillis() + UI_WAIT_MS;
        List<String> paths;
        while (!(paths = chosenNamePaths()).isEmpty()) {
            if (SystemClock.uptimeMillis() > deadline) fail("a file is left under the chosen name: " + paths);
            SystemClock.sleep(POLL_MS);
        }
    }

    private void deleteChosenNameFiles() throws IOException {
        final StringBuilder script = new StringBuilder();
        for (String path : chosenNamePaths()) script.append("rm -f '").append(path).append("'\n");
        script.append("content delete --uri content://media/external/file --where \"_display_name LIKE '")
            .append(CHOSEN_NAME_LIKE).append("'\"\n");
        sh(script.toString());
    }

    private String boundNameNow() throws IOException {
        final Matcher m = CURRENT_FILE_NAME.matcher(sh("run-as " + APP + " cat files/config.json 2>/dev/null\n"));
        return m.find() ? m.group(1) : "";
    }

    /** Wait until `config.json` stores the current file's default flag as `isDefault`. */
    private void awaitStoredIsDefault(boolean isDefault) throws IOException {
        final Pattern stored = Pattern.compile("\"is_default\"\\s*:\\s*" + isDefault);
        final long deadline = SystemClock.uptimeMillis() + UI_WAIT_MS;
        String config = "";
        while (SystemClock.uptimeMillis() <= deadline) {
            config = sh("run-as " + APP + " cat files/config.json 2>/dev/null\n");
            if (stored.matcher(config).find()) return;
            SystemClock.sleep(POLL_MS);
        }
        fail("config.json does not store is_default " + isDefault + ": " + config);
    }

    /** Wait until `config.json` stores the current file as a media store target with a content Uri. */
    private void awaitStoredMediaStoreUri() throws IOException {
        final Pattern scheme = Pattern.compile("\"scheme\"\\s*:\\s*\"media_store\"");
        final Pattern uri = Pattern.compile("\"uri\"\\s*:\\s*\"content://");
        final long deadline = SystemClock.uptimeMillis() + UI_WAIT_MS;
        String config = "";
        while (SystemClock.uptimeMillis() <= deadline) {
            config = sh("run-as " + APP + " cat files/config.json 2>/dev/null\n");
            if (scheme.matcher(config).find() && uri.matcher(config).find()) return;
            SystemClock.sleep(POLL_MS);
        }
        fail("config.json does not store a media store target: " + config);
    }

    private String awaitBoundName() throws IOException {
        final long deadline = SystemClock.uptimeMillis() + UI_WAIT_MS;
        while (true) {
            final String name = boundNameNow();
            if (!name.isEmpty()) return name;
            if (SystemClock.uptimeMillis() > deadline) fail("the app bound no file");
            SystemClock.sleep(POLL_MS);
        }
    }

    /** How many lines in the device log match `pattern` (a grep expression), as the text grep prints. */
    private String logLineCount(String pattern) throws IOException {
        return sh("logcat -d | grep -c '" + pattern + "'\n").trim();
    }

    /** How many lines of the device log say `line`. */
    private int appLineCount(String line) throws IOException {
        return Integer.parseInt(logLineCount(line));
    }

    /** Wait until the device log holds more lines saying `line` than `already`. */
    private void awaitLineCountAbove(String line, int already) throws IOException {
        final long deadline = SystemClock.uptimeMillis() + UI_WAIT_MS;
        while (appLineCount(line) <= already) {
            if (SystemClock.uptimeMillis() > deadline) fail("no new log line like " + line);
            SystemClock.sleep(POLL_MS);
        }
    }

    /**
     * Wait until the background and foreground lines stop changing, so a round trip the test's setup started (an Import
     * picker) has finished before the test counts the lines its own action adds.
     */
    private void awaitAppLinesQuiet() throws IOException {
        final long deadline = SystemClock.uptimeMillis() + UI_WAIT_MS;
        String last = appLineCount(APP_BACKGROUND_LOG) + "/" + appLineCount(APP_FOREGROUND_LOG);
        while (true) {
            SystemClock.sleep(LOG_QUIET_MS);
            final String now = appLineCount(APP_BACKGROUND_LOG) + "/" + appLineCount(APP_FOREGROUND_LOG);
            if (now.equals(last)) return;
            if (SystemClock.uptimeMillis() > deadline) fail("the background and foreground lines never settled: " + now);
            last = now;
        }
    }

    /** Wait until the device log has a line matching `line`. */
    private void awaitLog(Pattern line) throws IOException {
        final long deadline = SystemClock.uptimeMillis() + UI_WAIT_MS;
        while (!line.matcher(sh("logcat -d\n")).find()) {
            if (SystemClock.uptimeMillis() > deadline) fail("no log line like " + line.pattern());
            SystemClock.sleep(POLL_MS);
        }
    }

    private String fileHash(String path) throws IOException {
        final String out = sh("md5sum '" + path + "'\n").trim();
        assertTrue("cannot read " + path + ": " + out, out.matches("[0-9a-f]{32} .*"));
        return out.substring(0, 32);
    }

    /** When the file at `path` was last written, in whole seconds. */
    private long modifiedSeconds(String path) throws IOException {
        final String out = sh("stat -c %Y '" + path + "'\n").trim();
        assertTrue("cannot stat " + path + ": " + out, out.matches("[0-9]+"));
        return Long.parseLong(out);
    }

    /** Wait until the file at `path` changes from `previous`; returns the new hash. */
    private String awaitFileHashOtherThan(String path, String previous) throws IOException {
        final long deadline = SystemClock.uptimeMillis() + UI_WAIT_MS;
        String hash;
        while ((hash = fileHash(path)).equals(previous)) {
            if (SystemClock.uptimeMillis() > deadline) fail(path + " was not rewritten");
            SystemClock.sleep(POLL_MS);
        }
        return hash;
    }

    /** Run a script in the device shell (stdin-fed, so quoting and pipes work) and return its output. */
    private static String sh(String script) throws IOException {
        final UiAutomation automation = InstrumentationRegistry.getInstrumentation().getUiAutomation();
        final ParcelFileDescriptor[] fds = automation.executeShellCommandRw("sh");
        try (OutputStream in = new ParcelFileDescriptor.AutoCloseOutputStream(fds[1])) {
            in.write(script.getBytes(StandardCharsets.UTF_8));
        }
        try (InputStream out = new ParcelFileDescriptor.AutoCloseInputStream(fds[0])) {
            final ByteArrayOutputStream buf = new ByteArrayOutputStream();
            final byte[] chunk = new byte[4096];
            for (int n; (n = out.read(chunk)) != -1; ) buf.write(chunk, 0, n);
            return buf.toString(StandardCharsets.UTF_8.name());
        }
    }
}
