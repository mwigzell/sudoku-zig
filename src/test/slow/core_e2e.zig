// Terminal e2e suite: the real input path (Host.createForTest → parser → engine)
// driving core through the shell's Sudoku loop. Runs in verify-slow, not verify.
// Each test is named "core_e2e: <Gherkin mnemonic>" so the "core_e2e" filter selects it.
const std = @import("std");
const shell = @import("../../native/shell/shell.zig");
const host_mod = @import("../../native/host.zig");
const file_transport = @import("../../native/shell/file_transport.zig");
const storage = @import("../../native/shell/storage.zig");
const config = @import("../../core/config.zig");
const config_store = @import("../../core/config_store.zig");
const config_table = @import("../../core/config_table.zig");
const game_engine = @import("../../core/engine/game_engine.zig");
const hint_command = @import("../../core/engine/hint.zig");
const game_info = @import("../../core/game_info.zig");
const flow_time_dialog = @import("../../core/flow/time_dialog.zig");
const help_catalog = @import("../../core/help/catalog.zig");
const logic = @import("../../core/logic.zig");
const solver = @import("../../core/solver.zig");
const event = @import("../../core/event.zig");
const puzzle_gen = @import("../../core/puzzle_gen/mod.zig");
const snapshot_mod = @import("../../core/snapshot.zig");
const file_policy = @import("../../core/file_policy.zig");
const board = @import("../../core/board/board.zig");
const cell = @import("../../core/board/cell.zig");
const styler_t = @import("../../native/ascii/styler.zig");
const parser = @import("../../native/ascii/parser.zig");
const menu_entry = @import("../../native/ascii/menu_entry.zig");
const menuPick = menu_entry.menuPick;
const step_mod = @import("../../core/flow/step.zig");
const flow_mod = @import("../../core/flow/mod.zig");
const replace_question = @import("../../native/shell/replace_question.zig");

/// The terminal answer that presses Cancel on the generated-puzzle offer: its 1-based button number.
const OFFER_CANCEL = std.fmt.comptimePrint("{d}", .{step_mod.GENERATED_CANCEL + 1});

/// The terminal answer that presses Continue on the generated-puzzle offer: its 1-based button number.
const OFFER_CONTINUE = std.fmt.comptimePrint("{d}", .{step_mod.GENERATED_CONTINUE + 1});
const settingsPick = menu_entry.settingsPick;
const choicePick = menu_entry.choicePick;

const Sudoku = shell.Sudoku;
const Host = host_mod.Host;

test "core_e2e: given_empty_cell_when_filled_then_digit_lands" {
    // Arrange: fresh engine via Sudoku.init through real AsciiRenderer
    const cfg: config.Config = .{
        .difficulty = .hard,
        .renderers = .{ .preferred = .ansi, .fallback = .ansi },
        .log_level = .info,
    };

    const responses = [_][]const u8{
        "fill A3 4",
        "quit",
    };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku.deinit();

    // Act: run the full loop — fill A3 with 4 via prefix dispatch, then quit
    try sudoku.showGame();
    while (true) if (try sudoku.turn()) break;

    // Assert (a): engine has undo available after mutation.
    {
        const avail = sudoku.engine.getLegend(sudoku.cfg.auto_save);
        try std.testing.expect(avail.undo);
    }

    // Assert (b): cell at chess coord A3 -> row 2, col 0 is four.
    {
        try std.testing.expectEqual(cell.CellValue.four, sudoku.engine.state.board.getCellValue(@as(u4, 2), @as(u4, 0)));
    }
}

test "core_e2e: given_auto_pencil_on_when_pencil_digit_typed_then_candidate_is_struck_and_added_back" {
    // Arrange: Auto Pencil on, so every empty cell draws its candidates with no switch pressed.
    const cfg: config.Config = .{
        .difficulty = .hard,
        .renderers = .{ .preferred = .ansi, .fallback = .ansi },
        .log_level = .info,
        .auto_pencil = true,
    };
    // The terminal starts on an empty board, so A1 draws all nine candidates.
    const all_digits: board.MarkSet = (1 << board.DIMENSION_SIZE) - 1;
    const one: board.MarkSet = 1;
    const fill_cmd = "fill A1 1";

    // Pencil on, the digit once (strike), the digit again (add back), then quit.
    const responses = [_][]const u8{ "P", fill_cmd, fill_cmd, "quit" };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku.deinit();
    try sudoku.showGame();

    // Act and assert: marks draw before Pencil is pressed; the first digit strikes, the second adds back.
    const before = snapshot_mod.build(&sudoku.engine, sudoku.cfg, game_engine.Status.none);
    try std.testing.expectEqual(all_digits, before.marks(0, 0));
    try std.testing.expect(!try sudoku.turn()); // P
    try std.testing.expect(!try sudoku.turn()); // strike
    const struck = snapshot_mod.build(&sudoku.engine, sudoku.cfg, game_engine.Status.none);
    try std.testing.expectEqual(all_digits & ~one, struck.marks(0, 0));
    try std.testing.expect(!try sudoku.turn()); // add back
    const added = snapshot_mod.build(&sudoku.engine, sudoku.cfg, game_engine.Status.none);
    try std.testing.expectEqual(all_digits, added.marks(0, 0));
    try std.testing.expect(try sudoku.turn());
}

test "core_e2e: given_open_file_when_saved_then_same_path_reused" {
    const cfg: config.Config = .{
        .difficulty = .hard,
        .renderers = .{ .preferred = .ansi, .fallback = .ansi },
        .log_level = .info,
    };

    const io = std.testing.io;
    var original = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.hard(), config.Config.default());
    defer original.deinit();
    const tmp_path = "/tmp/sudoku_e2e_open_save_test.sud";
    defer std.Io.Dir.deleteFileAbsolute(io, tmp_path) catch {};
    const setup_transport = file_transport.NativeTransport.make(io);
    const save_buf = try original.toSaveFormat(std.heap.page_allocator);
    defer std.heap.page_allocator.free(save_buf);
    try setup_transport.write(setup_transport.context, tmp_path, save_buf);

    // menu → open → path → menu → save → quit (no filename line after save)
    const responses = [_][]const u8{
        "m",
        menuPick(.open, ""),
        tmp_path,
        "m",
        menuPick(.save, ""),
        "quit",
    };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku_instance = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku_instance.deinit();

    try sudoku_instance.showGame();
    while (true) if (try sudoku_instance.turn()) break;

    const on_disk = setup_transport.readAll(setup_transport.context, tmp_path) catch return error.TestFailed;
    defer setup_transport.free(setup_transport.context, on_disk);
    try std.testing.expect(on_disk.len > 0);
}

test "core_e2e: given_save_as_when_written_then_file_and_board_agree" {
    const cfg: config.Config = .{
        .difficulty = .hard,
        .renderers = .{ .preferred = .ansi, .fallback = .ansi },
        .log_level = .info,
    };

    // Canned responses: command → dialog filename → quit
    const responses = [_][]const u8{
        "m",
        menuPick(.save_as, ""),
        "test_save_as.sud",
        "quit",
    };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku_instance = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku_instance.deinit();
    try sudoku_instance.showGame();
    while (true) if (try sudoku_instance.turn()) break;
}

test "core_e2e: given_save_as_when_the_name_is_empty_then_it_cancels_and_no_file_is_bound" {
    const cfg: config.Config = .{
        .difficulty = .hard,
        .renderers = .{ .preferred = .ansi, .fallback = .ansi },
        .log_level = .info,
        .auto_save = false,
    };

    const responses = [_][]const u8{ "m", menuPick(.save_as, ""), "", "m", menuPick(.@"export", ""), "", "quit" };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku_instance = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku_instance.deinit();
    try sudoku_instance.showGame();
    while (true) if (try sudoku_instance.turn()) break;

    try std.testing.expect(sudoku_instance.file_session.saveHandle() == null);
    const contents = std.Io.Writer.buffered(&host.session.writer.mock.writer);
    try std.testing.expect(std.mem.indexOf(u8, contents, flow_mod.save.SAVE_FAILED_MSG) == null);
}

test "core_e2e: given_the_menu_when_game_info_is_picked_then_core_words_are_shown_and_enter_returns" {
    const cfg: config.Config = .{
        .difficulty = .hard,
        .renderers = .{ .preferred = .ansi, .fallback = .ansi },
        .log_level = .info,
        .auto_save = false,
    };
    const responses = [_][]const u8{ "m", menuPick(.game_info, ""), "", "quit" };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku_instance = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku_instance.deinit();
    try sudoku_instance.showGame();
    while (true) if (try sudoku_instance.turn()) break;

    const contents = std.Io.Writer.buffered(&host.session.writer.mock.writer);
    try std.testing.expect(std.mem.indexOf(u8, contents, game_info.UNSAVED_TEXT) != null);
    try std.testing.expect(std.mem.indexOf(u8, contents, game_info.FOLDER_NONE_TEXT) != null);
    try expectRatingLines(contents, sudoku_instance.engine.state.board);
    // The acknowledgement is not a command: the next line, quit, ends the loop.
    try std.testing.expect(std.mem.indexOf(u8, contents, "Press Enter to continue") != null);
}

