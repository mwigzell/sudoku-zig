const command = @import("../command.zig");
const config = @import("../config.zig");
const legend = @import("legend.zig");
const flow_step = @import("../flow/step.zig");
const snapshot_mod = @import("../snapshot.zig");
const puzzle_gen = @import("../puzzle_gen/mod.zig");
const Legend = legend.Legend;

/// One draw's worth of state, built by core (`snapshot.build`).
pub const GameSnapshot = snapshot_mod.GameSnapshot;

/// Concrete error set for all Facade method signatures.
pub const Error = error{System};

/// Native terminal renderer vtable: `Sudoku` and `AsciiRenderer` use this loop.
/// Browser play uses wasm JSON exports + JS DOM (ADR-0010) — not this type.
/// A future Zig web/canvas renderer would implement the same shape if added.
///
/// The loop sees only these methods plus the renderer's error set collapsed to
/// `error.System`.
///
/// Contract:
///   * A turn = getCommandInput → dispatch → render + showLegend after a
///     board change, or promptMessage when a message is produced. The renderer
///     itself completes each interactive call (see the method docs).
///   * Borrowed arguments (snapshot, commands, msg, names) are caller-owned;
///     a renderer must not retain them past the call.
///   * The menus read the player's Config, a copy passed to getCommandInput each
///     turn, and draw Settings from core's config table.
///   * The facade is caller-owned and dead after deinit.
pub const Facade = struct {
    context: *anyopaque,

    render_fn: *const fn (*anyopaque, GameSnapshot) Error!void,

    showLegend_fn: *const fn (*anyopaque, Legend) Error!void,

    promptMessage_fn: *const fn (*anyopaque, flow_step.PromptMessage) Error!usize,

    showHelp_fn: *const fn (*anyopaque, ?[]const u8) Error!void,

    askText_fn: *const fn (*anyopaque, []const u8) Error!?[]const u8,

    getCommandInput_fn: *const fn (
        *anyopaque,
        []const []const u8,
        cfg: config.Config,
    ) Error!command.ParseCommandResult,

    report_gen_progress_fn: *const fn (*anyopaque, puzzle_gen.GenProgressEvent) Error!void,

    deinit_fn: *const fn (*anyopaque) void,

    /// Draw the game in full from core's snapshot. A non-null status is drawn non-blocking
    /// (no input read) by renderers with a status surface.
    pub fn render(self: *const Facade, snapshot: GameSnapshot) Error!void {
        return self.render_fn(self.context, snapshot);
    }

    /// Draw the command legend for the caller-supplied available commands.
    pub fn showLegend(self: *const Facade, commands: Legend) Error!void {
        return self.showLegend_fn(self.context, commands);
    }

    /// Show a message the player must acknowledge or answer (an error, a question) and return
    /// the index of the button they pressed (interactive). Status lines ride render's status_msg slot.
    pub fn promptMessage(self: *const Facade, prompt: flow_step.PromptMessage) Error!usize {
        return self.promptMessage_fn(self.context, prompt);
    }

    /// Show Help: the contents with the `focus` entry listed first when core names one, then the entry the
    /// player picks, until the player backs out (interactive).
    pub fn showHelp(self: *const Facade, focus: ?[]const u8) Error!void {
        return self.showHelp_fn(self.context, focus);
    }

    /// Show `prompt` and read one line of text: the terminal's stand-in for a file picker. Null when
    /// the player answered nothing. The line is owned by the renderer until its next askText or deinit.
    pub fn askText(self: *const Facade, prompt: []const u8) Error!?[]const u8 {
        return self.askText_fn(self.context, prompt);
    }

    /// Show a prompt and get user command input, parsed against the offered
    /// command names; `cfg` is the player's Config the menus show. End-of-input reports as error.System.
    pub fn getCommandInput(
        self: *const Facade,
        names: []const []const u8,
        cfg: config.Config,
    ) Error!command.ParseCommandResult {
        return self.getCommandInput_fn(self.context, names, cfg);
    }

    /// Live puzzle generation feedback (native terminal); not gameplay `Event` status.
    pub fn reportGenProgress(self: *const Facade, gen_event: puzzle_gen.GenProgressEvent) Error!void {
        return self.report_gen_progress_fn(self.context, gen_event);
    }

    /// Release all renderer-owned memory — the renderer owns its teardown path
    /// (e.g. self-destroy). The facade is unusable afterwards.
    pub fn deinit(self: *Facade) void {
        self.deinit_fn(self.context);
    }
};

