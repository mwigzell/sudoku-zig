// SaveTarget: core's model of where the app's own file lives. See ADR-0026.
const std = @import("std");

/// The kind of place a save target lives in, as core reasons about it.
pub const Folder = enum {
    /// The default folder the app made for itself (`Sudoku/` under Documents or Downloads).
    default,
    /// The app's private data dir, beside `config.json`; the player does not browse it.
    data_dir,
    /// Anywhere the player chose, or a place the platform cannot classify. On web a picked file
    /// is `other` unless its name is the default name: the browser never reveals the folder.
    other,
};

/// How the platform reaches the file; core never looks inside.
pub const Scheme = union(enum) {
    /// The locator is a path or file name (native, web).
    path,
    /// Android media store: the payload is the file's Uri, opaque to core.
    media_store: []const u8,
};

/// JSON member names for a target's scheme, shared by `config.json` and the host wire.
/// Member naming the scheme.
pub const SCHEME_KEY = "scheme";
/// Member holding a media store target's Uri.
pub const URI_KEY = "uri";
const SCHEME_PATH = "path";
const SCHEME_MEDIA_STORE = "media_store";

/// Where the app's own file lives: the file the app saves to and restores from.
/// Core does no I/O, so it cannot learn a file's folder from its path: the platform
/// classifies the place and reports the kind, and core holds the kind and applies the rules.
pub const SaveTarget = struct {
    /// Which kind of place the real file lives in.
    folder: Folder,
    /// Opaque to core: what the platform uses to find the file (a path or a Uri).
    locator: []const u8,
    /// Kind of the bound file beside it; null when there is none.
    bound_folder: ?Folder,
    /// How the platform reaches the file; `path` unless a platform says otherwise.
    scheme: Scheme = .path,

    /// Writes the `scheme` member, and `uri` for a media store, into the object `jw` has open.
    /// The one spelling of a scheme in `config.json` and on the wire.
    pub fn writeSchemeMembers(self: SaveTarget, jw: *std.json.Stringify) std.Io.Writer.Error!void {
        try jw.objectField(SCHEME_KEY);
        switch (self.scheme) {
            .path => try jw.write(SCHEME_PATH),
            .media_store => |uri| {
                try jw.write(SCHEME_MEDIA_STORE);
                try jw.objectField(URI_KEY);
                try jw.write(uri);
            },
        }
    }

    /// The wire object: folder, locator, bound kind, then the scheme members.
    pub fn jsonStringify(self: SaveTarget, jw: *std.json.Stringify) std.Io.Writer.Error!void {
        try jw.beginObject();
        try jw.objectField("folder");
        try jw.write(self.folder);
        try jw.objectField("locator");
        try jw.write(self.locator);
        try jw.objectField("bound_folder");
        try jw.write(self.bound_folder);
        try self.writeSchemeMembers(jw);
        try jw.endObject();
    }

    /// The scheme an object's members name; a missing or unknown `scheme` is `path`. A media
    /// store's uri is duplicated with `gpa` and owned by the caller.
    pub fn readScheme(gpa: std.mem.Allocator, object: std.json.ObjectMap) error{OutOfMemory}!Scheme {
        const tag = object.get(SCHEME_KEY);
        const uri = object.get(URI_KEY);
        const tag_text = if (tag != null and tag.? == .string) tag.?.string else null;
        const uri_text = if (uri != null and uri.? == .string) uri.?.string else null;
        return switch (fromWire(tag_text, uri_text)) {
            .path => .path,
            .media_store => |borrowed| .{ .media_store = try gpa.dupe(u8, borrowed) },
        };
    }

    /// The scheme the wire members `scheme` and `uri` name, borrowing `uri`. The one place that
    /// decides which pairs mean what: anything but `media_store` with a uri is `path`.
    pub fn fromWire(tag: ?[]const u8, uri: ?[]const u8) Scheme {
        const name = tag orelse return .path;
        if (!std.mem.eql(u8, name, SCHEME_MEDIA_STORE)) return .path;
        const value = uri orelse return .path;
        return .{ .media_store = value };
    }

    /// The one place a target is built: a place of `folder` kind, the platform's `locator` in it,
    /// and the kind of the bound file beside it (null when there is none).
    pub fn init(folder: Folder, locator: []const u8, bound_folder: ?Folder) SaveTarget {
        return .{ .folder = folder, .locator = locator, .bound_folder = bound_folder };
    }

    /// An Android media store target: `locator` is the file's name, `uri` how to open it.
    pub fn mediaStore(locator: []const u8, uri: []const u8) SaveTarget {
        var target = other(locator);
        target.scheme = .{ .media_store = uri };
        return target;
    }

    /// The same target reached through `scheme`.
    pub fn withScheme(self: SaveTarget, scheme: Scheme) SaveTarget {
        var target = self;
        target.scheme = scheme;
        return target;
    }

    /// A target in an unclassified place with no bound file: the safe kind core holds until a
    /// platform reports one.
    pub fn other(locator: []const u8) SaveTarget {
        return init(.other, locator, null);
    }

    /// The file name the player sees: the locator's basename. Core's one place that
    /// derives a display name from a target.
    pub fn displayName(self: SaveTarget) []const u8 {
        return std.fs.path.basename(self.locator);
    }

    /// The folder kind of the file the player sees: the bound file's when bound, else the
    /// real file's.
    pub fn visibleFolder(self: SaveTarget) Folder {
        return self.bound_folder orelse self.folder;
    }
};

test "SaveTarget carries a folder, locator and bound kind" {
    const target = SaveTarget.init(.default, "/home/user/Documents/Sudoku/game.sud", null);
    try std.testing.expectEqual(Folder.default, target.folder);
    try std.testing.expectEqualStrings("/home/user/Documents/Sudoku/game.sud", target.locator);
    try std.testing.expectEqual(@as(?Folder, null), target.bound_folder);
}

test "SaveTarget reports a bound file's kind when one is bound" {
    const target = SaveTarget.init(.data_dir, "game.sud", .other);
    try std.testing.expectEqual(Folder.data_dir, target.folder);
    try std.testing.expectEqual(Folder.other, target.bound_folder.?);
}

test "displayName is the locator's basename" {
    const target = SaveTarget.other("/home/user/Documents/Sudoku/game.sud");
    try std.testing.expectEqualStrings("game.sud", target.displayName());
}

test "other is the safe kind with the locator untouched and no bound file" {
    const target = SaveTarget.other("/docs/game.sud");
    try std.testing.expectEqual(Folder.other, target.folder);
    try std.testing.expectEqualStrings("/docs/game.sud", target.locator);
    try std.testing.expectEqual(@as(?Folder, null), target.bound_folder);
}

test "visibleFolder is the bound kind when bound, else the real kind" {
    const bound_other = SaveTarget.init(.data_dir, "sudoku.sud", .other);
    const bound_default = SaveTarget.init(.data_dir, "sudoku.sud", .default);
    const unbound = SaveTarget.init(.default, "sudoku.sud", null);
    try std.testing.expectEqual(Folder.other, bound_other.visibleFolder());
    try std.testing.expectEqual(Folder.default, bound_default.visibleFolder());
    try std.testing.expectEqual(Folder.default, unbound.visibleFolder());
}
