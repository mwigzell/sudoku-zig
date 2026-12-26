//! The terminal's Help screens: the numbered contents list and the page-at-a-time entry text.
//! Pure formatting and splitting; the renderer owns the prompts and the input.

const std = @import("std");
const catalog = @import("../../core/help/catalog.zig");
const logger = @import("../../core/logger.zig");

const log = logger.Logger(.renderer);

const Writer = std.Io.Writer;

/// Lines of an entry shown before the pager waits for the player.
pub const PAGE_LINES: usize = 20;

/// Printed after a page when more text follows.
pub const MORE_PROMPT = "-- Enter for more, q to go back -- ";

/// The Help contents: the `focus` entry first when there is one, then each section as a heading, its
/// entries numbered from 1 across the whole list.
pub fn writeContents(w: *Writer, focus: ?catalog.Entry, sections: []const catalog.Section) Writer.Error!void {
    try w.writeAll("\nHelp:\n");
    var number: usize = 1;
    if (focus) |entry| {
        try w.print("  {d}) {s}\n", .{ number, entry.title });
        number += 1;
    }
    for (sections) |section| {
        try w.print(" {s}\n", .{section.title});
        for (section.entries) |entry| {
            try w.print("  {d}) {s}\n", .{ number, entry.title });
            number += 1;
        }
    }
    try w.writeAll("Enter to go back\n> ");
}

/// The entry a typed contents number picks, counting `focus` first as `writeContents` does; null for text
/// that is not a listed number.
pub fn entryAt(focus: ?catalog.Entry, sections: []const catalog.Section, pick: []const u8) ?catalog.Entry {
    const wanted = std.fmt.parseInt(usize, pick, 10) catch |err| {
        log.info("expected: help answer '{s}' is not a number ({s})", .{ pick, @errorName(err) });
        return null;
    };
    var number: usize = 1;
    if (focus) |entry| {
        if (wanted == number) return entry;
        number += 1;
    }
    for (sections) |section| {
        for (section.entries) |entry| {
            if (number == wanted) return entry;
            number += 1;
        }
    }
    return null;
}

/// Splits text into pages of at most `PAGE_LINES` lines, each page keeping its line ends.
pub const Pager = struct {
    rest: []const u8,

    /// A pager over `text`.
    pub fn init(text: []const u8) Pager {
        return .{ .rest = text };
    }

    /// The next page, or null when the text is used up.
    pub fn next(self: *Pager) ?[]const u8 {
        if (self.rest.len == 0) return null;
        var end: usize = 0;
        var lines: usize = 0;
        while (lines < PAGE_LINES) : (lines += 1) {
            const newline = std.mem.indexOfScalarPos(u8, self.rest, end, '\n') orelse {
                end = self.rest.len;
                break;
            };
            end = newline + 1;
        }
        const page = self.rest[0..end];
        self.rest = self.rest[end..];
        return page;
    }

    /// Whether another page follows the one just returned.
    pub fn hasMore(self: Pager) bool {
        return self.rest.len > 0;
    }
};

test "writeContents numbers entries across sections and shows section headings" {
    var aw = Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();
    try writeContents(&aw.writer, null, catalog.sections(.ascii));
    const text = aw.written();
    try std.testing.expect(std.mem.indexOf(u8, text, " Rules\n  1) The Rules\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, " Menu\n  2) File\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, ") Game Controls\n") != null);
}

test "entryAt finds an entry by its contents number and rejects other text" {
    const sections = catalog.sections(.ascii);
    try std.testing.expectEqualStrings("rules", entryAt(null, sections, "1").?.id);
    try std.testing.expectEqualStrings("menu_file", entryAt(null, sections, "2").?.id);
    for ([_][]const u8{ "", "0", "x", "99", "-1" }) |bad| {
        try std.testing.expect(entryAt(null, sections, bad) == null);
    }
}

test "Pager gives PAGE_LINES lines a page and then the remainder" {
    var built = Writer.Allocating.init(std.testing.allocator);
    defer built.deinit();
    for (0..PAGE_LINES + 3) |_| try built.writer.writeAll("a\n");
    const text = built.written();
    var pager = Pager.init(text);
    const first = pager.next().?;
    try std.testing.expectEqual(PAGE_LINES * 2, first.len);
    try std.testing.expect(pager.hasMore());
    try std.testing.expectEqualStrings("a\na\na\n", pager.next().?);
    try std.testing.expect(!pager.hasMore());
    try std.testing.expect(pager.next() == null);
}

test "Pager keeps a final line that has no newline" {
    var pager = Pager.init("one\ntwo");
    try std.testing.expectEqualStrings("one\ntwo", pager.next().?);
    try std.testing.expect(pager.next() == null);
}
