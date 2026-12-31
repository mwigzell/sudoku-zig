package com.wigzell.sudoku_zig;

import android.app.Application;

/** The app's process-wide setup. It runs the app-visibility detector, so the app can tell when it is off screen. */
public class SudokuApplication extends Application {

    /** The one detector; the activity adds the listener that acts on it. */
    private static final AppVisibility VISIBILITY = new AppVisibility();

    /** The app-visibility detector: add a listener to be told when the whole app leaves or returns to the screen. */
    public static AppVisibility visibility() {
        return VISIBILITY;
    }

    @Override
    public void onCreate() {
        super.onCreate();
        registerActivityLifecycleCallbacks(VISIBILITY);
    }
}
