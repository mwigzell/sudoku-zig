// Help Markdown renderer: one parse of a fixed subset, two outputs. HTML goes to web and Android,
// plain text to the terminal. Front ends show what this returns and carry no Markdown code.
const std = @import("std");
const logger = @import("../logger.zig");

const Writer = std.Io.Writer;
const log = logger.Logger(.help);

/// Output flavour of one render.
pub const Mode = enum { html, text };

/// One embedded image the renderer can inline: `path` is how the Markdown names it.
pub const Asset = struct {
    path: []const u8,
    mime: []const u8,
    bytes: []const u8,
};

/// Images available to a render; an image whose path is not listed shows its alt text.
pub const Assets = []const Asset;

const BOLD_MARK = "**";
const ITALIC_MARK = "*";
const HEADING_MARK = '#';
const MAX_HEADING_LEVEL: usize = 3;
const LIST_MARK = "- ";
const LINK_SCHEMES = [_][]const u8{ "https://", "http://" };

/// Which block the renderer has open between lines.
const Block = enum { none, paragraph, list };

/// Render `md` as HTML into `w`; text is escaped and each image becomes a `data:` URI.
pub fn renderHtml(md: []const u8, assets: Assets, w: *Writer) Writer.Error!void {
    try render(.html, md, assets, w);
}

/// Render `md` as plain text into `w`; markup is dropped and an image shows its alt text.
pub fn renderText(md: []const u8, w: *Writer) Writer.Error!void {
    try render(.text, md, &.{}, w);
}

fn render(mode: Mode, md: []const u8, assets: Assets, w: *Writer) Writer.Error!void {
    var open: Block = .none;
    var lines = std.mem.splitScalar(u8, md, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, " \t\r");
        try renderLine(mode, line, assets, &open, w);
    }
    try closeBlock(mode, &open, w);
}

fn renderLine(mode: Mode, line: []const u8, assets: Assets, open: *Block, w: *Writer) Writer.Error!void {
    if (line.len == 0) return closeBlock(mode, open, w);
    if (headingLevel(line)) |level| {
        try closeBlock(mode, open, w);
        return writeHeading(mode, level, line, assets, w);
    }
    if (std.mem.startsWith(u8, line, LIST_MARK)) {
        try openBlock(mode, .list, open, w);
        return writeItem(mode, line[LIST_MARK.len..], assets, w);
    }
    if (open.* == .paragraph) {
        try w.writeByte(' ');
    } else {
        try openBlock(mode, .paragraph, open, w);
    }
    try writeInline(mode, line, assets, w);
}

/// Heading depth of a `#`-prefixed line (1 to MAX_HEADING_LEVEL), or null when it is not one.
fn headingLevel(line: []const u8) ?usize {
    var level: usize = 0;
    while (level < line.len and line[level] == HEADING_MARK) level += 1;
    if (level == 0 or level > MAX_HEADING_LEVEL) return null;
    if (level >= line.len or line[level] != ' ') return null;
    return level;
}

fn writeHeading(mode: Mode, level: usize, line: []const u8, assets: Assets, w: *Writer) Writer.Error!void {
    const title = line[level + 1 ..];
    switch (mode) {
        .html => try w.print("<h{d}>", .{level}),
        .text => {},
    }
    try writeInline(mode, title, assets, w);
    switch (mode) {
        .html => try w.print("</h{d}>\n", .{level}),
        .text => try w.writeAll("\n\n"),
    }
}

fn writeItem(mode: Mode, text: []const u8, assets: Assets, w: *Writer) Writer.Error!void {
    try w.writeAll(if (mode == .html) "<li>" else LIST_MARK);
    try writeInline(mode, text, assets, w);
    try w.writeAll(if (mode == .html) "</li>\n" else "\n");
}

fn openBlock(mode: Mode, block: Block, open: *Block, w: *Writer) Writer.Error!void {
    if (open.* == block) return;
    try closeBlock(mode, open, w);
    open.* = block;
    if (mode != .html) return;
    try w.writeAll(if (block == .list) "<ul>\n" else "<p>");
}

fn closeBlock(mode: Mode, open: *Block, w: *Writer) Writer.Error!void {
    const was = open.*;
    open.* = .none;
    switch (mode) {
        .html => switch (was) {
            .none => {},
            .paragraph => try w.writeAll("</p>\n"),
            .list => try w.writeAll("</ul>\n"),
        },
        .text => switch (was) {
            .none => {},
            .paragraph => try w.writeAll("\n\n"),
            .list => try w.writeByte('\n'),
        },
    }
}

