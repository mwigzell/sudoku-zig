// FileSession: the one owner of write context and the current file name.
// Flows read it to decide overwrite questions and update it after writes.
const std = @import("std");
const file_policy = @import("../file_policy.zig");
const save_handle = @import("../save_handle.zig");

const SaveHandle = save_handle.SaveHandle;

/// Longest current file name or path the session keeps.
pub const MAX_NAME_LEN = 4096;

/// One `SaveHandle` the session keeps. The bytes of the locator and of a media store uri are copied
/// into the slot so they outlive the call that carried them (the wire parse's arena is freed after
/// each call); `view` points the target back into them.
const Slot = struct {
    locator_buf: [MAX_NAME_LEN]u8 = undefined,
    uri_buf: [MAX_NAME_LEN]u8 = undefined,
    held: ?SaveHandle = null,

    /// Keep a copy of `target`; null, an empty locator, or a locator or uri too long to keep clears it.
    fn keep(self: *Slot, target: ?SaveHandle) void {
        self.held = null;
        const value = target orelse return;
        if (value.locator.len == 0 or value.locator.len > self.locator_buf.len) return;
        var kept = SaveHandle.init(self.locator_buf[0..value.locator.len], value.is_default);
        std.mem.copyForwards(u8, self.locator_buf[0..value.locator.len], value.locator);
        switch (value.scheme) {
            .path => {},
            .media_store => |uri| {
                if (uri.len > self.uri_buf.len) return;
                std.mem.copyForwards(u8, self.uri_buf[0..uri.len], uri);
                kept.scheme = .{ .media_store = self.uri_buf[0..uri.len] };
            },
        }
        self.held = kept;
    }

    /// The kept target, its bytes read from this slot.
    fn view(self: *const Slot) ?SaveHandle {
        const value = self.held orelse return null;
        var seen = SaveHandle.init(self.locator_buf[0..value.locator.len], value.is_default);
        switch (value.scheme) {
            .path => {},
            .media_store => |uri| seen.scheme = .{ .media_store = self.uri_buf[0..uri.len] },
        }
        return seen;
    }
};

pub const FileSession = struct {
    write_context: file_policy.WriteContext = .detached,
    /// The file autosave follows: its locator, scheme and whether it is the platform's default file.
    current: Slot = .{},
    /// The file a save flow is writing, named but not yet written: it becomes `current` when the
    /// write lands.
    pending: Slot = .{},

    /// The file autosave follows; null until something is opened, restored or written.
    pub fn currentFile(self: *const FileSession) ?SaveHandle {
        return self.current.view();
    }

    /// Replace the current file; a name too long to keep clears it.
    pub fn setCurrentFile(self: *FileSession, target: ?SaveHandle) void {
        self.current.keep(target);
    }

    /// The file a save flow is writing; null when none is named or its name was too long to keep.
    pub fn pendingFile(self: *const FileSession) ?SaveHandle {
        return self.pending.view();
    }

    /// Name the file a save flow is about to write.
    pub fn setPendingFile(self: *FileSession, target: ?SaveHandle) void {
        self.pending.keep(target);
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
    open: ?SaveHandle,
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
    session.setCurrentFile(SaveHandle.other("game.sud"));
    try std.testing.expectEqualStrings("game.sud", session.currentFile().?.locator);
    session.setCurrentFile(null);
    try std.testing.expect(session.currentFile() == null);
}

test "file session keeps a media store uri beside the locator" {
    var session = FileSession{};
    var uri_text = [_]u8{ 'c', 'o', 'n', 't', 'e', 'n', 't', ':', '/', '/', '4', '2' };
    session.setCurrentFile(SaveHandle.mediaStore("game.sud", &uri_text));
    // The caller's bytes are gone or reused; the session's copy stays.
    @memset(&uri_text, 'x');
    const current = session.currentFile().?;
    try std.testing.expectEqualStrings("game.sud", current.locator);
    try std.testing.expectEqualStrings("content://42", current.scheme.media_store);
}

test "opening a file makes it the current file and continues it" {
    var session = FileSession{};
    session.noteLoad(.{ .open = SaveHandle.other("game.sud") });
    try std.testing.expectEqualStrings("game.sud", session.currentFile().?.locator);
    try std.testing.expectEqual(file_policy.WriteContext.continuation, session.write_context);
}

test "an unnamed open keeps the current file and still continues it" {
    var session = FileSession{};
    session.setCurrentFile(SaveHandle.other("old.sud"));
    session.noteLoad(.{ .open = null });
    try std.testing.expectEqualStrings("old.sud", session.currentFile().?.locator);
    try std.testing.expectEqual(file_policy.WriteContext.continuation, session.write_context);
}

test "new, import and paste keep the current file but detach from it" {
    for ([_]Load{ .new_game, .import, .paste }) |load| {
        var session = FileSession{};
        session.noteLoad(.{ .open = SaveHandle.other("game.sud") });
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