/// Auto-wraps any concrete renderer type into a Facade.
pub fn Make(comptime CT: type) type {
    return struct {
        /// Forward `render` through erased context to the concrete renderer.
        pub fn render_wrapper(ctx: *anyopaque, snapshot: GameSnapshot) Error!void {
            const self: *CT = @ptrCast(@alignCast(@constCast(ctx)));
            self.render(snapshot) catch return error.System;
        }
        /// Forward `showLegend` through erased context to the concrete renderer.
        pub fn showLegend_wrapper(ctx: *anyopaque, commands: Legend) Error!void {
            const self: *CT = @ptrCast(@alignCast(@constCast(ctx)));
            self.showLegend(commands) catch return error.System;
        }
        /// Forward `promptMessage` through erased context to the concrete renderer.
        pub fn promptMessage_wrapper(ctx: *anyopaque, prompt: flow_step.PromptMessage) Error!usize {
            const self: *CT = @ptrCast(@alignCast(@constCast(ctx)));
            return self.promptMessage(prompt) catch return error.System;
        }

        /// Forward `showHelp` through erased context to the concrete renderer.
        pub fn showHelp_wrapper(ctx: *anyopaque, focus: ?[]const u8) Error!void {
            const self: *CT = @ptrCast(@alignCast(@constCast(ctx)));
            return self.showHelp(focus) catch return error.System;
        }

        /// Forward `askText` through erased context to the concrete renderer.
        pub fn askText_wrapper(ctx: *anyopaque, prompt: []const u8) Error!?[]const u8 {
            const self: *CT = @ptrCast(@alignCast(@constCast(ctx)));
            return self.askText(prompt) catch return error.System;
        }

        /// Forward `getCommandInput` through erased context with the player's Config.
        pub fn getCommandInput_wrapper(
            ctx: *anyopaque,
            names: []const []const u8,
            cfg: config.Config,
        ) Error!command.ParseCommandResult {
            const self: *CT = @ptrCast(@alignCast(@constCast(ctx)));
            return self.getCommandInput(names, cfg) catch error.System;
        }

        /// Forward generator progress events through the facade seam.
        pub fn reportGenProgress_wrapper(ctx: *anyopaque, gen_event: puzzle_gen.GenProgressEvent) Error!void {
            const self: *CT = @ptrCast(@alignCast(@constCast(ctx)));
            return self.reportGenProgress(gen_event);
        }

        /// Forward teardown through erased context to the concrete renderer.
        pub fn deinit_wrapper(ctx: *anyopaque) void {
            const self: *CT = @ptrCast(@alignCast(@constCast(ctx)));
            self.deinit();
        }

        /// Build a Facade pointing to the concrete renderer instance.
        pub fn make(instance: *CT) Facade {
            return Facade{
                .context = @ptrCast(@alignCast(instance)),
                .render_fn = render_wrapper,
                .showLegend_fn = showLegend_wrapper,
                .promptMessage_fn = promptMessage_wrapper,
                .showHelp_fn = showHelp_wrapper,
                .askText_fn = askText_wrapper,
                .getCommandInput_fn = getCommandInput_wrapper,
                .report_gen_progress_fn = reportGenProgress_wrapper,
                .deinit_fn = deinit_wrapper,
            };
        }
    };
}
