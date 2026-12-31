package com.wigzell.sudoku_zig;

import android.app.Activity;
import android.app.Application.ActivityLifecycleCallbacks;
import android.os.Bundle;

/**
 * Detects the whole app leaving and returning to the screen, and tells a listener. An Android app keeps running
 * while it is off screen, and one activity's pause or stop is not that. The number of started activities is: zero
 * started means the whole app is off screen. This class only detects; what to do about it is the listener's.
 */
public final class AppVisibility implements ActivityLifecycleCallbacks {

    /** Told once per change: the app left the screen, or came back. */
    public interface Listener {
        /** The last started activity stopped: the whole app is off screen. */
        void onBackground();

        /** The first activity started: the app is on screen again. */
        void onForeground();
    }

    private final Listener listener;

    /** Activities that are started and not yet stopped; zero while the whole app is off screen. */
    private int startedActivities = 0;

    /** A detector that reports to `listener`; register it with `Application.registerActivityLifecycleCallbacks`. */
    public AppVisibility(Listener listener) {
        this.listener = listener;
    }

    @Override
    public void onActivityStarted(Activity activity) {
        startedActivities++;
        if (startedActivities == 1) listener.onForeground();
    }

    @Override
    public void onActivityStopped(Activity activity) {
        startedActivities--;
        if (startedActivities == 0) listener.onBackground();
    }

    @Override
    public void onActivityCreated(Activity activity, Bundle savedInstanceState) {}

    @Override
    public void onActivityResumed(Activity activity) {}

    @Override
    public void onActivityPaused(Activity activity) {}

    @Override
    public void onActivitySaveInstanceState(Activity activity, Bundle outState) {}

    @Override
    public void onActivityDestroyed(Activity activity) {}
}
