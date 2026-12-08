// FileSession: the one owner of write context and the current file name.
// Flows read it to decide overwrite questions and update it after writes.
const std = @import("std");
const file_policy = @import("../file_policy.zig");
const save_target = @import("../save_target.zig");

const SaveTarget = save_target.SaveTarget;

/// Longest current file name or path the session keeps.
pub const MAX_NAME_LEN = 4096;

pub const FileSession = struct {
    write_context: file_policy.WriteContext = .detached,
    /// Owns the current file's locator bytes; `current.locator` is a view into it.
    current_buf: [MAX_NAME_LEN]u8 = undefined,
    /// The file autosave follows: the real file's kind, its locator and the bound file's kind.
    /// Until a platform reports kinds, the file is `.other` with no bound kind.
    current: ?SaveTarget = null,

    /// The file autosave follows; null until something is opened, restored or written.
    /// The locator is re-pointed at this session's own buffer, so a copied session never dangles.
    pub fn currentFile(self: *const FileSession) ?SaveTarget {
        const held = self.current orelse return null;
        return SaveTarget.init(held.folder, self.current_buf[0..held.locator.len], held.bound_folder);
    }

    /// Replace the current file; a name too long to keep clears it. Until a platform reports
    /// a kind, the file is `.other` with no bound kind.
    pub fn setCurrentFile(self: *FileSession, target: ?SaveTarget) void {
        const value = target orelse {
            self.current = null;
            return;
        };
        if (value.locator.len == 0 or value.locator.len > self.current_buf.len) {
            self.current = null;
            return;
        }
        std.mem.copyForwards(u8, self.current_buf[0..value.locator.len], value.locator);
        const kept = self.current_buf[0..value.locator.len];
        self.current = SaveTarget.init(value.folder, kept, value.bound_folder);
    }

    /// Apply a lifecycle event to the write context.
    pub fn apply(self: *FileSession, event: file_policy.WriteContextEvent) void {
        self.write_context = file_policy.nextWriteContext(self.write_context, event);
    }

    /// Record a load that replaced the game: an opened file becomes the current file and later
    /// writes continue it; anything else detaches, so the next write onto an existing file asks first.
    pub fn noteLoad(self: *FileSession, load: Load) void {
        switch (load) {
            .new_game => self.apply(.new_game_success),
            .open => |target| {
                if (target) |t| self.setCurrentFile(t);
                self.apply(.open_success);
            },
            .open_unbound => {},
            .import => self.apply(.import_success),
            .paste => self.apply(.paste_success),
        }
    }
};

/// What replaced the game; `open` carries the opened file's target when the platform knows it.
pub const Load = union(enum) {
    new_game,
    open: ?SaveTarget,
    /// A file the platform keeps off the session: its name labels the game, the current file stays.
    open_unbound: []const u8,
    import,
    paste,
};

test "file session starts detached with no current file" {
    const session = FileSession{};
    try std.testing.expectEqual(file_policy.WriteContext.detached, session.write_context);
    try std.testing.expect(session.currentFile() == null);
}

test "file session keeps and clears the current file" {
    var session = FileSession{};
    session.setCurrentFile(SaveTarget.other("game.sud"));
    try std.testing.expectEqualStrings("game.sud", session.currentFile().?.locator);
    session.setCurrentFile(null);
    try std.testing.expect(session.currentFile() == null);
}

test "opening a file makes it the current file and continues it" {
    var session = FileSession{};
    session.noteLoad(.{ .open = SaveTarget.other("game.sud") });
    try std.testing.expectEqualStrings("game.sud", session.currentFile().?.locator);
    try std.testing.expectEqual(file_policy.WriteContext.continuation, session.write_context);
}

test "an unnamed open keeps the current file and still continues it" {
    var session = FileSession{};
    session.setCurrentFile(SaveTarget.other("old.sud"));
    session.noteLoad(.{ .open = null });
    try std.testing.expectEqualStrings("old.sud", session.currentFile().?.locator);
    try std.testing.expectEqual(file_policy.WriteContext.continuation, session.write_context);
}

test "new, import and paste keep the current file but detach from it" {
    for ([_]Load{ .new_game, .import, .paste }) |load| {
        var session = FileSession{};
        session.noteLoad(.{ .open = SaveTarget.other("game.sud") });
        session.noteLoad(load);
        try std.testing.expectEqualStrings("game.sud", session.currentFile().?.locator);
        try std.testing.expectEqual(file_policy.WriteContext.detached, session.write_context);
    }
}

test "file session follows write context events" {
    var session = FileSession{};
    session.apply(.open_success);
    try std.testing.expectEqual(file_policy.WriteContext.continuation, session.write_context);
    session.apply(.new_game_success);
    try std.testing.expectEqual(file_policy.WriteContext.detached, session.write_context);
}
