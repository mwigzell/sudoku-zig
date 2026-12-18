// Per-front-end Help content: each front end owns its files, embedded from its own folder under
// src/; core fetches them by `FrontEnd` and content key.
const std = @import("std");
const FrontEnd = @import("../front_end.zig").FrontEnd;

/// A kind of content each front end supplies for itself.
pub const ContentKey = enum { help_controls };

const ascii_controls = @embedFile("../../native/ascii/help/game_controls.md");
const web_controls = @embedFile("../../wasm/help/game_controls.md");
const android_controls = @embedFile("../../android/help/game_controls.md");

/// The embedded Markdown `front_end` supplies for `key`, or null when it has no row for it.
pub fn content(front_end: FrontEnd, key: ContentKey) ?[]const u8 {
    return switch (key) {
        .help_controls => switch (front_end) {
            .ansi, .ascii => ascii_controls,
            .web => web_controls,
            .android => android_controls,
            .tui => null,
        },
    };
}

test "ansi shares the ascii Game Controls file" {
    try std.testing.expectEqualStrings(content(.ascii, .help_controls).?, content(.ansi, .help_controls).?);
}

test "tui has no Game Controls row yet" {
    try std.testing.expect(content(.tui, .help_controls) == null);
}

test "every front end with a row has non-empty Game Controls text" {
    for (std.enums.values(FrontEnd)) |front_end| {
        if (content(front_end, .help_controls)) |text| try std.testing.expect(text.len > 0);
    }
}