/// A `[label](target)` span; `len` counts every byte it occupies in the source.
const Link = struct {
    label: []const u8,
    target: []const u8,
    len: usize,

    fn parse(src: []const u8) ?Link {
        if (src.len == 0 or src[0] != '[') return null;
        const label_end = std.mem.indexOf(u8, src, "](") orelse return null;
        const target_start = label_end + 2;
        const close = std.mem.indexOfScalarPos(u8, src, target_start, ')') orelse return null;
        return .{
            .label = src[1..label_end],
            .target = src[target_start..close],
            .len = close + 1,
        };
    }
};

fn writeInline(mode: Mode, text: []const u8, assets: Assets, w: *Writer) Writer.Error!void {
    var i: usize = 0;
    while (i < text.len) {
        const rest = text[i..];
        if (try writeSpan(mode, rest, assets, w)) |used| {
            i += used;
        } else {
            try writeChar(mode, rest[0], w);
            i += 1;
        }
    }
}

/// Write the emphasis, image or link that starts `rest`; returns its source length, or null.
fn writeSpan(mode: Mode, rest: []const u8, assets: Assets, w: *Writer) Writer.Error!?usize {
    if (try writeEmphasis(mode, rest, BOLD_MARK, "strong", assets, w)) |n| return n;
    if (try writeEmphasis(mode, rest, ITALIC_MARK, "em", assets, w)) |n| return n;
    if (std.mem.startsWith(u8, rest, "!")) {
        const link = Link.parse(rest[1..]) orelse return null;
        try writeImage(mode, link, assets, w);
        return link.len + 1;
    }
    const link = Link.parse(rest) orelse return null;
    try writeLink(mode, link, assets, w);
    return link.len;
}

fn writeEmphasis(
    mode: Mode,
    rest: []const u8,
    mark: []const u8,
    tag: []const u8,
    assets: Assets,
    w: *Writer,
) Writer.Error!?usize {
    if (!std.mem.startsWith(u8, rest, mark)) return null;
    const body = rest[mark.len..];
    const end = std.mem.indexOf(u8, body, mark) orelse return null;
    if (end == 0) return null;
    if (mode == .html) try w.print("<{s}>", .{tag});
    try writeInline(mode, body[0..end], assets, w);
    if (mode == .html) try w.print("</{s}>", .{tag});
    return end + 2 * mark.len;
}

fn writeLink(mode: Mode, link: Link, assets: Assets, w: *Writer) Writer.Error!void {
    if (mode == .html and isSafeUrl(link.target)) {
        try w.writeAll("<a href=\"");
        try writeEscaped(link.target, w);
        try w.writeAll("\" rel=\"noopener\">");
        try writeInline(mode, link.label, assets, w);
        return w.writeAll("</a>");
    }
    try writeInline(mode, link.label, assets, w);
    if (mode == .text and isSafeUrl(link.target)) try w.print(" ({s})", .{link.target});
}

/// Only web links are followed; anything else (`javascript:`, `data:`) shows as plain label text.
fn isSafeUrl(url: []const u8) bool {
    for (LINK_SCHEMES) |scheme| {
        if (std.mem.startsWith(u8, url, scheme)) return true;
    }
    return false;
}

fn writeImage(mode: Mode, link: Link, assets: Assets, w: *Writer) Writer.Error!void {
    const asset = if (mode == .html) findAsset(assets, link.target) else null;
    if (asset) |found| {
        try w.writeAll("<img alt=\"");
        try writeEscaped(link.label, w);
        try w.print("\" src=\"data:{s};base64,", .{found.mime});
        try std.base64.standard.Encoder.encodeWriter(w, found.bytes);
        return w.writeAll("\">");
    }
    if (mode == .html) log.warn("help image not embedded: {s}", .{link.target});
    try writeChars(mode, link.label, w);
}

fn findAsset(assets: Assets, path: []const u8) ?Asset {
    for (assets) |asset| {
        if (std.mem.eql(u8, asset.path, path)) return asset;
    }
    return null;
}

fn writeChars(mode: Mode, text: []const u8, w: *Writer) Writer.Error!void {
    for (text) |c| try writeChar(mode, c, w);
}

