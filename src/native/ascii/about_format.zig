// Native About acknowledgement text — the core About lines as plain text.
const std = @import("std");
const about = @import("../../core/about.zig");
const build_info = @import("../../build_info.zig");

/// Multi-line About text for the native acknowledgement: logo, summary, copyright, licence.
/// Caller owns the returned slice.
pub fn formatNativeText(allocator: std.mem.Allocator) ![]u8 {
    const info = about.get(build_info.debug_build);
    return std.mem.join(allocator, "\n", &.{
        info.logo[0],
        info.logo[1],
        info.logo[2],
        info.summary,
        info.copyright,
        info.licence,
    });
}

test "formatNativeText includes logo summary copyright licence" {
    const text = try formatNativeText(std.testing.allocator);
    defer std.testing.allocator.free(text);
    try std.testing.expect(std.mem.indexOf(u8, text, about.logo_lines[0]) != null);
    try std.testing.expect(std.mem.indexOf(u8, text, about.summaryLine(build_info.debug_build)) != null);
    try std.testing.expect(std.mem.indexOf(u8, text, about.copyright_line) != null);
    try std.testing.expect(std.mem.indexOf(u8, text, about.licence) != null);
}
