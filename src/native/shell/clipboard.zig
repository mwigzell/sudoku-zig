//! The terminal's one-slot clipboard: Copy fills it, Paste reads it. The terminal app has no
//! system clipboard, so nothing outside the app reaches the slot.
const std = @import("std");

/// One owned text slot; empty until Copy (or a test) stores something.
pub const Clipboard = struct {
    /// Owns the stored text.
    allocator: std.mem.Allocator,
    /// The stored text, or null when nothing was copied.
    text: ?[]u8 = null,

    /// An empty clipboard whose text will be allocated with `allocator`.
    pub fn init(allocator: std.mem.Allocator) Clipboard {
        return .{ .allocator = allocator };
    }

    /// Frees the stored text.
    pub fn deinit(self: *Clipboard) void {
        if (self.text) |old| self.allocator.free(old);
        self.text = null;
    }

    /// Replaces the stored text with a copy of `text`.
    pub fn set(self: *Clipboard, text: []const u8) error{OutOfMemory}!void {
        const copy = try self.allocator.dupe(u8, text);
        if (self.text) |old| self.allocator.free(old);
        self.text = copy;
    }

    /// The stored text, or null when the slot is empty; borrowed until the next `set` or `deinit`.
    pub fn get(self: *const Clipboard) ?[]const u8 {
        return self.text;
    }
};

test "a new clipboard is empty" {
    var clipboard = Clipboard.init(std.testing.allocator);
    defer clipboard.deinit();
    try std.testing.expect(clipboard.get() == null);
}

test "set stores a copy, and a second set replaces it without leaking" {
    var clipboard = Clipboard.init(std.testing.allocator);
    defer clipboard.deinit();

    var first = [_]u8{ 'a', 'b' };
    try clipboard.set(&first);
    first[0] = 'z';
    try std.testing.expectEqualStrings("ab", clipboard.get().?);

    try clipboard.set("cd");
    try std.testing.expectEqualStrings("cd", clipboard.get().?);
}
