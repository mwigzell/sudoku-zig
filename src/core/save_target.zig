// SaveTarget: core's model of where the app's own file lives. See ADR-0026.
const std = @import("std");

/// How the platform reaches the file; core never looks inside.
pub const Scheme = union(enum) {
    /// The locator is a path or file name (native, web).
    path,
    /// Android media store: the payload is the file's Uri, opaque to core.
    media_store: []const u8,
};

/// JSON member names for a target, shared by `config.json` and the host wire.
/// Member holding the target's locator.
pub const LOCATOR_KEY = "locator";
/// Member saying whether the target is the platform's default file.
pub const IS_DEFAULT_KEY = "is_default";
/// Member naming the scheme.
pub const SCHEME_KEY = "scheme";
/// Member holding a media store target's Uri.
pub const URI_KEY = "uri";
const SCHEME_PATH = "path";
const SCHEME_MEDIA_STORE = "media_store";

/// Where the app's own file lives: the file the app saves to and restores from.
/// Core does no I/O, so it cannot learn anything about a file from its locator: the platform that
/// builds a target says whether it is the platform's own default file, and core carries that.
pub const SaveTarget = struct {
    /// Opaque to core: what the platform uses to find the file (a path or a name).
    locator: []const u8,
    /// True when the platform built this target as its own default file; the replace policy reads it.
    is_default: bool,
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

    /// The wire object: locator, default flag, then the scheme members.
    pub fn jsonStringify(self: SaveTarget, jw: *std.json.Stringify) std.Io.Writer.Error!void {
        try jw.beginObject();
        try jw.objectField(LOCATOR_KEY);
        try jw.write(self.locator);
        try jw.objectField(IS_DEFAULT_KEY);
        try jw.write(self.is_default);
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

    /// The one place a target is built: the platform's `locator` and whether it is the platform's
    /// own default file.
    pub fn init(locator: []const u8, is_default: bool) SaveTarget {
        return .{ .locator = locator, .is_default = is_default };
    }

    /// The platform's own default file at `locator`.
    pub fn defaultFile(locator: []const u8) SaveTarget {
        return init(locator, true);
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

    /// A file that is not the platform's default: one the player chose, or one a platform has not
    /// classified.
    pub fn other(locator: []const u8) SaveTarget {
        return init(locator, false);
    }

    /// The file name the player sees: the locator's basename. Core's one place that
    /// derives a display name from a target.
    pub fn displayName(self: SaveTarget) []const u8 {
        return std.fs.path.basename(self.locator);
    }
};

test "SaveTarget carries a locator and whether it is the platform's default" {
    const target = SaveTarget.defaultFile("/home/user/.local/share/sudoku/sudoku.sud");
    try std.testing.expectEqualStrings("/home/user/.local/share/sudoku/sudoku.sud", target.locator);
    try std.testing.expect(target.is_default);
}

test "other is not the default and leaves the locator untouched" {
    const target = SaveTarget.other("/docs/game.sud");
    try std.testing.expectEqualStrings("/docs/game.sud", target.locator);
    try std.testing.expect(!target.is_default);
}

test "displayName is the locator's basename" {
    const target = SaveTarget.other("/home/user/Documents/Sudoku/game.sud");
    try std.testing.expectEqualStrings("game.sud", target.displayName());
}
