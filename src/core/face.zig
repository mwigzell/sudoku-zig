// Face: the words and pictures core owns for one command or setting row.
// Front ends draw a Face; none of them writes its own label, accessible name or Help link.
const std = @import("std");
const Icon = @import("icons.zig").Icon;

/// What a row looks like to the player. Only `label` is required.
pub const Face = struct {
    /// The visible word, also the tooltip.
    label: []const u8,
    /// The word the player types at the terminal; null for a row that is not typed (a setting).
    typed: ?[]const u8,
    /// Icon (id and vector shapes) a front end draws; null when the row has no icon.
    icon: ?Icon,
    /// Accessible name when it must say more than the label; null means the label.
    aria: ?[]const u8,
    /// Id of the Help catalog entry that explains the row; null when it has none.
    help: ?[]const u8,

    /// The optional parts of a Face; each field left out is null.
    pub const Extras = struct {
        typed: ?[]const u8 = null,
        icon: ?Icon = null,
        aria: ?[]const u8 = null,
        help: ?[]const u8 = null,
    };

    /// A face showing `label`, with whichever `extras` the row has.
    pub fn init(label: []const u8, extras: Extras) Face {
        return .{
            .label = label,
            .typed = extras.typed,
            .icon = extras.icon,
            .aria = extras.aria,
            .help = extras.help,
        };
    }

    /// The accessible name: `aria` when the row has one, else the label.
    pub fn ariaName(self: Face) []const u8 {
        return self.aria orelse self.label;
    }
};

test "a face with no extras has only its label" {
    const face = Face.init("Show Region", .{});
    try std.testing.expectEqualStrings("Show Region", face.label);
    try std.testing.expectEqual(@as(?[]const u8, null), face.typed);
    try std.testing.expectEqual(@as(?Icon, null), face.icon);
    try std.testing.expectEqual(@as(?[]const u8, null), face.help);
}

test "the accessible name defaults to the label and yields to aria" {
    const plain = Face.init("Hint", .{});
    try std.testing.expectEqualStrings("Hint", plain.ariaName());
    const spoken = Face.init("Clear", .{ .aria = "Clear selected cell" });
    try std.testing.expectEqualStrings("Clear selected cell", spoken.ariaName());
}
