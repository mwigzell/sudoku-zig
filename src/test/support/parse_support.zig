// Test helper: a terminal parse that must be one valid command, so tests do not switch on every parse result.
const command = @import("../../core/command.zig");

/// The command in `result`; fails the test when the parse was an error or the player backing out of the Menu or typing AutoPencil.
pub fn expectValid(result: command.ParseCommandResult) error{TestFailed}!command.Command {
    return switch (result) {
        .valid => |cmd| cmd,
        .error_msg, .menu, .auto_pencil => error.TestFailed,
    };
}