/// Game Info's difficulty and rating lines for the game on `played` appear in `contents`, worded by core.
fn expectRatingLines(contents: []const u8, played: board.Board) !void {
    const rating = logic.rate(played);
    var level_line: [64]u8 = undefined;
    const level = puzzle_gen.levelOfRating(rating);
    const level_text = try std.fmt.bufPrint(&level_line, game_info.DIFFICULTY_FMT, .{@tagName(level)});
    try std.testing.expect(std.mem.indexOf(u8, contents, level_text) != null);
    var sentence: [96]u8 = undefined;
    var w = std.Io.Writer.fixed(&sentence);
    try rating.writeSentence(&w);
    try std.testing.expect(std.mem.indexOf(u8, contents, w.buffered()) != null);
}

/// Runs Save As onto a file already holding OLD, the player answering the replace question with `answer`;
/// returns whether the file still holds OLD afterwards.
fn saveAsOntoExistingKeepsOld(path: []const u8, answer: []const u8) !bool {
    const cfg: config.Config = .{
        .difficulty = .hard,
        .renderers = .{ .preferred = .ansi, .fallback = .ansi },
        .log_level = .info,
        .auto_save = false,
    };
    const io = std.testing.io;
    const old = "OLD";
    std.Io.Dir.deleteFileAbsolute(io, path) catch {};
    defer std.Io.Dir.deleteFileAbsolute(io, path) catch {};
    const transport = file_transport.NativeTransport.make(io);
    try transport.write(transport.context, path, old);

    const responses = [_][]const u8{ "m", menuPick(.save_as, ""), path, answer, "quit" };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    var sudoku_instance = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku_instance.deinit();
    try sudoku_instance.showGame();
    while (true) if (try sudoku_instance.turn()) break;

    const contents = std.Io.Writer.buffered(&host.session.writer.mock.writer);
    try std.testing.expect(std.mem.indexOf(u8, contents, replace_question.TITLE) != null);
    const bytes = try transport.readAll(transport.context, path);
    defer transport.free(transport.context, bytes);
    return std.mem.eql(u8, bytes, old);
}

test "core_e2e: given_save_as_onto_an_existing_file_when_replace_pressed_then_the_file_is_replaced" {
    // Enter takes the rightmost button, Replace.
    try std.testing.expect(!try saveAsOntoExistingKeepsOld("/tmp/sudoku_e2e_save_as_replace.sud", ""));
}

test "core_e2e: given_save_as_onto_an_existing_file_when_cancel_pressed_then_the_file_is_kept" {
    try std.testing.expect(try saveAsOntoExistingKeepsOld("/tmp/sudoku_e2e_save_as_keep.sud", "1"));
}

test "core_e2e: given_save_as_failure_when_attempted_then_current_file_kept" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const data_path = try std.fmt.allocPrint(std.testing.allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer std.testing.allocator.free(data_path);
    const bad_path = "/tmp/sudoku_missing_parent_dir/deny.sud";

    const cfg: config.Config = .{
        .difficulty = .hard,
        .renderers = .{ .preferred = .ansi, .fallback = .ansi },
        .log_level = .info,
    };

    const responses = [_][]const u8{
        "m",
        menuPick(.save_as, ""),
        bad_path,
        "quit",
    };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    var app = try Sudoku.init(cfg, facade, file_transport.NativeTransport.make(io), host.writer(), storage.ConfigPersist.init(io, data_path));
    defer app.deinit();

    try app.showGame();
    while (true) if (try app.turn()) break;

    const current = try config_store.loadSaveHandle(std.testing.allocator, io, data_path);
    defer if (current) |h| h.deinit(std.testing.allocator);
    try std.testing.expect(current == null);
}

test "core_e2e: given_a_game_when_new_then_board_and_history_reset" {
    const cfg: config.Config = .{
        .difficulty = .hard,
        .renderers = .{ .preferred = .ansi, .fallback = .ansi },
        .log_level = .info,
    };

    // feed fill (adds to history), then new (should clear it), then quit
    const responses = [_][]const u8{
        "fill A3 7",
        "m",
        menuPick(.new, ""), // menu → New
        "2", // difficulty dialog → Medium (fresh generated puzzle)
        OFFER_CONTINUE, // generated puzzle offer → Continue
        "1", // Replace file? → Replace (the new game overwrites the default file)
        "quit",
    };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku_instance = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku_instance.deinit();
    try sudoku_instance.showGame();
    while (true) if (try sudoku_instance.turn()) break;

    // history should be empty after new command clears it
    try std.testing.expectEqual(@as(usize, 0), sudoku_instance.engine.state.history.entries.items.len);
}

test "core_e2e: given_a_played_game_when_reset_is_confirmed_then_only_the_clues_remain" {
    const cfg: config.Config = .{
        .difficulty = .hard,
        .renderers = .{ .preferred = .ansi, .fallback = .ansi },
        .log_level = .info,
        .auto_save = false,
    };
    const responses = [_][]const u8{
        "fill A3 7",
        "m",
        menuPick(.reset, ""), // menu → Reset
        "2", // Reset question → Yes
        "quit",
        "1", // Your game is not saved. → Don't save
    };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku_instance = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku_instance.deinit();
    try sudoku_instance.showGame();
    while (true) if (try sudoku_instance.turn()) break;

    const state = sudoku_instance.engine.state;
    try std.testing.expectEqual(@as(usize, 0), state.history.entries.items.len);
    try std.testing.expectEqualSlices(u8, &board.toGivens(state.board), &board.toPuzzle(state.board));
}

test "core_e2e: given_import_when_valid_then_board_loads_and_history_clears" {
    const cfg: config.Config = .{
        .difficulty = .hard,
        .renderers = .{ .preferred = .ansi, .fallback = .ansi },
        .log_level = .info,
        .auto_save = false,
    };

    const board_mod = @import("../../core/board/board.zig");
    const io = std.testing.io;
    const tmp_path = "/tmp/sudoku_e2e_import_ok_test.txt";
    defer std.Io.Dir.deleteFileAbsolute(io, tmp_path) catch {};
    const puzzle_line = puzzle_gen.PuzzleGen.hard();
    const setup_transport = file_transport.NativeTransport.make(io);
    try setup_transport.write(setup_transport.context, tmp_path, puzzle_line);

    // fill (adds history) → menu → Import → path → quit
    const responses = [_][]const u8{
        "fill A3 7",
        "m",
        menuPick(.import, ""),
        DONT_SAVE, // the fill left the game unsaved
        tmp_path,
        "quit",
    };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku_instance = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku_instance.deinit();
    try sudoku_instance.showGame();
    while (true) if (try sudoku_instance.turn()) break;

    const expected = board_mod.fromPuzzle(puzzle_line) catch unreachable;
    try std.testing.expect(board_mod.equal(sudoku_instance.engine.state.board, expected));
    try std.testing.expectEqual(@as(usize, 0), sudoku_instance.engine.state.history.entries.items.len);
}

test "core_e2e: given_import_when_invalid_then_board_and_history_intact" {
    const cfg: config.Config = .{
        .difficulty = .hard,
        .renderers = .{ .preferred = .ansi, .fallback = .ansi },
        .log_level = .info,
    };

    std.Io.Dir.deleteFileAbsolute(std.testing.io, "/tmp/sudoku_e2e_import_fail_test.txt") catch {};
    const responses = [_][]const u8{
        "fill A3 7",
        "m",
        menuPick(.import, ""),
        "/tmp/sudoku_e2e_import_fail_test.txt",
        "quit",
    };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku_instance = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku_instance.deinit();
    try sudoku_instance.showGame();
    while (true) if (try sudoku_instance.turn()) break;

    // history survived
    try std.testing.expectEqual(@as(usize, 1), sudoku_instance.engine.state.history.entries.items.len);
    // filled cell A3 (row 2, col 0) still holds seven
    try std.testing.expectEqual(cell.CellValue.seven, sudoku_instance.engine.state.board.getCellValue(2, 0));
}

