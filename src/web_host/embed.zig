//! Compile-time `@embedFile` payloads for the loopback web shell (`build.zig` must emit artifacts first).
const std = @import("std");

/// Shipped wasm module (`artifact.wasm` on the wire).
pub const wasm_bytes: []const u8 = @embedFile("../wasm/artifacts/artifact.wasm");
/// HTML entry loaded at `/`.
pub const page_html: []const u8 = @embedFile("../wasm/artifacts/page.html");

/// One JavaScript module the host serves.
/// `path`: the URL it is served at. `body`: its embedded bytes.
pub const JsModule = struct {
    path: []const u8,
    body: []const u8,
};

/// Every embedded JS module: adding a module to the page is one row here (router, tests read this list).
pub const js_modules = [_]JsModule{
    .{ .path = "/glue.js", .body = @embedFile("../wasm/artifacts/glue.js") },
    .{ .path = "/gen/gen_client.js", .body = @embedFile("../wasm/gen/gen_client.js") },
    .{ .path = "/gen_worker.js", .body = @embedFile("../wasm/artifacts/gen_worker.js") },
    .{ .path = "/app_boot.js", .body = @embedFile("../wasm/app_boot.js") },
    .{ .path = "/app_wire.js", .body = @embedFile("../wasm/app_wire.js") },
    .{ .path = "/status_bar.js", .body = @embedFile("../wasm/status_bar.js") },
    .{ .path = "/second_tick.js", .body = @embedFile("../wasm/second_tick.js") },
    .{ .path = "/stopwatch_label.js", .body = @embedFile("../wasm/stopwatch_label.js") },
    .{ .path = "/play_pad.js", .body = @embedFile("../wasm/play_pad.js") },
    .{ .path = "/faces.js", .body = @embedFile("../wasm/faces.js") },
    .{ .path = "/dialogs/dialog_feed.js", .body = @embedFile("../wasm/dialogs/dialog_feed.js") },
    .{ .path = "/dialogs/prompt_dialog.js", .body = @embedFile("../wasm/dialogs/prompt_dialog.js") },
    .{ .path = "/dialogs/backdrop.js", .body = @embedFile("../wasm/dialogs/backdrop.js") },
    .{ .path = "/dialogs/modal_focus.js", .body = @embedFile("../wasm/dialogs/modal_focus.js") },
    .{ .path = "/client_log.js", .body = @embedFile("../wasm/client_log.js") },
    .{ .path = "/flows/session.js", .body = @embedFile("../wasm/flows/session.js") },
    .{ .path = "/save_handle.js", .body = @embedFile("../wasm/save_handle.js") },
    .{ .path = "/host_api.js", .body = @embedFile("../wasm/host_api.js") },
    .{ .path = "/gen/generate.js", .body = @embedFile("../wasm/gen/generate.js") },
    .{ .path = "/clipboard.js", .body = @embedFile("../wasm/clipboard.js") },
    .{ .path = "/files.js", .body = @embedFile("../wasm/files.js") },
    .{ .path = "/flows/steps.js", .body = @embedFile("../wasm/flows/steps.js") },
    .{ .path = "/flows/web_steps.js", .body = @embedFile("../wasm/flows/web_steps.js") },
    .{ .path = "/flows/android_steps.js", .body = @embedFile("../wasm/flows/android_steps.js") },
    .{ .path = "/flows/startup.js", .body = @embedFile("../wasm/flows/startup.js") },
    .{ .path = "/board.js", .body = @embedFile("../wasm/board.js") },
    .{ .path = "/menus/menu.js", .body = @embedFile("../wasm/menus/menu.js") },
    .{ .path = "/menus/menu_bar.js", .body = @embedFile("../wasm/menus/menu_bar.js") },
    .{ .path = "/menus/menu_keys.js", .body = @embedFile("../wasm/menus/menu_keys.js") },
    .{ .path = "/menus/theme.js", .body = @embedFile("../wasm/menus/theme.js") },
    .{ .path = "/menus/file_menu.js", .body = @embedFile("../wasm/menus/file_menu.js") },
    .{ .path = "/menus/web_file_menu.js", .body = @embedFile("../wasm/menus/web_file_menu.js") },
    .{ .path = "/flows/step_runner.js", .body = @embedFile("../wasm/flows/step_runner.js") },
    .{ .path = "/flows/step_table.js", .body = @embedFile("../wasm/flows/step_table.js") },
    .{ .path = "/android_bridge.js", .body = @embedFile("../wasm/android_bridge.js") },
    .{ .path = "/dialogs/generating.js", .body = @embedFile("../wasm/dialogs/generating.js") },
    .{ .path = "/gen/gen_progress_rows.js", .body = @embedFile("../wasm/gen/gen_progress_rows.js") },
    .{ .path = "/menus/pencil.js", .body = @embedFile("../wasm/menus/pencil.js") },
    .{ .path = "/menus/title_fit.js", .body = @embedFile("../wasm/menus/title_fit.js") },
    .{ .path = "/menus/handedness.js", .body = @embedFile("../wasm/menus/handedness.js") },
    .{ .path = "/menus/shortcuts.js", .body = @embedFile("../wasm/menus/shortcuts.js") },
    .{ .path = "/menus/help.js", .body = @embedFile("../wasm/menus/help.js") },
    .{ .path = "/menus/help_viewer.js", .body = @embedFile("../wasm/menus/help_viewer.js") },
    .{ .path = "/menus/settings.js", .body = @embedFile("../wasm/menus/settings.js") },
};

