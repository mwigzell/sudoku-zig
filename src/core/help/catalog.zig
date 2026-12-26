// The Help catalog: sections made of entries, each entry a stable id, a title and a Markdown body.
// Adding an entry or section is a row here; no front end changes.
const std = @import("std");
const logger = @import("../logger.zig");
const help_content = @import("content.zig");
const FrontEnd = @import("../front_end.zig").FrontEnd;

const log = logger.Logger(.help);

/// One page of Help: a stable id (a later hint can point at it), a title and a Markdown body.
pub const Entry = struct {
    id: []const u8,
    title: []const u8,
    body: []const u8,
};

/// One Help menu item: a titled group of entries.
pub const Section = struct {
    id: []const u8,
    title: []const u8,
    entries: []const Entry,
};

const rules_entries = [_]Entry{
    .{ .id = "rules", .title = "The Rules", .body = @embedFile("rules.md") },
};

const menu_entries = [_]Entry{
    .{ .id = "menu_file", .title = "File", .body = @embedFile("menu/file.md") },
    .{ .id = "menu_edit", .title = "Edit", .body = @embedFile("menu/edit.md") },
    .{ .id = "menu_view", .title = "View", .body = @embedFile("menu/view.md") },
    .{ .id = "menu_help", .title = "Help", .body = @embedFile("menu/help.md") },
};

const settings_entries = [_]Entry{
    .{ .id = "settings", .title = "Settings", .body = @embedFile("settings.md") },
};

const play_entries = [_]Entry{
    .{ .id = "play_pad", .title = "The play pad", .body = @embedFile("play/play_pad.md") },
    .{ .id = "pencil", .title = "Pencil", .body = @embedFile("play/pencil.md") },
    .{ .id = "hilight_digit", .title = "Hilight Digit", .body = @embedFile("play/hilight_digit.md") },
    .{ .id = "select", .title = "Selecting a cell", .body = @embedFile("play/select.md") },
};

const technique_entries = [_]Entry{
    .{ .id = "naked_single", .title = "Naked single", .body = @embedFile("technique/naked_single.md") },
    .{ .id = "hidden_single_row", .title = "Hidden single in a row", .body = @embedFile("technique/hidden_single_row.md") },
    .{ .id = "hidden_single_col", .title = "Hidden single in a column", .body = @embedFile("technique/hidden_single_col.md") },
    .{ .id = "hidden_single_box", .title = "Hidden single in a box", .body = @embedFile("technique/hidden_single_box.md") },
};

const generator_entries = [_]Entry{
    .{ .id = "generator", .title = "Game Generator", .body = @embedFile("generator.md") },
};

const rules_section: Section = .{ .id = "rules", .title = "Rules", .entries = &rules_entries };
const menu_section: Section = .{ .id = "menu", .title = "Menu", .entries = &menu_entries };
const settings_section: Section = .{ .id = "settings", .title = "Settings", .entries = &settings_entries };
const play_section: Section = .{ .id = "play_controls", .title = "Play controls", .entries = &play_entries };
const technique_section: Section = .{ .id = "techniques", .title = "Techniques", .entries = &technique_entries };
const generator_section: Section = .{ .id = "generator", .title = "Game Generator", .entries = &generator_entries };

/// The sections every front end shows, in menu order; Game Controls follows them.
const shared_sections = [_]Section{ rules_section, menu_section, settings_section, play_section, technique_section, generator_section };

/// The Game Controls section for `front_end`, or null when it has no `help_controls` row.
fn gameControls(comptime front_end: FrontEnd) ?Section {
    const text = help_content.content(front_end, .help_controls) orelse return null;
    const entries = [_]Entry{.{
        .id = "game_controls",
        .title = "Game Controls",
        .body = text,
    }};
    return .{ .id = "game_controls", .title = "Game Controls", .entries = &entries };
}

fn buildSections(comptime front_end: FrontEnd) []const Section {
    const game = comptime gameControls(front_end);
    const all = comptime if (game) |section|
        shared_sections ++ [_]Section{section}
    else
        shared_sections;
    return &all;
}

const front_end_count = @typeInfo(FrontEnd).@"enum".field_names.len;
var warned_missing: [front_end_count]bool = @splat(false);

/// Every section `front_end` shows, in menu order. A missing Game Controls row logs one warning
/// (once per front end) and omits that section so the rest of Help still works.
pub fn sections(front_end: FrontEnd) []const Section {
    switch (front_end) {
        inline else => |fe| {
            const built = comptime buildSections(fe);
            if (built.len == shared_sections.len) warnMissing(front_end);
            return built;
        },
    }
}

