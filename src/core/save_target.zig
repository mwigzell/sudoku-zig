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

    /// The one place a target is built: a place of `folder` kind, the platform's `locator` in it,
    /// and the kind of the bound file beside it (null when there is none).
    pub fn init(folder: Folder, locator: []const u8, bound_folder: ?Folder) SaveTarget {
        return .{ .folder = folder, .locator = locator, .bound_folder = bound_folder };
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
