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

const feature_entries = [_]Entry{
    .{ .id = "pencil", .title = "Pencil marks", .body = @embedFile("features/pencil.md") },
    .{ .id = "hint", .title = "Hint", .body = @embedFile("features/hint.md") },
    .{ .id = "undo_redo", .title = "Undo and Redo", .body = @embedFile("features/undo_redo.md") },
    .{ .id = "bookmark", .title = "Bookmark and Rewind", .body = @embedFile("features/bookmark.md") },
    .{ .id = "show_region", .title = "Show Region", .body = @embedFile("features/show_region.md") },
    .{ .id = "hilight_digit", .title = "Hilight Digit", .body = @embedFile("features/hilight_digit.md") },
    .{ .id = "auto_save", .title = "Auto Save", .body = @embedFile("features/auto_save.md") },
};

const rules_section: Section = .{ .id = "rules", .title = "Rules", .entries = &rules_entries };
const features_section: Section = .{ .id = "features", .title = "Features", .entries = &feature_entries };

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
        [_]Section{ rules_section, features_section, section }
    else
        [_]Section{ rules_section, features_section };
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
            if (built.len < 3) warnMissing(front_end);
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

test "web Help lists Rules, Features and Game Controls" {
    const found = sections(.web);
    try std.testing.expectEqual(@as(usize, 3), found.len);
    try std.testing.expectEqualStrings("Rules", found[0].title);
    try std.testing.expectEqualStrings("Features", found[1].title);
    try std.testing.expectEqualStrings("Game Controls", found[2].title);
}

test "every front end's Features lists Hilight Digit" {
    inline for (@typeInfo(FrontEnd).@"enum".field_names) |name| {
        const front_end = @field(FrontEnd, name);
        const entry = findEntry(front_end, "hilight_digit").?;
        try std.testing.expectEqualStrings("Hilight Digit", entry.title);
    }
}

test "Game Controls is the front end's own text" {
    const entry = findEntry(.android, "game_controls").?;
    try std.testing.expectEqualStrings(help_content.content(.android, .help_controls).?, entry.body);
}

test "a front end with no row omits Game Controls and keeps the rest" {
    const found = sections(.tui);
    try std.testing.expectEqual(@as(usize, 2), found.len);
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