/// Web app manifest (`/site.webmanifest`).
pub const site_webmanifest: []const u8 = @embedFile("../wasm/artifacts/site.webmanifest");
/// Web/app icon set and artwork variants (`/branding/*`).
pub const brand_favicon_16: []const u8 = @embedFile("../wasm/artifacts/branding/favicon-16x16.png");
pub const brand_favicon_32: []const u8 = @embedFile("../wasm/artifacts/branding/favicon-32x32.png");
pub const brand_apple_touch_icon: []const u8 = @embedFile("../wasm/artifacts/branding/apple-touch-icon.png");
pub const brand_android_chrome_192: []const u8 = @embedFile("../wasm/artifacts/branding/android-chrome-192x192.png");
pub const brand_android_chrome_512: []const u8 = @embedFile("../wasm/artifacts/branding/android-chrome-512x512.png");
pub const brand_splash_mark_256: []const u8 = @embedFile("../wasm/artifacts/branding/splash-mark-256.png");
pub const brand_about_variant_96: []const u8 = @embedFile("../wasm/artifacts/branding/about-variant-96.png");

test "embedded JS modules are non-empty" {
    for (js_modules) |m| try std.testing.expect(m.body.len > 0);
}

test "embedded JS module paths are unique" {
    for (js_modules, 0..) |a, i| {
        for (js_modules[i + 1 ..]) |b| try std.testing.expect(!std.mem.eql(u8, a.path, b.path));
    }
}

test "embedded page.html is non-empty" {
    try std.testing.expect(page_html.len > 0);
}

test "embedded site.webmanifest is non-empty" {
    try std.testing.expect(site_webmanifest.len > 0);
}

test "embedded branding images are non-empty" {
    try std.testing.expect(brand_favicon_16.len > 0);
    try std.testing.expect(brand_favicon_32.len > 0);
    try std.testing.expect(brand_apple_touch_icon.len > 0);
    try std.testing.expect(brand_android_chrome_192.len > 0);
    try std.testing.expect(brand_android_chrome_512.len > 0);
    try std.testing.expect(brand_splash_mark_256.len > 0);
    try std.testing.expect(brand_about_variant_96.len > 0);
}

test "embedded wasm artifact is non-empty" {
    try std.testing.expect(wasm_bytes.len > 8);
}

test "embedded wasm artifact starts with the wasm magic header" {
    const magic = [_]u8{ 0x00, 'a', 's', 'm' };
    try std.testing.expectEqualSlices(u8, &magic, wasm_bytes[0..4]);
}
