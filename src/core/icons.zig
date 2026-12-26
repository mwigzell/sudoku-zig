// icons: the pictures behind core's icon ids, as vector shapes any front end can draw.
// Each icon is the content of a 24x24 stroke-only SVG (`fill: none; stroke: currentColor; stroke-width: 2;
// round joins and caps`); a front end that cannot draw SVG ignores it and shows the row's label.
const std = @import("std");

/// One icon: its id and its shapes as SVG elements for a 24x24 viewBox.
pub const Icon = struct {
    /// Stable name of the icon, for a front end that draws its own picture instead.
    id: []const u8,
    /// SVG elements (`<path>`, `<rect>`) that make up the picture.
    shapes: []const u8,
};

/// Clear: an eraser.
pub const eraser = Icon{
    .id = "eraser",
    .shapes = "<path d=\"M20 20H9L3.5 14.5a2 2 0 0 1 0-2.8L12 3.2a2 2 0 0 1 2.8 0L20 8.4a2 2 0 0 1 0 2.8L11 20\"/>" ++
        "<path d=\"M7.5 9.5l7 7\"/>",
};

/// Undo: an arrow curving back to the left.
pub const undo = Icon{
    .id = "undo",
    .shapes = "<path d=\"M9 14L4 9l5-5\"/><path d=\"M4 9h10a6 6 0 0 1 0 12h-3\"/>",
};

/// Redo: an arrow curving forward to the right.
pub const redo = Icon{
    .id = "redo",
    .shapes = "<path d=\"M15 14l5-5-5-5\"/><path d=\"M20 9H10a6 6 0 0 0 0 12h3\"/>",
};

/// Pencil mode: a pencil.
pub const pencil = Icon{
    .id = "pencil",
    .shapes = "<path d=\"M4 20l1-5L16.5 3.5a2.1 2.1 0 0 1 3 3L8 18z\"/><path d=\"M14.5 5.5l3 3\"/>",
};

/// Auto Pencil: the pencil with a spark beside its tip, for marks that fill themselves.
pub const auto_pencil = Icon{
    .id = "auto_pencil",
    .shapes = "<path d=\"M4 20l1-5L16.5 3.5a2.1 2.1 0 0 1 3 3L8 18z\"/><path d=\"M14.5 5.5l3 3\"/>" ++
        "<path d=\"M5 2v4M3 4h4\"/>",
};

/// Hint: a light bulb.
pub const bulb = Icon{
    .id = "bulb",
    .shapes = "<path d=\"M9 18h6\"/><path d=\"M10 21h4\"/>" ++
        "<path d=\"M12 3a6 6 0 0 0-3.5 10.9c.6.5 1 1.2 1 2.1h5c0-.9.4-1.6 1-2.1A6 6 0 0 0 12 3z\"/>",
};

/// Show Region: the region of the centre cell E5 on a 9-cell scale of 2 units a cell: its 3x3 box, and the
/// row and column running out of it as arms of 3 cells (6 units) each.
pub const region = Icon{
    .id = "region",
    .shapes = "<rect x=\"9\" y=\"9\" width=\"6\" height=\"6\"/>" ++
        "<path d=\"M3 12h6M15 12h6M12 3v6M12 15v6\"/>",
};

test "every icon has an id and drawable shapes" {
    inline for (.{ eraser, undo, redo, pencil, auto_pencil, bulb, region }) |icon| {
        try std.testing.expect(icon.id.len > 0);
        try std.testing.expect(std.mem.startsWith(u8, icon.shapes, "<"));
    }
}