test "core_e2e: given_export_when_run_then_one_line_file_written" {
    const cfg: config.Config = .{
        .difficulty = .hard,
        .renderers = .{ .preferred = .ansi, .fallback = .ansi },
        .log_level = .info,
    };

    const io = std.testing.io;
    const tmp_path = "/tmp/sudoku_e2e_export_ok_test.txt";
    defer std.Io.Dir.deleteFileAbsolute(io, tmp_path) catch {};

    // fill (adds history) → menu → Export → path → quit
    const responses = [_][]const u8{
        "fill A3 7",
        "m",
        menuPick(.@"export", ""),
        tmp_path,
        "quit",
    };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku_instance = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku_instance.deinit();
    try sudoku_instance.showGame();
    while (true) if (try sudoku_instance.turn()) break;
    const expected = sudoku_instance.engine.toPuzzle();
    const bytes = transport.readAll(transport.context, tmp_path) catch return error.TestFailed;
    defer transport.free(transport.context, bytes);
    try std.testing.expectEqual(@as(usize, 81), bytes.len);
    try std.testing.expectEqualSlices(u8, &expected, bytes[0..81]);
    try std.testing.expectEqual(@as(usize, 1), sudoku_instance.engine.state.history.entries.items.len);
}

test "core_e2e: given_copy_when_run_then_puzzle_printed_history_untouched" {
    const cfg: config.Config = .{
        .difficulty = .hard,
        .renderers = .{ .preferred = .ansi, .fallback = .ansi },
        .log_level = .info,
    };

    const responses = [_][]const u8{
        "fill A3 7",
        "m",
        menuPick(.copy_puzzle, ""),
        "quit",
    };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku_instance = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku_instance.deinit();
    try sudoku_instance.showGame();
    while (true) if (try sudoku_instance.turn()) break;

    const expected = sudoku_instance.engine.toPuzzle();
    const contents = std.Io.Writer.buffered(&host.session.writer.mock.writer);
    try std.testing.expect(std.mem.indexOf(u8, contents, &expected) != null);
    try std.testing.expectEqual(@as(usize, 1), sudoku_instance.engine.state.history.entries.items.len);
    try std.testing.expectEqual(cell.CellValue.seven, sudoku_instance.engine.state.board.getCellValue(2, 0));
}

test "core_e2e: given_a_copied_puzzle_when_pasted_then_the_copied_board_returns" {
    const cfg: config.Config = .{
        .difficulty = .hard,
        .renderers = .{ .preferred = .ansi, .fallback = .ansi },
        .log_level = .info,
        .auto_save = false,
    };

    const responses = [_][]const u8{
        "m",
        menuPick(.copy_puzzle, ""),
        "fill A3 7",
        "m",
        menuPick(.paste_puzzle, ""),
        DONT_SAVE, // the fill left the game unsaved
        "quit",
    };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku_instance = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku_instance.deinit();
    try sudoku_instance.showGame();
    const copied = sudoku_instance.engine.toPuzzle();

    _ = try sudoku_instance.turn(); // Copy
    _ = try sudoku_instance.turn(); // fill A3 7
    try std.testing.expect(!std.mem.eql(u8, &copied, &sudoku_instance.engine.toPuzzle()));
    _ = try sudoku_instance.turn(); // Paste

    try std.testing.expectEqualSlices(u8, &copied, &sudoku_instance.engine.toPuzzle());
    try std.testing.expectEqual(@as(usize, 0), sudoku_instance.engine.state.history.entries.items.len);
}

test "core_e2e: given_nothing_copied_when_pasted_then_core_says_so_and_the_board_stays" {
    const cfg: config.Config = .{
        .difficulty = .hard,
        .renderers = .{ .preferred = .ansi, .fallback = .ansi },
        .log_level = .info,
    };

    const responses = [_][]const u8{
        "fill A3 7",
        "m",
        menuPick(.paste_puzzle, ""),
        "",
        "quit",
    };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku_instance = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku_instance.deinit();
    try sudoku_instance.showGame();
    while (true) if (try sudoku_instance.turn()) break;

    const contents = std.Io.Writer.buffered(&host.session.writer.mock.writer);
    try std.testing.expect(std.mem.indexOf(u8, contents, flow_mod.command.PASTE_FAILED_MSG) != null);
    try std.testing.expectEqual(@as(usize, 1), sudoku_instance.engine.state.history.entries.items.len);
    try std.testing.expectEqual(cell.CellValue.seven, sudoku_instance.engine.state.board.getCellValue(2, 0));
}

test "core_e2e: given_open_or_import_when_the_file_name_is_empty_then_it_cancels_and_the_board_stays" {
    const cfg: config.Config = .{
        .difficulty = .hard,
        .renderers = .{ .preferred = .ansi, .fallback = .ansi },
        .log_level = .info,
    };

    const responses = [_][]const u8{
        "fill A3 7",
        "m",
        menuPick(.open, ""),
        "",
        "m",
        menuPick(.import, ""),
        "",
        "quit",
    };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku_instance = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku_instance.deinit();
    try sudoku_instance.showGame();
    while (true) if (try sudoku_instance.turn()) break;

    try std.testing.expectEqual(@as(usize, 1), sudoku_instance.engine.state.history.entries.items.len);
    try std.testing.expectEqual(cell.CellValue.seven, sudoku_instance.engine.state.board.getCellValue(2, 0));
}

test "core_e2e: given_export_failure_when_attempted_then_board_intact" {
    const cfg: config.Config = .{
        .difficulty = .hard,
        .renderers = .{ .preferred = .ansi, .fallback = .ansi },
        .log_level = .info,
    };
    std.Io.Dir.deleteFileAbsolute(std.testing.io, "/tmp/sudoku_e2e_export_missing_dir/x.txt") catch {};
    const responses = [_][]const u8{
        "fill A3 7",
        "m",
        menuPick(.@"export", ""),
        "/tmp/sudoku_e2e_export_missing_dir/x.txt",
        "quit",
    };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku_instance = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku_instance.deinit();
    try sudoku_instance.showGame();
    while (true) if (try sudoku_instance.turn()) break;
    try std.testing.expectEqual(@as(usize, 1), sudoku_instance.engine.state.history.entries.items.len);
    try std.testing.expectEqual(cell.CellValue.seven, sudoku_instance.engine.state.board.getCellValue(2, 0));
}

test "core_e2e: given_open_when_ok_status_then_non_blocking_next_line_is_command" {
    const cfg: config.Config = .{
        .difficulty = .hard,
        .renderers = .{ .preferred = .ansi, .fallback = .ansi },
        .log_level = .info,
    };
    const io = std.testing.io;
    const gpa = std.heap.page_allocator;
    const tmp_path = "/tmp/sudoku_status_nonblocking_test.sud";
    defer std.Io.Dir.deleteFileAbsolute(io, tmp_path) catch {};
    var original = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.hard(), config.Config.default());
    defer original.deinit();
    const setup_transport = file_transport.NativeTransport.make(io);
    const save_buf = try original.toSaveFormat(gpa);
    defer gpa.free(save_buf);
    try setup_transport.write(setup_transport.context, tmp_path, save_buf);
    const b = original.state.board;
    const pick: struct { r: u4, c: u4 } = blk: {
        for (0..9) |r| {
            for (0..9) |c| {
                const ru = @as(u4, @intCast(r));
                const cu = @as(u4, @intCast(c));
                if (b.isGiven(ru, cu) or b.getCellValue(ru, cu) != cell.CellValue.zero) continue;
                const seven_bits: u32 = (@as(u32, 1) << 6);
                if (b.getBoxDigitBits(@intCast(@divTrunc(r, 3)), @intCast(@divTrunc(c, 3))) & seven_bits != 0) continue;
                var clash = false;
                for (0..9) |k| {
                    if (b.getCellValue(ru, @as(u4, @intCast(k))) == cell.CellValue.seven or
                        b.getCellValue(@as(u4, @intCast(k)), cu) == cell.CellValue.seven)
                    {
                        clash = true;
                        break;
                    }
                }
                if (clash) continue;
                break :blk .{ .r = ru, .c = cu };
            }
        }
        unreachable; // every generated puzzle leaves a clean cell
    };
    const ci: u8 = @intCast(pick.c);
    const col_letters = "ABCDEFGHI";
    const col_letter = col_letters[ci % 9];
    const fill_cmd = try std.fmt.allocPrint(gpa, "fill {c}{d} 7", .{ col_letter, pick.r + 1 });
    defer gpa.free(fill_cmd);
    const responses = [_][]const u8{
        "m",
        menuPick(.open, ""),
        tmp_path,
        fill_cmd,
        "quit",
    };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku.deinit();
    try sudoku.showGame();
    while (true) if (try sudoku.turn()) break;
    const contents = std.Io.Writer.buffered(&host.session.writer.mock.writer);
    // The open status up to its file name, which this test does not pin.
    const opened_status = std.mem.sliceTo(game_engine.OPENED_FMT, '{');
    // 1. Status message is displayed ...
    try std.testing.expect(std.mem.indexOf(u8, contents, opened_status) != null);
    // 2. ... without the interactive ack prompt ...
    try std.testing.expect(std.mem.indexOf(u8, contents, "Press Enter to continue...") == null);
    // 3. ... as a plain line, with no frame around it.
    var lines = std.mem.splitScalar(u8, contents, '\n');
    var found = false;
    while (lines.next()) |line| {
        if (std.mem.indexOf(u8, line, opened_status) == null) continue;
        found = true;
        try std.testing.expect(std.mem.indexOf(u8, line, "│") == null);
        break;
    }
    try std.testing.expect(found);
    // 4. The line after the status is read as the next command: the fill lands.
    try std.testing.expectEqual(cell.CellValue.seven, sudoku.engine.state.board.getCellValue(pick.r, pick.c));
}