fn warnMissing(front_end: FrontEnd) void {
    const slot = &warned_missing[@backingInt(front_end)];
    if (slot.*) return;
    slot.* = true;
    log.warn("front end {s} has no help_controls content; Game Controls omitted", .{@tagName(front_end)});
}

/// The entry with `id` in `front_end`'s Help, or null when there is none.
pub fn findEntry(front_end: FrontEnd, id: []const u8) ?Entry {
    for (sections(front_end)) |section| {
        for (section.entries) |entry| {
            if (std.mem.eql(u8, entry.id, id)) return entry;
        }
    }
    return null;
}

test "web Help lists its sections in order, Game Controls last" {
    const found = sections(.web);
    const titles = [_][]const u8{ "Rules", "Menu", "Settings", "Play controls", "Techniques", "Game Generator", "Game Controls" };
    try std.testing.expectEqual(titles.len, found.len);
    for (titles, found) |title, section| try std.testing.expectEqualStrings(title, section.title);
}

test "every front end's Help lists Hilight Digit" {
    inline for (@typeInfo(FrontEnd).@"enum".field_names) |name| {
        const front_end = @field(FrontEnd, name);
        const entry = findEntry(front_end, "hilight_digit").?;
        try std.testing.expectEqualStrings("Hilight Digit", entry.title);
    }
}

const hint_logic = @import("../engine/hint_logic.zig");

test "every hint Reason maps to a Help entry in every front end" {
    inline for (@typeInfo(FrontEnd).@"enum".field_names) |name| {
        inline for (@typeInfo(hint_logic.Reason).@"enum".field_names) |reason_name| {
            const reason = @field(hint_logic.Reason, reason_name);
            const entry = findEntry(@field(FrontEnd, name), reason.helpEntryId()).?;
            try std.testing.expect(entry.body.len > 0);
        }
    }
}

const config_table = @import("../config_table.zig");
const command = @import("../command.zig");

// The Settings text names every setting as a bold label with a colon, e.g. `**Auto Save:**`.
test "every config field has a Settings help line" {
    const body = findEntry(.web, "settings").?.body;
    inline for (config_table.rows) |row| {
        // The test-only row is not a setting a player has.
        if (comptime !std.mem.eql(u8, row.field, "test_probe")) {
            const needle = "**" ++ comptime row.label() ++ ":**";
            try std.testing.expect(std.mem.indexOf(u8, body, needle) != null);
        }
    }
}

fn sectionHasText(section: Section, term: []const u8) bool {
    for (section.entries) |entry| {
        if (std.mem.indexOf(u8, entry.body, term) != null) return true;
    }
    return false;
}

test "every Commands and SessionCommands entry has a help line in Menu or Play controls" {
    const found = sections(.web);
    const menu = found[1];
    const play = found[3];
    for (command.Commands ++ command.SessionCommands) |entry| {
        const term = entry.facts.help_term orelse continue;
        try std.testing.expect(sectionHasText(menu, term) or sectionHasText(play, term));
    }
}

test "every row's Help link names an entry in the catalog" {
    for (command.Commands ++ command.SessionCommands) |entry| {
        const id = entry.face.help orelse continue;
        try std.testing.expect(findEntry(.web, id) != null);
    }
    for (config_table.rows) |row| {
        const id = row.face.help orelse continue;
        try std.testing.expect(findEntry(.web, id) != null);
    }
}

test "Game Controls is the front end's own text" {
    const entry = findEntry(.android, "game_controls").?;
    try std.testing.expectEqualStrings(help_content.content(.android, .help_controls).?, entry.body);
}

test "a front end with no row omits Game Controls and keeps the rest" {
    const found = sections(.tui);
    try std.testing.expectEqual(shared_sections.len, found.len);
    try std.testing.expect(findEntry(.tui, "game_controls") == null);
    try std.testing.expect(findEntry(.tui, "rules") != null);
}

test "entry ids are unique within a front end's Help" {
    for (sections(.web)) |section| {
        for (section.entries) |entry| {
            var seen: usize = 0;
            for (sections(.web)) |other| {
                for (other.entries) |candidate| {
                    if (std.mem.eql(u8, candidate.id, entry.id)) seen += 1;
                }
            }
            try std.testing.expectEqual(@as(usize, 1), seen);
        }
    }
}
