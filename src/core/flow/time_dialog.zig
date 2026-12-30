//! The Time dialog: the stopwatch's time and the button that pauses or resumes it. Core words it, so every
//! front end shows the same title, text and buttons; the front end only draws the prompt and reports the press.

// The command's face names the dialog; the stopwatch's phase picks its buttons.
const std = @import("std");
const command = @import("../command.zig");
const step_mod = @import("step.zig");
const stopwatch_mod = @import("../stopwatch.zig");

/// Pause button: stops the count and keeps the dialog open.
pub const PAUSE_LABEL = "Pause";
/// Play button: resumes the count and closes the dialog.
pub const PLAY_LABEL = "Play";

/// The title of the dialog while the stopwatch is paused: the game is held until Play.
pub const PAUSED_TITLE = "Game Paused";

/// What a button press asks of the stopwatch.
pub const Answer = enum { pause, play, close };

/// Buttons while the stopwatch counts: Pause, then OK (the default, which closes).
const RUNNING_BUTTONS: []const []const u8 = &.{ PAUSE_LABEL, step_mod.OK_LABEL };
/// The one button of a paused stopwatch: nothing else can be done until Play.
const PAUSED_BUTTONS: []const []const u8 = &.{PLAY_LABEL};
/// The one button of a stopped stopwatch (before play or after a win): nothing to pause.
const STOPPED_BUTTONS: []const []const u8 = &.{step_mod.OK_LABEL};
/// While counting, dismissing answers OK.
const RUNNING_CLOSE: usize = 1;

/// The Pause shape (SVG path, 24 x 24 box): two bars.
pub const PAUSE_ICON = "M6 5h4v14H6zM14 5h4v14h-4z";
/// The Play shape (SVG path, 24 x 24 box): a triangle.
pub const PLAY_ICON = "M8 5v14l11-7z";
/// Shapes while counting: Pause on the toggle, none on OK.
const RUNNING_ICONS: []const []const u8 = &.{ PAUSE_ICON, "" };
/// The shape of the one button of a paused stopwatch.
const PAUSED_ICONS: []const []const u8 = &.{PLAY_ICON};

/// The dialog for a stopwatch `view` shows; `time` holds the text, so it must outlive the prompt.
pub fn prompt(view: stopwatch_mod.View, time: *stopwatch_mod.TimeText) step_mod.PromptMessage {
    time.* = view.time;
    const buttons = switch (view.phase) {
        .running => RUNNING_BUTTONS,
        .paused => PAUSED_BUTTONS,
        .stopped => STOPPED_BUTTONS,
    };
    const icons: []const []const u8 = switch (view.phase) {
        .running => RUNNING_ICONS,
        .paused => PAUSED_ICONS,
        .stopped => &.{},
    };
    return .{
        .type = .information,
        .title = if (view.phase == .paused) PAUSED_TITLE else title(),
        .text = time.slice(),
        .buttons = buttons,
        .cancel = if (view.phase == .running) RUNNING_CLOSE else null,
        .icons = icons,
        // Only a counting stopwatch changes the text under the open dialog.
        .live = view.phase == .running,
    };
}

/// The text of the open Time dialog as it stands now, written into `time` (which must outlive the slice).
pub fn liveText(view: stopwatch_mod.View, time: *stopwatch_mod.TimeText) []const u8 {
    time.* = view.time;
    return time.slice();
}

/// The dialog's title: core's face for the `time` command.
pub fn title() []const u8 {
    return command.face(.time).label;
}

/// What pressing button `pressed` of a dialog shown for a stopwatch in `phase` asks for.
pub fn answer(phase: stopwatch_mod.Phase, pressed: usize) Answer {
    return switch (phase) {
        .running => if (pressed == RUNNING_CLOSE) .close else .pause,
        .paused => .play,
        .stopped => .close,
    };
}

test "a counting stopwatch offers Pause and OK, with OK the default" {
    var sw: stopwatch_mod.Stopwatch = .{};
    sw.start(0);
    var time: stopwatch_mod.TimeText = undefined;
    const shown = prompt(stopwatch_mod.View.of(sw, 65_000), &time);
    try std.testing.expectEqualStrings("Time", shown.title);
    try std.testing.expectEqualStrings("01:05", shown.text);
    try std.testing.expectEqual(@as(usize, 2), shown.buttons.len);
    try std.testing.expectEqualStrings(PAUSE_LABEL, shown.buttons[0]);
    try std.testing.expectEqual(@as(usize, 1), shown.defaultAnswer());
    try std.testing.expectEqual(Answer.close, answer(.running, shown.defaultAnswer()));
    try std.testing.expectEqual(Answer.pause, answer(.running, 0));
}

test "a paused stopwatch offers only Play" {
    var sw: stopwatch_mod.Stopwatch = .{};
    sw.start(0);
    sw.pause(3_000);
    var time: stopwatch_mod.TimeText = undefined;
    const shown = prompt(stopwatch_mod.View.of(sw, 90_000), &time);
    try std.testing.expectEqualStrings("00:03", shown.text);
    try std.testing.expectEqualStrings(PAUSED_TITLE, shown.title);
    try std.testing.expectEqual(@as(usize, 1), shown.buttons.len);
    try std.testing.expectEqualStrings(PLAY_LABEL, shown.buttons[0]);
    try std.testing.expectEqual(Answer.play, answer(.paused, 0));
}

test "a stopped stopwatch offers only OK" {
    const sw: stopwatch_mod.Stopwatch = .{ .committed_ms = 5_000 };
    var time: stopwatch_mod.TimeText = undefined;
    const shown = prompt(stopwatch_mod.View.of(sw, 1_000_000), &time);
    try std.testing.expectEqual(@as(usize, 1), shown.buttons.len);
    try std.testing.expectEqualStrings(step_mod.OK_LABEL, shown.buttons[0]);
    try std.testing.expectEqual(Answer.close, answer(.stopped, 0));
}

test "the toggle carries its shape: Pause while counting, Play while paused, and only a counting dialog is live" {
    var sw: stopwatch_mod.Stopwatch = .{};
    sw.start(0);
    var time: stopwatch_mod.TimeText = undefined;
    const running = prompt(stopwatch_mod.View.of(sw, 1_000), &time);
    try std.testing.expectEqualStrings(PAUSE_ICON, running.icon(0));
    try std.testing.expectEqualStrings("", running.icon(1));
    try std.testing.expect(running.live);
    sw.pause(2_000);
    const paused = prompt(stopwatch_mod.View.of(sw, 9_000), &time);
    try std.testing.expectEqualStrings(PLAY_ICON, paused.icon(0));
    try std.testing.expect(!paused.live);
}

test "the live text follows the clock" {
    var sw: stopwatch_mod.Stopwatch = .{};
    sw.start(0);
    var time: stopwatch_mod.TimeText = undefined;
    try std.testing.expectEqualStrings("00:07", liveText(stopwatch_mod.View.of(sw, 7_000), &time));
    try std.testing.expectEqualStrings("01:05", liveText(stopwatch_mod.View.of(sw, 65_000), &time));
}