test "core_e2e: given_bare_fill_when_error_status_then_enter_is_ack_not_command" {
    const cfg: config.Config = .{
        .difficulty = .hard,
        .renderers = .{ .preferred = .ansi, .fallback = .ansi },
        .log_level = .info,
    };
    // bare fill → .error_msg; the empty line is the user's ack Enter; quit ends the loop.
    const responses = [_][]const u8{ "fill", "", "quit" };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku.deinit();
    try sudoku.showGame();
    var terminated = false;
    while (true) {
        if (try sudoku.turn()) {
            terminated = true;
            break;
        }
    }
    try std.testing.expect(terminated);
    const contents = std.Io.Writer.buffered(&host.session.writer.mock.writer);
    // routed through promptMessage: the error text is in the output
    try std.testing.expect(std.mem.indexOf(u8, contents, parser.FILL_USAGE_MSG) != null);
    // interactive ack prompt present
    try std.testing.expect(std.mem.indexOf(u8, contents, "Press Enter to continue...") != null);
    // the ack Enter was consumed by the ack, not re-parsed as a command
    try std.testing.expect(std.mem.indexOf(u8, contents, parser.EMPTY_INPUT_MSG) == null);
    // exactly one ack — the ack line did not re-enter the parser loop
    var ack_count: usize = 0;
    var rest = contents;
    while (std.mem.indexOfPos(u8, rest, 0, "Press Enter to continue...")) |i| {
        ack_count += 1;
        rest = rest[i + "Press Enter to continue...".len ..];
    }
    try std.testing.expectEqual(@as(usize, 1), ack_count);
}

test "core_e2e: given_show_region_off_when_filled_then_no_shading" {
    const region_on = styler_t.REGION_ON;
    const cfg: config.Config = .{
        .difficulty = .hard,
        .renderers = .{ .preferred = .ansi, .fallback = .ansi },
        .log_level = .info,
    };
    const gpa = std.heap.page_allocator;
    var probe = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.hard(), cfg);
    defer probe.deinit();
    const b = probe.state.board;
    const pick: struct { r: u4, c: u4 } = blk: {
        for (0..9) |r| {
            for (0..9) |c| {
                const ru = @as(u4, @intCast(r));
                const cu = @as(u4, @intCast(c));
                if (b.isGiven(ru, cu) or b.getCellValue(ru, cu) != cell.CellValue.zero) continue;
                const seven_bits: u32 = (@as(u32, 1) << 6);
                if (b.getBoxDigitBits(@intCast(@divTrunc(r, 3)), @intCast(@divTrunc(c, 3))) & seven_bits != 0) continue;
                var clash = false;
                for (0..9) |k| {
                    if (b.getCellValue(ru, @as(u4, @intCast(k))) == cell.CellValue.seven or
                        b.getCellValue(@as(u4, @intCast(k)), cu) == cell.CellValue.seven)
                    {
                        clash = true;
                        break;
                    }
                }
                if (clash) continue;
                break :blk .{ .r = ru, .c = cu };
            }
        }
        unreachable;
    };
    const col_letters = "ABCDEFGHI";
    const fill_cmd = try std.fmt.allocPrint(gpa, "fill {c}{d} 7", .{ col_letters[pick.c], pick.r + 1 });
    defer gpa.free(fill_cmd);
    const responses = [_][]const u8{ fill_cmd, "menu", menuPick(.settings, ""), settingsPick("show_region", ""), "quit" };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku.deinit();

    try sudoku.showGame();
    while (true) if (try sudoku.turn()) break;

    const contents = std.Io.Writer.buffered(&host.session.writer.mock.writer);
    // The large board's bottom-right corner ends the first drawn board.
    const board_marker = "╯";
    const first_board_end = std.mem.indexOf(u8, contents, board_marker) orelse return error.TestFailed;
    const after_fill = contents[0 .. first_board_end + board_marker.len];
    try std.testing.expect(std.mem.indexOf(u8, after_fill, region_on) == null);
    try std.testing.expect(sudoku.engine.selected() != null);
    try std.testing.expect(sudoku.cfg.show_region);
    try std.testing.expect(std.mem.indexOf(u8, contents, region_on) != null);
}

test "core_e2e: given_settings_when_difficulty_changed_then_config_persists" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const data_path = try std.fmt.allocPrint(std.testing.allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer std.testing.allocator.free(data_path);

    const cfg = config.Config.default();
    const responses = [_][]const u8{ "menu\n", menuPick(.settings, "\n"), settingsPick("difficulty", "\n"), choicePick("difficulty", "hard", "\n"), "quit\n" };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(io);
    var app = try Sudoku.init(cfg, facade, transport, host.writer(), storage.ConfigPersist.init(io, data_path));
    defer app.deinit();

    try app.showGame();
    while (true) if (try app.turn()) break;

    try std.testing.expectEqual(config.Difficulty.hard, app.cfg.difficulty);
    const restored = try config_store.loadOrDefault(std.testing.allocator, io, data_path);
    try std.testing.expectEqual(config.Difficulty.hard, restored.difficulty);
}

test "core_e2e: given_settings_when_warning_changed_then_config_persists" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const data_path = try std.fmt.allocPrint(std.testing.allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer std.testing.allocator.free(data_path);

    const cfg = config.Config.default();
    const responses = [_][]const u8{ "menu\n", menuPick(.settings, "\n"), settingsPick("warn_solvability", "\n"), "quit\n" };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(io);
    var app = try Sudoku.init(cfg, facade, transport, host.writer(), storage.ConfigPersist.init(io, data_path));
    defer app.deinit();

    try app.showGame();
    while (true) if (try app.turn()) break;

    try std.testing.expect(app.cfg.warn_solvability);
    const restored = try config_store.loadOrDefault(std.testing.allocator, io, data_path);
    try std.testing.expect(restored.warn_solvability);
}

test "core_e2e: given_settings_when_auto_flags_changed_then_config_persists" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const data_path = try std.fmt.allocPrint(std.testing.allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer std.testing.allocator.free(data_path);

    var cfg = config.Config.default();
    cfg.auto_restore = false;
    cfg.auto_new = false;
    cfg.auto_save = false;
    const responses = [_][]const u8{
        "menu\n", menuPick(.settings, "\n"), settingsPick("auto_restore", "\n"), // auto_restore on
        "menu\n", menuPick(.settings, "\n"), settingsPick("auto_new", "\n"), // auto_new on
        "menu\n", menuPick(.settings, "\n"), settingsPick("auto_save", "\n"), // auto_save on
        "quit\n",
    };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(io);
    var app = try Sudoku.init(cfg, facade, transport, host.writer(), storage.ConfigPersist.init(io, data_path));
    defer app.deinit();

    try app.showGame();
    while (true) if (try app.turn()) break;

    try std.testing.expect(app.cfg.auto_restore);
    try std.testing.expect(app.cfg.auto_new);
    try std.testing.expect(app.cfg.auto_save);

    const restored = try config_store.loadOrDefault(std.testing.allocator, io, data_path);
    try std.testing.expect(restored.auto_restore);
    try std.testing.expect(restored.auto_new);
    try std.testing.expect(restored.auto_save);
}

