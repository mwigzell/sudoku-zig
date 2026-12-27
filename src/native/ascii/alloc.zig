// Renderer allocation seam: picks the prod/mock branch by reader kind and
// owns the context structs that hold the heap handles behind the Facade vtable.
const std = @import("std");
const ascii_renderer = @import("renderer.zig");
const styler = @import("styler.zig");
const input_source = @import("../../native/input_source.zig");
const facade = @import("../../core/renderer/facade.zig");
const fixture_mod = @import("../../test/support/snapshot_fixture.zig");
const legend = @import("../../core/renderer/legend.zig");
const command = @import("../../core/command.zig");
const config = @import("../../core/config.zig");
const io_session = @import("../../native/io_session.zig");
const puzzle_gen = @import("../../core/puzzle_gen/mod.zig");
const flow_step = @import("../../core/flow/step.zig");
const FrontEnd = @import("../../core/front_end.zig").FrontEnd;

pub const Alloc = struct {
    /// Static factory — resolve the reader branch, allocate styler/renderer/context,
    /// wire the vtable, and return the Facade. Both branches borrow the session's
    /// writer; the session owns and frees its buffer.
    pub fn makeFacade(session: *io_session.IoSession, front_end: FrontEnd) facade.Error!facade.Facade {
        return if (session.reader.isMock()) mockBranch(session, front_end) else prodBranch(session, front_end);
    }
    /// Shared body of both branches: allocate styler, renderer and context,
    /// wire them, and return the facade (the facade's deinit destroys all three).
    fn buildContext(
        S: type,
        Ctx: type,
        session: *io_session.IoSession,
        front_end: FrontEnd,
    ) facade.Error!facade.Facade {
        const alloc = session.alloc;
        const writer = session.writer.writer();
        const styler_ptr = alloc.create(S) catch return facade.Error.System;
        styler_ptr.* = S{};
        const R = ascii_renderer.AsciiRenderer(S);
        const renderer_ptr = alloc.create(R) catch return facade.Error.System;
        renderer_ptr.* = R.init(alloc, writer, styler_ptr, session.reader);
        renderer_ptr.front_end = front_end;

        const ctx_value = Ctx{
            .allocator = alloc,
            .writer = writer,
            .styler = styler_ptr,
            .renderer = renderer_ptr,
        };
        const ctx_ptr = alloc.create(Ctx) catch return facade.Error.System;
        ctx_ptr.* = ctx_value;

        return facade.Make(Ctx).make(ctx_ptr);
    }

    /// Production branch: AnsiStyler.
    fn prodBranch(session: *io_session.IoSession, front_end: FrontEnd) facade.Error!facade.Facade {
        return buildContext(styler.AnsiStyler, ProdFacadeContext, session, front_end);
    }

    /// Mock branch: AnsiStyler — same styling as prod; only I/O is canned.
    fn mockBranch(session: *io_session.IoSession, front_end: FrontEnd) facade.Error!facade.Facade {
        return buildContext(styler.AnsiStyler, ProdFacadeContext, session, front_end);
    }
    /// Plain-styled variant: PlainStyler on the production branch.
    pub fn makePlainFacade(session: *io_session.IoSession, front_end: FrontEnd) facade.Error!facade.Facade {
        return plainBranch(session, front_end);
    }

    /// Plain-style context — structurally the same one the mock branch uses.
    fn plainBranch(session: *io_session.IoSession, front_end: FrontEnd) facade.Error!facade.Facade {
        return buildContext(styler.PlainStyler, MockFacadeContext, session, front_end);
    }
};

fn ctx(S: type) type {
    return struct {
        allocator: std.mem.Allocator,
        writer: *std.Io.Writer, // owned elsewhere (caller/session); not destroyed here
        styler: *S,
        renderer: *ascii_renderer.AsciiRenderer(S),

        pub fn deinit(self: *@This()) void {
            self.renderer.deinit();
            const alloc = self.allocator;
            alloc.destroy(self.styler);
            alloc.destroy(self.renderer);
            alloc.destroy(self);
        }

        /// Pass-through methods for Facade vtable wrappers.
        pub fn render(self: *@This(), snapshot: facade.GameSnapshot) facade.Error!void {
            self.renderer.render(snapshot) catch return facade.Error.System;
        }

        pub fn showLegend(self: *@This(), commands: legend.Legend) facade.Error!void {
            self.renderer.showLegend(commands) catch return facade.Error.System;
        }

        /// Forward prompts from the facade to the concrete renderer.
        pub fn promptMessage(self: *@This(), prompt: flow_step.PromptMessage) facade.Error!usize {
            return self.renderer.promptMessage(prompt);
        }

        /// Forward Help from the facade to the concrete renderer.
        pub fn showHelp(self: *@This(), focus: ?[]const u8) facade.Error!void {
            return self.renderer.showHelp(focus);
        }

        /// Forward text questions from the facade to the concrete renderer.
        pub fn askText(self: *@This(), prompt: []const u8) facade.Error!?[]const u8 {
            return self.renderer.askText(prompt);
        }

        pub fn getCommandInput(
            self: *@This(),
            names: []const []const u8,
            cfg: config.Config,
        ) facade.Error!command.ParseCommandResult {
            return self.renderer.getCommandInput(names, cfg);
        }

        pub fn reportGenProgress(self: *@This(), event: puzzle_gen.GenProgressEvent) facade.Error!void {
            return self.renderer.reportGenProgress(event);
        }
    };
}

/// Holds allocator, writer, styler and renderer pointers for production mode.
pub const ProdFacadeContext = ctx(styler.AnsiStyler);

