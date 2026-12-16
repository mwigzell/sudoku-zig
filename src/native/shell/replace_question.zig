//! The terminal's own "replace this file?" question, asked when a Save As names a file that is
//! already there. A picker on web and Android asks its own; this is the terminal's stand-in for it.
const std = @import("std");
const logger = @import("../../core/logger.zig");
const step = @import("../../core/flow/step.zig");

const log = logger.Logger(.shell);

/// Title of the question.
pub const TITLE = "Replace file?";
/// Text of the question; `{s}` is the file's base name.
const FMT = "The file {s} already exists. Do you want to replace it?";
/// Button that writes over the file.
const REPLACE_LABEL = "Replace";
/// Button that leaves the file as it is.
const CANCEL_LABEL = "Cancel";

/// The question for `name`, its text written into `buf`; null when the name does not fit.
pub fn forFile(buf: []u8, name: []const u8) ?step.PromptMessage {
    const text = std.fmt.bufPrint(buf, FMT, .{std.fs.path.basename(name)}) catch |err| {
        log.info("expected: the replace question for {s} does not fit ({s})", .{ name, @errorName(err) });
        return null;
    };
    return step.makeQuestion(.warning, TITLE, text, REPLACE_LABEL, CANCEL_LABEL).prompt_message;
}

test "the question names the file by its base name and offers Replace or Cancel" {
    var buf: [128]u8 = undefined;
    const prompt = forFile(&buf, "/docs/game.sud").?;
    try std.testing.expectEqualStrings("The file game.sud already exists. Do you want to replace it?", prompt.text);
    try std.testing.expectEqual(@as(usize, 2), prompt.buttons.len);
    try std.testing.expectEqualStrings(REPLACE_LABEL, prompt.buttons[step.QUESTION_OK]);
}

test "a name too long for the buffer gives no question" {
    var tiny: [4]u8 = undefined;
    try std.testing.expect(forFile(&tiny, "game.sud") == null);
}