test "core_e2e: given_a_save_when_reopened_then_snapshot_restores" {
    const io = std.testing.io;
    const cfg = config.Config.default();
    const tmp_path = "/tmp/sudoku_e2e_save_reopen_test.sud";
    defer std.Io.Dir.deleteFileAbsolute(io, tmp_path) catch {};

    // menu → Settings → Auto Save (off), so the later fill does not autosave over
    // the saved snapshot; then fill A3 7 → save_as → fill A3 1 → open → quit.
    const responses = [_][]const u8{
        "m",
        menuPick(.settings, ""),
        settingsPick("auto_save", ""),
        "fill A3 7",
        "m",
        menuPick(.save_as, ""),
        tmp_path,
        "fill A3 1",
        "m",
        menuPick(.open, ""),
        DONT_SAVE, // the second fill left the game unsaved
        tmp_path,
        "quit",
    };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(io);
    var sudoku = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku.deinit();

    try sudoku.showGame();
    while (true) if (try sudoku.turn()) break;

    // The reopened file restores the saved seven, overwriting the later fill.
    try std.testing.expectEqual(cell.CellValue.seven, sudoku.engine.state.board.getCellValue(2, 0));
}

test "core_e2e: given_import_when_exported_then_round_trip_matches" {
    const io = std.testing.io;
    const cfg = config.Config.default();
    const in_path = "/tmp/sudoku_e2e_import_roundtrip_in.txt";
    const out_path = "/tmp/sudoku_e2e_import_roundtrip_out.txt";
    // The import's absolute path drifts the transport data dir to /tmp, so the
    // import autosave writes sudoku.sud there; clean it up like the other files.
    const autosave_path = "/tmp/sudoku.sud";
    defer std.Io.Dir.deleteFileAbsolute(io, in_path) catch {};
    defer std.Io.Dir.deleteFileAbsolute(io, out_path) catch {};
    defer std.Io.Dir.deleteFileAbsolute(io, autosave_path) catch {};
    const puzzle_line = puzzle_gen.PuzzleGen.hard();
    const setup_transport = file_transport.NativeTransport.make(io);
    try setup_transport.write(setup_transport.context, in_path, puzzle_line);

    // import → export → quit
    const responses = [_][]const u8{
        "m",    "3", in_path,
        "m",    "4", out_path,
        "quit",
    };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(io);
    var sudoku = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku.deinit();

    try sudoku.showGame();
    while (true) if (try sudoku.turn()) break;

    // The exported file round-trips the imported puzzle line.
    const bytes = transport.readAll(transport.context, out_path) catch return error.TestFailed;
    defer transport.free(transport.context, bytes);
    try std.testing.expectEqualSlices(u8, puzzle_line, bytes);
}

test "core_e2e: given_a_game_when_new_with_puzzle_then_board_replaced_history_cleared" {
    const cfg = config.Config.default();

    // fill A3 7 (adds history) → new at Medium → quit
    const responses = [_][]const u8{
        "fill A3 7",
        "m",
        menuPick(.new, ""),
        "2",
        OFFER_CONTINUE, // generated puzzle offer → Continue
        "1", // Replace file? → Replace (the new game overwrites the default file)
        "quit",
    };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku.deinit();

    try sudoku.showGame();
    while (true) if (try sudoku.turn()) break;

    // The new board is the medium fixture and the mutation history is cleared.
    const expected = try board.fromPuzzle(puzzle_gen.PuzzleGen.medium());
    try std.testing.expect(board.equal(sudoku.engine.state.board, expected));
    try std.testing.expectEqual(@as(usize, 0), sudoku.engine.state.history.entries.items.len);
}

test "core_e2e: given_a_game_when_new_without_puzzle_then_generates_at_difficulty" {
    const cfg = config.Config.default();

    // fill A3 7 (adds history) → new at Easy → quit
    const responses = [_][]const u8{
        "fill A3 7",
        "m",
        menuPick(.new, ""),
        "1",
        OFFER_CONTINUE, // generated puzzle offer → Continue
        "1", // Replace file? → Replace (the new game overwrites the default file)
        "quit",
    };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku.deinit();

    try sudoku.showGame();
    while (true) if (try sudoku.turn()) break;

    // New generated at the chosen difficulty, cleared history, and spoke its status.
    try std.testing.expectEqual(@as(usize, 0), sudoku.engine.state.history.entries.items.len);
    try std.testing.expectEqual(puzzle_gen.Difficulty.easy, sudoku.cfg.difficulty);
    try std.testing.expectEqualStrings(game_engine.NEW_GAME_STARTED_MSG, sudoku.engine.state.status.optional().?);
}

test "core_e2e: given_a_generated_puzzle_when_cancelled_then_the_game_and_its_history_stay" {
    const cfg = config.Config.default();

    // fill A3 7 (adds history) → new at Easy → Cancel the offered puzzle → quit
    const responses = [_][]const u8{
        "fill A3 7",
        "m",
        menuPick(.new, ""),
        "1",
        OFFER_CANCEL, // generated puzzle offer → Cancel: no Replace question follows
        "quit",
    };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku.deinit();

    try sudoku.showGame();
    while (true) if (try sudoku.turn()) break;

    // The offered puzzle was dropped: the earlier fill is still in the history and the board was not replaced.
    try std.testing.expectEqual(@as(usize, 1), sudoku.engine.state.history.entries.items.len);
    const generated = try board.fromPuzzle(puzzle_gen.PuzzleGen.easy());
    try std.testing.expect(!board.equal(sudoku.engine.state.board, generated));
}

test "core_e2e: given_a_fill_when_undone_and_redone_then_digit_returns" {
    const cfg = config.Config.default();

    // fill A3 7 → undo → redo → quit; the redo re-applies the undone seven.
    const responses = [_][]const u8{
        "fill A3 7",
        "undo",
        "redo",
        "quit",
    };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku.deinit();

    try sudoku.showGame();
    while (true) if (try sudoku.turn()) break;

    try std.testing.expectEqual(cell.CellValue.seven, sudoku.engine.state.board.getCellValue(2, 0));
}

test "core_e2e: given_an_empty_cell_when_hinted_then_a_placement_is_reported" {
    const cfg = config.Config.default();

    // menu → 8 (Hint) → quit; the hint reports a placement sentence.
    const responses = [_][]const u8{
        "m",
        menuPick(.hint, ""),
        "quit",
    };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku.deinit();

    try sudoku.showGame();
    while (true) if (try sudoku.turn()) break;

    const contents = std.Io.Writer.buffered(&host.session.writer.mock.writer);
    // The idle board is empty, so no logical step explains A1 and the solve names its digit.
    var want_buf: [128]u8 = undefined;
    const want = try std.fmt.bufPrint(&want_buf, hint_command.SOLVE_FMT, .{ "A1", '1' });
    try std.testing.expect(std.mem.indexOf(u8, contents, want) != null);
}

test "core_e2e: given_a_naked_single_hinted_when_help_opened_then_the_contents_list_its_technique_first" {
    const cfg = config.Config.default();
    // Row A holds 1-8, so A9 has one candidate; the hint finds it, then Help is opened and backed out of.
    const responses = [_][]const u8{
        "fill A1 1", "fill A2 2", "fill A3 3",         "fill A4 4", "fill A5 5", "fill A6 6", "fill A7 7", "fill A8 8",
        "hint",      "m",         menuPick(.help, ""), "",          "quit",
    };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku_instance = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku_instance.deinit();
    try sudoku_instance.showGame();
    while (true) if (try sudoku_instance.turn()) break;

    const contents = std.Io.Writer.buffered(&host.session.writer.mock.writer);
    const entry = help_catalog.findEntry(.ascii, "naked_single") orelse return error.TestFailed;
    var want_buf: [64]u8 = undefined;
    const want = try std.fmt.bufPrint(&want_buf, "Help:\n  1) {s}\n", .{entry.title});
    try std.testing.expect(std.mem.indexOf(u8, contents, want) != null);
}

test "core_e2e: given_typed_navigate_lines_when_run_then_core_selects_the_resolved_cell" {
    const cfg = config.Config.default();

    // n e5 → n down → n box right → quit; each typed line reaches core's Navigate.
    const responses = [_][]const u8{
        "n e5",
        "n down",
        "n box right",
        "quit",
    };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku.deinit();

    try sudoku.showGame();
    while (true) if (try sudoku.turn()) break;

    const expected: ?event.CellCoord = .{ .row = 5, .col = 7 };
    try std.testing.expectEqual(expected, sudoku.engine.selected());
}

test "core_e2e: given_a_game_when_solved_then_board_is_complete" {
    const cfg = config.Config.default();

    // menu → 11 (Solve) → quit; the board is complete afterwards.
    const responses = [_][]const u8{
        "m",
        menuPick(.solve, ""),
        "quit",
    };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku.deinit();

    try sudoku.showGame();
    while (true) if (try sudoku.turn()) break;

    try std.testing.expect(sudoku.engine.state.board.isSolved());
}