/// Holds allocator, writer, styler and renderer pointers for mock/test mode.
pub const MockFacadeContext = ctx(styler.PlainStyler);

// ────────────────────── co-located tests ──────────────────────
test "Prod/MockFacadeContext deinit releases child pointers without leak" {
    const alloc = std.testing.allocator;

    // --- Prod context ---
    const file_writer_ptr = alloc.create(std.Io.File.Writer) catch unreachable;
    file_writer_ptr.* = std.Io.File.stdout().writer(std.testing.io, &.{});

    const styler_ptr = alloc.create(styler.AnsiStyler) catch unreachable;
    styler_ptr.* = styler.AnsiStyler{};

    const AnsiR = ascii_renderer.AsciiRenderer(styler.AnsiStyler);
    const renderer_ptr = alloc.create(AnsiR) catch unreachable;
    renderer_ptr.* = AnsiR.init(
        alloc,
        &file_writer_ptr.interface,
        styler_ptr,
        .{ .stdin = input_source.StdinSource.initStdin(alloc, std.testing.io) },
    );

    const prod_ctx = alloc.create(ProdFacadeContext) catch unreachable;
    prod_ctx.* = ProdFacadeContext{
        .allocator = alloc,
        .writer = &file_writer_ptr.interface,
        .styler = styler_ptr,
        .renderer = renderer_ptr,
    };
    prod_ctx.deinit();
    alloc.destroy(file_writer_ptr); // caller-owned now, not deinit's job

    // --- Mock context ---
    var aw = std.Io.Writer.Allocating.init(alloc); // test-owned now; context only borrows
    defer aw.deinit();

    const plain_styler_ptr = alloc.create(styler.PlainStyler) catch unreachable;
    plain_styler_ptr.* = styler.PlainStyler{};

    const PlainR = ascii_renderer.AsciiRenderer(styler.PlainStyler);
    const plain_renderer_ptr = alloc.create(PlainR) catch unreachable;
    plain_renderer_ptr.* = PlainR.init(
        alloc,
        &aw.writer,
        plain_styler_ptr,
        .{ .stdin = input_source.StdinSource.initStdin(alloc, std.testing.io) },
    );
    const mock_ctx = alloc.create(MockFacadeContext) catch unreachable;
    mock_ctx.* = MockFacadeContext{
        .allocator = alloc,
        .writer = &aw.writer,
        .styler = plain_styler_ptr,
        .renderer = plain_renderer_ptr,
    };
    mock_ctx.deinit();
}

test "Alloc.makeFacade returns Facade" {
    const alloc = std.testing.allocator;
    const responses = [_][]const u8{};
    const source: input_source.ReaderSource = .{
        .mock = input_source.MockSource.init(alloc, &responses),
    };

    var session = io_session.IoSession{
        .reader = source,
        .writer = .{ .mock = std.Io.Writer.Allocating.init(alloc) },
        .alloc = alloc,
    };
    defer session.deinit();
    var facade_result = Alloc.makeFacade(&session, .ansi) catch return error.Test;
    facade_result.deinit();
}
test "integrated e2e - prodBranch renders real grid into in-memory writer" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;

    // A non-mock source routes to prodBranch; .mock writer tag keeps
    // content observable without touching real stdout.
    var session = io_session.IoSession{
        .reader = .{ .stdin = input_source.StdinSource.initStdin(alloc, io) },
        .writer = .{ .mock = std.Io.Writer.Allocating.init(alloc) },
        .alloc = alloc,
    };
    defer session.deinit();
    var fac = try Alloc.makeFacade(&session, .ansi);
    defer fac.deinit();

    var fx = try fixture_mod.Fixture.init(config.Config.default());
    defer fx.deinit();
    try fac.render(fx.snapshot());

    const contents = std.Io.Writer.buffered(&session.writer.mock.writer);
    try std.testing.expect(std.mem.indexOf(u8, contents, "A    B    C  │  D    E    F  │  G    H    I") != null);
    try std.testing.expect(std.mem.indexOf(u8, contents, "┴") != null);
}

test "integrated e2e - prodBranch showLegend writes into session writer buffer" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;

    // Non-mock reader routes to prodBranch; showLegend is the one prod
    // method with no input side, so the .mock writer tag makes its output
    // observable without touching real stdout. (promptMessage/getCommandInput
    // read via StdinSource — untestable on the prod context by design.)
    var session = io_session.IoSession{
        .reader = .{ .stdin = input_source.StdinSource.initStdin(alloc, io) },
        .writer = .{ .mock = std.Io.Writer.Allocating.init(alloc) },
        .alloc = alloc,
    };
    defer session.deinit();
    var fac = try Alloc.makeFacade(&session, .ansi);
    defer fac.deinit();

    const commands = legend.Legend{
        .fill = true,
        .clear = true,
        .quit = true,
        .undo = false,
        .redo = false,
        .menu = true,
        .save = false,
        .open = false,
        .new = false,
        .save_as = false,
    };
    try fac.showLegend(commands);

    const contents = std.Io.Writer.buffered(&session.writer.mock.writer);
    try std.testing.expect(std.mem.indexOf(u8, contents, "Command: (F)ill") != null);
    try std.testing.expect(std.mem.indexOf(u8, contents, "(C)lear") != null);
    try std.testing.expect(std.mem.indexOf(u8, contents, "(Q)uit") != null);
    try std.testing.expect(std.mem.indexOf(u8, contents, "(M)enu") != null);
    // Disabled flags must not surface — Legend drives the seam, not the renderer.
    try std.testing.expect(std.mem.indexOf(u8, contents, "(U)ndo") == null);
    try std.testing.expect(std.mem.indexOf(u8, contents, "(S)ave") == null);
}
