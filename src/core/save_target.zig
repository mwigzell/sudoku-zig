// SaveTarget: core's model of where the app's own file lives. See ADR-0026.
const std = @import("std");

/// The kind of place a save target lives in, as core reasons about it.
pub const Folder = enum {
    /// The default folder the app made for itself (`Sudoku/` under Documents or Downloads).
    default,
    /// The app's private data dir, beside `config.json`; the player does not browse it.
    data_dir,
    /// Anywhere the player chose, or a place the platform cannot classify.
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

    /// The file name the player sees: the locator's basename. Core's one place that
    /// derives a display name from a target.
    pub fn displayName(self: SaveTarget) []const u8 {
        return std.fs.path.basename(self.locator);
    }
};

test "SaveTarget carries a folder, locator and bound kind" {
    const target = SaveTarget{
        .folder = .default,
        .locator = "/home/user/Documents/Sudoku/game.sud",
        .bound_folder = null,
    };
    try std.testing.expectEqual(Folder.default, target.folder);
    try std.testing.expectEqualStrings("/home/user/Documents/Sudoku/game.sud", target.locator);
    try std.testing.expectEqual(@as(?Folder, null), target.bound_folder);
}

test "SaveTarget reports a bound file's kind when one is bound" {
    const target = SaveTarget{
        .folder = .data_dir,
        .locator = "game.sud",
        .bound_folder = .other,
    };
    try std.testing.expectEqual(Folder.data_dir, target.folder);
    try std.testing.expectEqual(Folder.other, target.bound_folder.?);
}

test "displayName is the locator's basename" {
    const target = SaveTarget{ .folder = .other, .locator = "/home/user/Documents/Sudoku/game.sud", .bound_folder = null };
    try std.testing.expectEqualStrings("game.sud", target.displayName());
}