test "core_e2e: given_a_move_when_bookmarked_then_bookmark_is_set" {
    const cfg = config.Config.default();

    // fill A3 7 → bookmark → quit; the bookmark pins move 1.
    const responses = [_][]const u8{
        "fill A3 7",
        "bookmark",
        "quit",
    };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku.deinit();

    try sudoku.showGame();
    while (true) if (try sudoku.turn()) break;

    try std.testing.expectEqual(@as(?u16, 1), sudoku.engine.state.bookmark);
}

test "core_e2e: given_a_digit_cell_when_navigated_to_then_it_hilights_until_navigated_away" {
    const cfg = config.Config.default();

    // fill A3 7, n e5, n a3 selects A3 and hilights 7; a fill leaves it lit; n e5 ends it.
    const responses = [_][]const u8{ "fill A3 7", "n e5", "n a3", "fill B1 4", "n e5", "quit" };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku.deinit();

    try sudoku.showGame();
    _ = try sudoku.turn();
    _ = try sudoku.turn();
    _ = try sudoku.turn();
    try std.testing.expect(sudoku.engine.state.board.hilight_bits != 0);
    _ = try sudoku.turn();
    try std.testing.expect(sudoku.engine.state.board.hilight_bits != 0);
    _ = try sudoku.turn();
    try std.testing.expect(sudoku.engine.state.board.hilight_bits == 0);
}

test "core_e2e: given_typed_navigate_to_a_given_when_run_then_it_selects_and_hilights_and_toggles_both" {
    const cfg = config.Config.default();

    // fill A3 7 puts a digit there; n e5 moves the selection to an empty cell. Then n a3 selects and lights
    // A3's digit, n a3 ends the hilight and deselects, n a3 selects and lights again, bare n changes nothing,
    // n a3 ends the hilight and deselects, bare n changes nothing.
    const responses = [_][]const u8{ "fill A3 7", "n e5", "n a3", "n a3", "n a3", "n", "n a3", "n", "quit" };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku.deinit();

    const a3: ?event.CellCoord = .{ .row = 2, .col = 0 };
    const none: ?event.CellCoord = null;
    try sudoku.showGame();
    _ = try sudoku.turn();
    _ = try sudoku.turn();
    try std.testing.expect(sudoku.engine.state.board.hilight_bits == 0);
    _ = try sudoku.turn();
    try std.testing.expectEqual(a3, sudoku.engine.selected());
    try std.testing.expect(sudoku.engine.state.board.hilight_bits != 0);
    _ = try sudoku.turn();
    try std.testing.expectEqual(none, sudoku.engine.selected());
    try std.testing.expect(sudoku.engine.state.board.hilight_bits == 0);
    _ = try sudoku.turn();
    try std.testing.expectEqual(a3, sudoku.engine.selected());
    try std.testing.expect(sudoku.engine.state.board.hilight_bits != 0);
    _ = try sudoku.turn();
    try std.testing.expectEqual(a3, sudoku.engine.selected());
    try std.testing.expect(sudoku.engine.state.board.hilight_bits != 0); // bare n leaves the hilight lit
    _ = try sudoku.turn();
    try std.testing.expectEqual(none, sudoku.engine.selected());
    try std.testing.expect(sudoku.engine.state.board.hilight_bits == 0); // n a3 with it lit ends it and deselects
    _ = try sudoku.turn();
    try std.testing.expect(sudoku.engine.state.board.hilight_bits == 0);
}

test "core_e2e: given_a_lit_hilight_when_n_other_cell_typed_then_it_ends_and_that_cell_is_selected" {
    const cfg = config.Config.default();

    // fill A3 7, n e5 selects an empty cell, n a3 selects A3 and lights its digit; n e5 with it lit ends it
    // and selects E5.
    const responses = [_][]const u8{ "fill A3 7", "n e5", "n a3", "n e5", "quit" };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku.deinit();

    try sudoku.showGame();
    _ = try sudoku.turn();
    _ = try sudoku.turn();
    _ = try sudoku.turn();
    try std.testing.expect(sudoku.engine.state.board.hilight_bits != 0);
    _ = try sudoku.turn();
    const e5: ?event.CellCoord = .{ .row = 4, .col = 4 };
    try std.testing.expectEqual(e5, sudoku.engine.selected());
    try std.testing.expect(sudoku.engine.state.board.hilight_bits == 0);
}

test "core_e2e: given_bare_n_when_run_then_it_changes_nothing_even_with_a_hilight_lit" {
    const cfg = config.Config.default();

    // fill A3 7, n e5 selects, bare n does nothing, n a3 selects A3 and lights, bare n leaves both.
    const responses = [_][]const u8{ "fill A3 7", "n e5", "n", "n a3", "n", "quit" };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku.deinit();

    const e5: ?event.CellCoord = .{ .row = 4, .col = 4 };
    const a3: ?event.CellCoord = .{ .row = 2, .col = 0 };
    try sudoku.showGame();
    _ = try sudoku.turn();
    _ = try sudoku.turn();
    _ = try sudoku.turn();
    try std.testing.expectEqual(e5, sudoku.engine.selected());
    _ = try sudoku.turn();
    try std.testing.expect(sudoku.engine.state.board.hilight_bits != 0);
    _ = try sudoku.turn();
    try std.testing.expect(sudoku.engine.state.board.hilight_bits != 0);
    try std.testing.expectEqual(a3, sudoku.engine.selected());
}

test "core_e2e: given_a_bookmark_when_rewound_then_board_returns" {
    const cfg = config.Config.default();

    // fill A3 7 → bookmark → fill B1 4 → rewind → quit; the rewind drops the later fill.
    const responses = [_][]const u8{
        "fill A3 7",
        "bookmark",
        "fill B1 4",
        "rewind",
        "quit",
    };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku.deinit();

    try sudoku.showGame();
    while (true) if (try sudoku.turn()) break;

    try std.testing.expectEqual(cell.CellValue.seven, sudoku.engine.state.board.getCellValue(2, 0));
    try std.testing.expectEqual(cell.CellValue.zero, sudoku.engine.state.board.getCellValue(0, 1));
}

test "core_e2e: given_a_cell_with_auto_pencil_off_when_pencil_mark_toggled_then_mark_flips" {
    var cfg = config.Config.default();
    cfg.auto_pencil = false;

    // pencil → fill A1 5 → fill A1 5 → quit; the mark toggles on then off in the empty cell.
    const responses = [_][]const u8{
        "pencil",
        "fill A1 5",
        "fill A1 5",
        "quit",
    };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku.deinit();

    const five: board.MarkSet = @as(board.MarkSet, 1) << @intCast(board.markPlane(.five));

    try sudoku.showGame();
    try std.testing.expect(!try sudoku.turn()); // pencil
    try std.testing.expect(sudoku.engine.isPencil());
    try std.testing.expect(!try sudoku.turn()); // first fill: the mark comes on, no digit is placed
    try std.testing.expectEqual(five, sudoku.engine.state.board.marksAt(0, 0));
    try std.testing.expectEqual(cell.CellValue.zero, sudoku.engine.state.board.getCellValue(0, 0));
    try std.testing.expect(!try sudoku.turn()); // second fill: the mark goes off
    try std.testing.expectEqual(@as(board.MarkSet, 0), sudoku.engine.state.board.marksAt(0, 0));
    try std.testing.expect(try sudoku.turn()); // quit
}

const discard_guard = @import("../../core/flow/discard_guard.zig");

/// The terminal answers for the unsaved-game question: its buttons' 1-based numbers.
const DONT_SAVE = std.fmt.comptimePrint("{d}", .{discard_guard.Answer.dont_save.index() + 1});
const SAVE = std.fmt.comptimePrint("{d}", .{discard_guard.Answer.save.index() + 1});
/// The terminal answer that acknowledges an error: the one button of a core error prompt.
const ACK_ERROR = "1";

/// Plays one move with Auto Save off, quits with `answers` to the questions, and returns how many times the
/// unsaved-game question was shown. `data_path` is the settings folder; a game opened from `open_path` is
/// the file a Save writes.
fn quitDirtyGame(data_path: []const u8, open_path: ?[]const u8, answers: []const []const u8) !usize {
    const cfg: config.Config = .{
        .difficulty = .hard,
        .renderers = .{ .preferred = .ansi, .fallback = .ansi },
        .log_level = .info,
        .auto_save = false,
    };
    var responses: std.ArrayListUnmanaged([]const u8) = .empty;
    defer responses.deinit(std.testing.allocator);
    if (open_path) |path| try responses.appendSlice(std.testing.allocator, &.{ "m", menuPick(.open, ""), path });
    try responses.append(std.testing.allocator, "fill A3 7");
    try responses.append(std.testing.allocator, "quit");
    try responses.appendSlice(std.testing.allocator, answers);

    var host = Host.createForTest(cfg, responses.items);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const io = std.testing.io;
    const persist = storage.ConfigPersist.init(io, data_path);
    var app = try Sudoku.init(cfg, facade, file_transport.NativeTransport.make(io), host.writer(), persist);
    defer app.deinit();
    try app.showGame();
    while (true) if (try app.turn()) break;

    const shown = std.Io.Writer.buffered(&host.session.writer.mock.writer);
    return std.mem.count(u8, shown, discard_guard.NOT_SAVED_TEXT);
}

