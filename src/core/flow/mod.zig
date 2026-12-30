// Core-driven flows: each front end runs one `Flow` at a time by feeding
// step results back into `next` until a terminal step.
const std = @import("std");
const save_mod = @import("save.zig");
const autosave_mod = @import("autosave.zig");
const startup_mod = @import("startup.zig");
const config_flow = @import("config.zig");
const export_mod = @import("export.zig");
const command_mod = @import("command.zig");

pub const step = @import("step.zig");
pub const step_handler = @import("step_handler.zig");
pub const file_session = @import("file_session.zig");
pub const ask_text = @import("ask_text.zig");
pub const Step = step.Step;
pub const Input = step.Input;
pub const PromptMessage = step.PromptMessage;
pub const Wrote = step.Wrote;
pub const FileSession = file_session.FileSession;
pub const AutosaveFlow = autosave_mod.AutosaveFlow;
pub const StartupFlow = startup_mod.StartupFlow;
pub const CommandFlow = command_mod.CommandFlow;
pub const startup = startup_mod;
pub const save = save_mod;
pub const command = command_mod;

pub const Flow = union(enum) {
    autosave: AutosaveFlow,
    startup: StartupFlow,
    command: CommandFlow,

    /// Advance whichever flow is running.
    pub fn next(self: *Flow, input: Input) Step {
        return switch (self.*) {
            .autosave => |*f| f.next(input),
            .startup => |*f| f.next(input),
            .command => |*f| f.next(input),
        };
    }

    /// The text of the open dialog as it stands now, or null when the open step has none that changes.
    pub fn dialogText(self: *Flow) ?[]const u8 {
        return switch (self.*) {
            .command => |*f| f.dialogText(),
            .autosave, .startup => null,
        };
    }
};

pub const isTerminal = step.isTerminal;

test {
    std.testing.refAllDecls(@This());
    _ = save_mod;
    _ = autosave_mod;
    _ = startup_mod;
    _ = config_flow;
    _ = export_mod;
    _ = command_mod;
    _ = file_session;
}
