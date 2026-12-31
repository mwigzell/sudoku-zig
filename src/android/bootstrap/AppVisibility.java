package com.wigzell.sudoku_zig;

import android.app.Activity;
import android.app.Application.ActivityLifecycleCallbacks;
import android.os.Bundle;
import java.util.concurrent.CopyOnWriteArrayList;

/**
 * Detects the whole app leaving and returning to the screen, and tells a listener. An Android app keeps running
 * while it is off screen, and one activity's pause or stop is not that. The number of started activities is: zero
 * started means the whole app is off screen, except while the app's own file picker is open: the player is still in
 * the app's flow then, so nothing is reported. This class only detects; what to do about it is the listener's.
 */
public final class AppVisibility implements ActivityLifecycleCallbacks {

    /** Told once per change: the app left the screen, or came back. */
    public interface Listener {
        /** The last started activity stopped: the whole app is off screen. */
        void onBackground();

        /** The first activity started: the app is on screen again. */
        void onForeground();
    }

    /** Who is told of each change, in the order they were added. */
    private final CopyOnWriteArrayList<Listener> listeners = new CopyOnWriteArrayList<>();

    /** Activities that are started and not yet stopped; zero while the whole app is off screen. */
    private int startedActivities = 0;

    /** An app-launched picker is open: its screen takes the app's own activities off screen, but the app is in use. */
    private volatile boolean pickerOpen = false;

    /** The listeners were told the app left, so they are told it came back. */
    private boolean awayReported = false;

    /** Add a listener, told of every later change; register the detector with `Application.registerActivityLifecycleCallbacks`. */
    public void addListener(Listener listener) {
        listeners.add(listener);
    }

    /** Stop telling `listener`; a listener tied to an activity leaves when the activity does. */
    public void removeListener(Listener listener) {
        listeners.remove(listener);
    }

    /** The app starts (`true`) or finishes (`false`) a file picker; while one is open the detector reports no change. */
    public void setPickerOpen(boolean open) {
        pickerOpen = open;
    }

    @Override
    public void onActivityStarted(Activity activity) {
        startedActivities++;
        if (startedActivities != 1 || !awayReported) return;
        awayReported = false;
        for (Listener each : listeners) each.onForeground();
    }

    @Override
    public void onActivityStopped(Activity activity) {
        startedActivities--;
        if (startedActivities != 0 || pickerOpen) return;
        awayReported = true;
        for (Listener each : listeners) each.onBackground();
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