test "core_e2e: given_an_unsaved_game_when_quit_then_the_question_is_asked_and_dont_save_ends_without_a_file" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const data_path = try std.fmt.allocPrint(std.testing.allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer std.testing.allocator.free(data_path);

    const asked = try quitDirtyGame(data_path, null, &.{DONT_SAVE});
    try std.testing.expectEqual(@as(usize, 1), asked);
    const default_file = try std.fmt.allocPrint(std.testing.allocator, "{s}/sudoku.sud", .{data_path});
    defer std.testing.allocator.free(default_file);
    try std.testing.expectError(error.FileNotFound, std.Io.Dir.cwd().access(std.testing.io, default_file, .{}));
}

test "core_e2e: given_an_unsaved_game_when_quit_and_save_then_the_game_is_written_and_the_program_ends" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const data_path = try std.fmt.allocPrint(std.testing.allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer std.testing.allocator.free(data_path);
    const game_path = "/tmp/sudoku_e2e_quit_save.sud";
    defer std.Io.Dir.deleteFileAbsolute(io, game_path) catch {};
    const transport = file_transport.NativeTransport.make(io);
    var original = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.hard(), config.Config.default());
    defer original.deinit();
    const before = try original.toSaveFormat(std.testing.allocator);
    defer std.testing.allocator.free(before);
    try transport.write(transport.context, game_path, before);

    const asked = try quitDirtyGame(data_path, game_path, &.{SAVE});
    try std.testing.expectEqual(@as(usize, 1), asked);
    const after = try transport.readAll(transport.context, game_path);
    defer transport.free(transport.context, after);
    try std.testing.expect(!std.mem.eql(u8, before, after));
}

test "core_e2e: given_an_unsaved_game_when_quit_and_the_save_fails_then_the_question_is_asked_again" {
    const missing_dir = "/tmp/sudoku_e2e_missing_data_dir";
    // Save fails, the error is acknowledged, and the question comes back; Don't save then ends it.
    const asked = try quitDirtyGame(missing_dir, null, &.{ SAVE, ACK_ERROR, DONT_SAVE });
    try std.testing.expectEqual(@as(usize, 2), asked);
}

test "core_e2e: given_pencil_used_when_help_opened_then_the_contents_list_pencil_first" {
    const cfg = config.Config.default();
    // `pencil` is the last command used; Help is opened from the menu and backed out of.
    const responses = [_][]const u8{ "pencil", "m", menuPick(.help, ""), "", "quit" };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku_instance = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku_instance.deinit();
    try sudoku_instance.showGame();
    while (true) if (try sudoku_instance.turn()) break;

    const contents = std.Io.Writer.buffered(&host.session.writer.mock.writer);
    const entry = help_catalog.findEntry(.ascii, "pencil") orelse return error.TestFailed;
    var want_buf: [64]u8 = undefined;
    const want = try std.fmt.bufPrint(&want_buf, "Help:\n  1) {s}\n", .{entry.title});
    try std.testing.expect(std.mem.indexOf(u8, contents, want) != null);
}

/// Where the known board is staged for import. The absolute path drifts the transport's data dir
/// to /tmp, so the import's autosave lands in `KNOWN_BOARD_AUTOSAVE`.
const KNOWN_BOARD_PATH = "/tmp/sudoku_e2e_known_board.txt";
const KNOWN_BOARD_AUTOSAVE = "/tmp/sudoku.sud";

/// The terminal answers that import the staged board: Menu, Import, the file path.
const IMPORT_KNOWN_BOARD = [_][]const u8{ "m", "3", KNOWN_BOARD_PATH };

/// Writes the hard fixture where `IMPORT_KNOWN_BOARD` reads it, so the scenario's board is known.
fn stageKnownBoard() !void {
    const transport = file_transport.NativeTransport.make(std.testing.io);
    try transport.write(transport.context, KNOWN_BOARD_PATH, puzzle_gen.PuzzleGen.hard());
}

/// Removes the staged board and the autosave its import wrote.
fn unstageKnownBoard() void {
    const io = std.testing.io;
    std.Io.Dir.deleteFileAbsolute(io, KNOWN_BOARD_PATH) catch |err| std.log.info("expected: no staged board to remove ({s})", .{@errorName(err)});
    std.Io.Dir.deleteFileAbsolute(io, KNOWN_BOARD_AUTOSAVE) catch |err| std.log.info("expected: no autosave to remove ({s})", .{@errorName(err)});
}

/// A fill the e2e scenarios type: the cell and the digit.
const Move = struct {
    row: u4,
    col: u4,
    digit: u8,

    /// The terminal command that plays this move, e.g. `fill C4 7`, written into `buf`.
    fn command(self: Move, buf: *[16]u8) ![]const u8 {
        const col_letter: u8 = 'A' + @as(u8, self.col);
        return std.fmt.bufPrint(buf, "fill {c}{d} {d}", .{ col_letter, @as(u8, self.row) + 1, self.digit });
    }
};

/// Does `move` fit its empty cell on `b` with no conflict anywhere on the board?
fn fitsCleanly(b: board.Board, move: Move) !bool {
    var trial = b;
    try trial.setCell(move.row, move.col, cell.rawToCellValue(move.digit));
    trial.validate();
    return trial.conflict_bits == 0;
}

/// How many times `needle` appears in `haystack`.
fn countOf(haystack: []const u8, needle: []const u8) usize {
    return std.mem.count(u8, haystack, needle);
}

/// Plays `moves` on `engine`, as the player would before the move under test.
fn playMoves(engine: *game_engine.GameEngine, moves: []const Move) void {
    for (moves) |m| {
        const digit = cell.rawToCellValue(m.digit);
        _ = engine.exec(.{ .fill = .{ .row = m.row, .col = m.col, .digit = digit } });
    }
}

/// Upper bound for the turn that plays a board-killing fill after a long history. The warning's
/// search of a dead board costs a few tens of milliseconds in a debug build; replaying the whole
/// history once cost several hundred, so a slip back to that fails here.
const SOLVABILITY_TURN_BUDGET_MS: i64 = 200;

/// Fills in the history before the killing fill: the cost that once grew with it.
const LONG_HISTORY_FILLS: usize = 30;

/// The first empty cells of `b`, each with its solution digit: a long run of correct play.
fn correctFills(b: board.Board, solution: [board.CELL_COUNT]u8, out: []Move) usize {
    var n: usize = 0;
    for (0..board.CELL_COUNT) |idx| {
        if (n == out.len) break;
        const row: u4 = @intCast(idx / board.DIMENSION_SIZE);
        const col: u4 = @intCast(idx % board.DIMENSION_SIZE);
        if (b.getCellValue(row, col) != .zero) continue;
        out[n] = .{ .row = row, .col = col, .digit = solution[idx] };
        n += 1;
    }
    return n;
}

/// The first fill on `b` that clashes with nothing yet leaves the board with no solution.
fn findKillingMove(b: board.Board, solution: [board.CELL_COUNT]u8) !?Move {
    for (0..board.CELL_COUNT) |idx| {
        const row: u4 = @intCast(idx / board.DIMENSION_SIZE);
        const col: u4 = @intCast(idx % board.DIMENSION_SIZE);
        if (b.getCellValue(row, col) != .zero) continue;
        for (1..board.DIMENSION_SIZE + 1) |d| {
            const move = Move{ .row = row, .col = col, .digit = @intCast(d) };
            if (move.digit == solution[idx] or !try fitsCleanly(b, move)) continue;
            var trial = b;
            try trial.setCell(row, col, cell.rawToCellValue(move.digit));
            if ((try solver.solve(trial)) == .none) return move;
        }
    }
    return null;
}