fn writeChar(mode: Mode, c: u8, w: *Writer) Writer.Error!void {
    switch (mode) {
        .html => try writeEscapedByte(c, w),
        .text => try w.writeByte(c),
    }
}

fn writeEscaped(text: []const u8, w: *Writer) Writer.Error!void {
    for (text) |c| try writeEscapedByte(c, w);
}

fn writeEscapedByte(c: u8, w: *Writer) Writer.Error!void {
    switch (c) {
        '&' => try w.writeAll("&amp;"),
        '<' => try w.writeAll("&lt;"),
        '>' => try w.writeAll("&gt;"),
        '"' => try w.writeAll("&quot;"),
        '\'' => try w.writeAll("&#39;"),
        else => try w.writeByte(c),
    }
}

const Rendered = struct {
    aw: Writer.Allocating,

    fn html(md: []const u8, assets: Assets) !Rendered {
        var aw = Writer.Allocating.init(std.testing.allocator);
        errdefer aw.deinit();
        try renderHtml(md, assets, &aw.writer);
        return .{ .aw = aw };
    }

    fn text(md: []const u8) !Rendered {
        var aw = Writer.Allocating.init(std.testing.allocator);
        errdefer aw.deinit();
        try renderText(md, &aw.writer);
        return .{ .aw = aw };
    }

    fn deinit(self: *Rendered) void {
        self.aw.deinit();
    }

    fn written(self: *Rendered) []const u8 {
        return self.aw.written();
    }
};

fn expectHtml(md: []const u8, expected: []const u8) !void {
    var out = try Rendered.html(md, &.{});
    defer out.deinit();
    try std.testing.expectEqualStrings(expected, out.written());
}

fn expectText(md: []const u8, expected: []const u8) !void {
    var out = try Rendered.text(md);
    defer out.deinit();
    try std.testing.expectEqualStrings(expected, out.written());
}

test "html: headings by level" {
    try expectHtml("# One\n## Two\n### Three", "<h1>One</h1>\n<h2>Two</h2>\n<h3>Three</h3>\n");
}

test "html: a line of #### is not a heading" {
    try expectHtml("#### Four", "<p>#### Four</p>\n");
}

test "html: lines join into one paragraph, a blank line starts the next" {
    try expectHtml("one\ntwo\n\nthree", "<p>one two</p>\n<p>three</p>\n");
}

test "html: list items" {
    try expectHtml("- a\n- b", "<ul>\n<li>a</li>\n<li>b</li>\n</ul>\n");
}

test "html: bold and italic, nested" {
    try expectHtml("**bold *both* done**", "<p><strong>bold <em>both</em> done</strong></p>\n");
}

test "html: unclosed emphasis stays literal" {
    try expectHtml("2 * 3", "<p>2 * 3</p>\n");
}

test "html: web link" {
    const expected = "<p><a href=\"https://x.org/a?b=1&amp;c=2\" rel=\"noopener\">site</a></p>\n";
    try expectHtml("[site](https://x.org/a?b=1&c=2)", expected);
}

test "html: unsafe link scheme shows its label only" {
    try expectHtml("[hi](javascript:x)", "<p>hi</p>\n");
}

test "html: text is escaped" {
    try expectHtml("<b>&\"'", "<p>&lt;b&gt;&amp;&quot;&#39;</p>\n");
}

test "html: image is inlined as a data uri" {
    const assets = [_]Asset{.{ .path = "a.png", .mime = "image/png", .bytes = "hi" }};
    var out = try Rendered.html("![The \"board\"](a.png)", &assets);
    defer out.deinit();
    const expected = "<p><img alt=\"The &quot;board&quot;\" src=\"data:image/png;base64,aGk=\"></p>\n";
    try std.testing.expectEqualStrings(expected, out.written());
}

test "html: image that is not embedded shows its alt text" {
    try expectHtml("![the board](missing.png)", "<p>the board</p>\n");
}

test "text: headings, paragraph and list drop markup" {
    const md = "# Title\nSome **bold** text.\n\n- a\n- *b*";
    try expectText(md, "Title\n\nSome bold text.\n\n- a\n- b\n\n");
}

test "text: link keeps its address, image its alt text" {
    try expectText("[site](https://x.org) ![pic](p.png)", "site (https://x.org) pic\n\n");
}
