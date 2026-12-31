package com.wigzell.sudoku_zig;

import android.app.Application;
import android.util.Log;

/**
 * The app's process-wide setup. It runs the app-visibility detector, so the app can tell when it is off screen,
 * and registers the listeners that act on it.
 */
public class SudokuApplication extends Application {

    @Override
    public void onCreate() {
        super.onCreate();
        registerActivityLifecycleCallbacks(new AppVisibility(new LogListener()));
    }

    /** A stand-in listener that only logs each change, so the detector can be watched working. Later listeners replace it. */
    private static final class LogListener implements AppVisibility.Listener {
        private static final String BACKGROUND_LINE = "app moved to the background";
        private static final String FOREGROUND_LINE = "app moved to the foreground";

        @Override
        public void onBackground() {
            Log.i(JniHost.logIdentity(), BACKGROUND_LINE);
        }

        @Override
        public void onForeground() {
            Log.i(JniHost.logIdentity(), FOREGROUND_LINE);
        }
    }
}