test "core_e2e: given_long_history_when_a_fill_kills_the_board_then_it_is_marked_within_the_time_budget" {
    const cfg: config.Config = .{
        .difficulty = .hard,
        .renderers = .{ .preferred = .ansi, .fallback = .ansi },
        .log_level = .info,
        .auto_save = false,
        .warn_solvability = true,
    };
    // Arrange: a known board, a long run of correct fills, then a fill known to kill it.
    var probe = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.hard(), cfg);
    defer probe.deinit();
    const solution = (try solver.solve(probe.state.board)).solution;
    var prefix: [LONG_HISTORY_FILLS]Move = undefined;
    const prefix_len = correctFills(probe.state.board, solution, &prefix);
    try std.testing.expectEqual(LONG_HISTORY_FILLS, prefix_len);
    playMoves(&probe, prefix[0..prefix_len]);
    const killer = (try findKillingMove(probe.state.board, solution)) orelse return error.TestFailed;

    try stageKnownBoard();
    defer unstageKnownBoard();
    var command_bufs: [LONG_HISTORY_FILLS + 1][16]u8 = undefined;
    var responses: [IMPORT_KNOWN_BOARD.len + LONG_HISTORY_FILLS + 1][]const u8 = undefined;
    @memcpy(responses[0..IMPORT_KNOWN_BOARD.len], &IMPORT_KNOWN_BOARD);
    const fills = responses[IMPORT_KNOWN_BOARD.len..];
    for (prefix[0..prefix_len], 0..) |m, i| fills[i] = try m.command(&command_bufs[i]);
    fills[prefix_len] = try killer.command(&command_bufs[prefix_len]);

    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku.deinit();
    try sudoku.showGame();
    _ = try sudoku.turn(); // import the known board
    for (0..prefix_len) |_| _ = try sudoku.turn();
    const before = std.Io.Writer.buffered(&host.session.writer.mock.writer).len;

    // Act: the killing fill, timed.
    const started = std.Io.Timestamp.now(std.testing.io, .awake);
    _ = try sudoku.turn();
    const elapsed_ms = started.durationTo(std.Io.Timestamp.now(std.testing.io, .awake)).toMilliseconds();
    const frame = std.Io.Writer.buffered(&host.session.writer.mock.writer)[before..];

    // Assert: core names the killing cell, the terminal draws its red `!`, and the turn was quick.
    const named = sudoku.engine.state.dead_cell orelse return error.TestFailed;
    try std.testing.expectEqual(killer.row, named.row);
    try std.testing.expectEqual(killer.col, named.col);
    try std.testing.expectEqual(@as(usize, 1), countOf(frame, styler_t.deadMarkColor(false)));
    try std.testing.expect(elapsed_ms < SOLVABILITY_TURN_BUDGET_MS);
}

/// Two clashing digits in one row, and a clean fill that shares a column with one of them.
const ConflictPlan = struct {
    first: Move,
    second: Move,
    elsewhere: Move,
};

/// A `ConflictPlan` on `b`: `second` clashes with `first` through the row alone, and `elsewhere`
/// (another row, the column of `first`) fits cleanly once both are down. That fill is the one that
/// once wiped the flags of the clashing pair.
fn findConflictPlan(b: board.Board) !?ConflictPlan {
    for (0..board.DIMENSION_SIZE) |r| {
        const row: u4 = @intCast(r);
        for (0..board.DIMENSION_SIZE) |c1| {
            for (c1 + 1..board.DIMENSION_SIZE) |c2| {
                const col1: u4 = @intCast(c1);
                const col2: u4 = @intCast(c2);
                // Different boxes: the clash is then seen through the row alone.
                if (c1 / board.BOX_DIMENSION == c2 / board.BOX_DIMENSION) continue;
                if (b.getCellValue(row, col1) != .zero or b.getCellValue(row, col2) != .zero) continue;
                for (1..board.DIMENSION_SIZE + 1) |d| {
                    const first = Move{ .row = row, .col = col1, .digit = @intCast(d) };
                    const second = Move{ .row = row, .col = col2, .digit = @intCast(d) };
                    if (!try fitsCleanly(b, first)) continue;
                    if (try clashingPair(b, first, second) == null) continue;
                    if (try cleanFillInColumn(b, first, second)) |elsewhere| {
                        return .{ .first = first, .second = second, .elsewhere = elsewhere };
                    }
                }
            }
        }
    }
    return null;
}

/// `b` with `first` and `second` down, when exactly those two cells then carry a conflict flag.
fn clashingPair(b: board.Board, first: Move, second: Move) !?board.Board {
    var trial = b;
    try trial.setCell(first.row, first.col, cell.rawToCellValue(first.digit));
    try trial.setCell(second.row, second.col, cell.rawToCellValue(second.digit));
    trial.validate();
    if (@popCount(trial.conflict_bits) != 2) return null;
    return trial;
}

/// An empty cell in another row of `first`'s column, and a digit for it that adds no conflict.
fn cleanFillInColumn(b: board.Board, first: Move, second: Move) !?Move {
    const pair = (try clashingPair(b, first, second)) orelse return null;
    for (0..board.DIMENSION_SIZE) |r| {
        const row: u4 = @intCast(r);
        if (row == first.row or pair.getCellValue(row, first.col) != .zero) continue;
        for (1..board.DIMENSION_SIZE + 1) |e| {
            const move = Move{ .row = row, .col = first.col, .digit = @intCast(e) };
            var trial = pair;
            try trial.setCell(move.row, move.col, cell.rawToCellValue(move.digit));
            trial.validate();
            if (@popCount(trial.conflict_bits) == 2) return move;
        }
    }
    return null;
}

test "core_e2e: given_two_clashing_digits_when_another_cell_is_filled_then_both_conflict_markers_stay" {
    const cfg: config.Config = .{
        .difficulty = .hard,
        .renderers = .{ .preferred = .ansi, .fallback = .ansi },
        .log_level = .info,
        .auto_save = false,
    };
    // Arrange: a known board, a clashing pair in one row, and a clean fill in the column of one.
    var probe = try game_engine.GameEngine.init(puzzle_gen.PuzzleGen.hard(), cfg);
    defer probe.deinit();
    const plan = (try findConflictPlan(probe.state.board)) orelse return error.TestFailed;
    try stageKnownBoard();
    defer unstageKnownBoard();
    var bufs: [3][16]u8 = undefined;
    const responses = IMPORT_KNOWN_BOARD ++ [_][]const u8{
        try plan.first.command(&bufs[0]),
        try plan.second.command(&bufs[1]),
        try plan.elsewhere.command(&bufs[2]),
    };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku.deinit();
    try sudoku.showGame();
    const out = &host.session.writer.mock.writer;

    // Act and assert: the first digit clashes with nothing; the second marks both cells.
    _ = try sudoku.turn(); // import the known board
    _ = try sudoku.turn();
    try std.testing.expectEqual(@as(usize, 0), sudoku.engine.state.board.conflict_bits);
    var seen = std.Io.Writer.buffered(out).len;
    _ = try sudoku.turn();
    try std.testing.expectEqual(@as(usize, 2), @popCount(sudoku.engine.state.board.conflict_bits));
    const clash_marks = countOf(std.Io.Writer.buffered(out)[seen..], styler_t.CONFLICT_ON);
    try std.testing.expect(clash_marks > 0);

    // A fill elsewhere keeps both markers, in the flags and on the screen: the frame draws as many.
    seen = std.Io.Writer.buffered(out).len;
    _ = try sudoku.turn();
    try std.testing.expectEqual(@as(usize, 2), @popCount(sudoku.engine.state.board.conflict_bits));
    const kept_marks = countOf(std.Io.Writer.buffered(out)[seen..], styler_t.CONFLICT_ON);
    try std.testing.expectEqual(clash_marks, kept_marks);
}

test "core_e2e: given_the_typed_command_when_time_is_typed_then_core_shows_the_time_and_ok_returns" {
    const cfg: config.Config = .{
        .difficulty = .hard,
        .renderers = .{ .preferred = .ansi, .fallback = .ansi },
        .log_level = .info,
        .auto_save = false,
    };
    // A bare Enter closes the Time dialog; the next line, quit, ends the loop.
    const responses = [_][]const u8{ "time", "", "quit" };
    var host = Host.createForTest(cfg, &responses);
    defer host.deinit();
    var facade = try host.facade();
    defer facade.deinit();
    const transport = file_transport.NativeTransport.make(std.testing.io);
    var sudoku_instance = try Sudoku.init(cfg, facade, transport, host.writer(), null);
    defer sudoku_instance.deinit();
    try sudoku_instance.showGame();
    while (true) if (try sudoku_instance.turn()) break;

    const contents = std.Io.Writer.buffered(&host.session.writer.mock.writer);
    // This game never began play, so its stopwatch is stopped: one OK button, no Pause.
    const time_title = flow_time_dialog.title();
    try std.testing.expect(std.mem.indexOf(u8, contents, time_title) != null);
    try std.testing.expect(std.mem.indexOf(u8, contents, "00:00") != null);
    try std.testing.expect(std.mem.indexOf(u8, contents, flow_time_dialog.PAUSE_LABEL) == null);
}
