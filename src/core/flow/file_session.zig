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

/// Whether two handles are shown as the same file: both none, or the same display name. A platform may
/// spell one file's locator differently before and after a write; what the player sees is the name.
fn sameFile(a: ?SaveHandle, b: ?SaveHandle) bool {
    const first = a orelse return b == null;
    const second = b orelse return false;
    return std.mem.eql(u8, first.displayName(), second.displayName());
}

pub const FileSession = struct {
    write_context: file_policy.WriteContext = .detached,
    /// The file autosave follows: its locator, scheme and whether it is the platform's default file.
    current: Slot = .{},
    /// The file a save flow is writing, named but not yet written: it becomes `current` when the
    /// write lands.
    pending: Slot = .{},
    /// True while the game holds changes no write or load has covered; the guards read it.
    dirty: bool = false,
    /// How many times the current file became a different one; a flow that shows the game compares it with the
    /// count at its last show to learn the file moved since (a write bound the game to a file).
    rebinds: u32 = 0,

    /// The file autosave follows; null until something is opened, restored or written.
    pub fn saveHandle(self: *const FileSession) ?SaveHandle {
        return self.current.view();
    }

    /// Replace the current file; a name too long to keep clears it.
    pub fn setSaveHandle(self: *FileSession, target: ?SaveHandle) void {
        // Compared before the slot is overwritten: the held handle points into the slot's own buffer.
        if (!sameFile(self.current.view(), target)) self.rebinds +%= 1;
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

    /// Apply a lifecycle event to the write context; every event is a write or a load that landed, so it
    /// also leaves the game clean.
    pub fn apply(self: *FileSession, event: file_policy.WriteContextEvent) void {
        self.write_context = file_policy.nextWriteContext(self.write_context, event);
        self.markClean();
    }

    /// Whether the game has changes that were never written. Core-only state, not saved data.
    pub fn isDirty(self: *const FileSession) bool {
        return self.dirty;
    }

    /// Record that the game changed since it was last written or loaded.
    pub fn markDirty(self: *FileSession) void {
        self.dirty = true;
    }

    /// Record that the game matches what was last written or loaded.
    pub fn markClean(self: *FileSession) void {
        self.dirty = false;
    }

    /// Record a load that replaced the game: an opened file becomes the current file and later
    /// writes continue it; a new game keeps the current file but detaches from it. A name-only open, an import
    /// and a paste unbind the old file, so the game is unsaved until a write binds one.
    pub fn noteLoad(self: *FileSession, load: Load) void {
        switch (load) {
            .new_game => self.apply(.new_game_success),
            .open => |target| {
                if (target) |t| self.setSaveHandle(t);
                self.apply(.open_success);
            },
            .open_unbound => self.unbind(.open_unbound_success),
            .import => self.unbind(.import_success),
            .paste => self.unbind(.paste_success),
        }
    }

    /// Drop the current file, then apply the load's event: the game belongs to no file.
    fn unbind(self: *FileSession, event: file_policy.WriteContextEvent) void {
        self.setSaveHandle(null);
        self.apply(event);
    }
};

/// What replaced the game; `open` carries the opened file's target when the platform knows it.
pub const Load = union(enum) {
    new_game,
    open: ?SaveHandle,
    /// A file the platform keeps off the session: its name labels the game, and the old current file is dropped.
    open_unbound: []const u8,
    import,
    paste,
};

test "file session starts detached with no current file" {
    const session = FileSession{};
    try std.testing.expectEqual(file_policy.WriteContext.detached, session.write_context);
    try std.testing.expect(session.saveHandle() == null);
}

test "file session keeps and clears the current file" {
    var session = FileSession{};
    session.setSaveHandle(SaveHandle.other("game.sud"));
    try std.testing.expectEqualStrings("game.sud", session.saveHandle().?.locator);
    session.setSaveHandle(null);
    try std.testing.expect(session.saveHandle() == null);
}

test "file session keeps a media store uri beside the locator" {
    var session = FileSession{};
    var uri_text = [_]u8{ 'c', 'o', 'n', 't', 'e', 'n', 't', ':', '/', '/', '4', '2' };
    session.setSaveHandle(SaveHandle.mediaStore("game.sud", &uri_text));
    // The caller's bytes are gone or reused; the session's copy stays.
    @memset(&uri_text, 'x');
    const current = session.saveHandle().?;
    try std.testing.expectEqualStrings("game.sud", current.locator);
    try std.testing.expectEqualStrings("content://42", current.scheme.media_store);
}

test "opening a file makes it the current file and continues it" {
    var session = FileSession{};
    session.noteLoad(.{ .open = SaveHandle.other("game.sud") });
    try std.testing.expectEqualStrings("game.sud", session.saveHandle().?.locator);
    try std.testing.expectEqual(file_policy.WriteContext.continuation, session.write_context);
}

test "an unnamed open keeps the current file and still continues it" {
    var session = FileSession{};
    session.setSaveHandle(SaveHandle.other("old.sud"));
    session.noteLoad(.{ .open = null });
    try std.testing.expectEqualStrings("old.sud", session.saveHandle().?.locator);
    try std.testing.expectEqual(file_policy.WriteContext.continuation, session.write_context);
}

test "a new game keeps the current file but detaches from it" {
    var session = FileSession{};
    session.noteLoad(.{ .open = SaveHandle.other("game.sud") });
    session.noteLoad(.new_game);
    try std.testing.expectEqualStrings("game.sud", session.saveHandle().?.locator);
    try std.testing.expectEqual(file_policy.WriteContext.detached, session.write_context);
}

test "a name-only open, import and paste unbind the current file and detach" {
    for ([_]Load{ .{ .open_unbound = "a.sud" }, .import, .paste }) |load| {
        var session = FileSession{};
        session.noteLoad(.{ .open = SaveHandle.other("game.sud") });
        session.noteLoad(load);
        try std.testing.expect(session.saveHandle() == null);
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

test "a new session is clean and marking dirties it until a write event clears it" {
    var session = FileSession{};
    try std.testing.expect(!session.isDirty());
    session.markDirty();
    try std.testing.expect(session.isDirty());
    session.apply(.save_success);
    try std.testing.expect(!session.isDirty());
}

test "every load clears the dirty flag, including a file kept off the session" {
    const loads = [_]Load{ .new_game, .{ .open = null }, .{ .open_unbound = "a.sud" }, .import, .paste };
    for (loads) |load| {
        var session = FileSession{};
        session.markDirty();
        session.noteLoad(load);
        try std.testing.expect(!session.isDirty());
    }
}
