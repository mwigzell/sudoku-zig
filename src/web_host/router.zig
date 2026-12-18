/// Path → embedded asset routing (pure; sockets live in `mod.zig`).
const std = @import("std");
const embed = @import("embed.zig");
const build_info = @import("../build_info.zig");

/// This host's build facts for the page: the wasm ships in every host, so it cannot know the host's mode.
pub const build_info_json = std.fmt.comptimePrint("{{\"debug_build\":{}}}", .{build_info.debug_build});

/// Served assets that are not JS modules; each has its own route.
pub const Asset = enum {
    page,
    site_webmanifest,
    brand_favicon_16,
    brand_favicon_32,
    brand_apple_touch_icon,
    brand_android_chrome_192,
    brand_android_chrome_512,
    brand_splash_mark_256,
    brand_about_variant_96,
    build_info,
    host_config,
    artifact,

    /// Embedded bytes for this asset; empty for `.host_config` (formatted from live `Config` in the host).
    pub fn body(self: Asset) []const u8 {
        return switch (self) {
            .page => embed.page_html,
            .site_webmanifest => embed.site_webmanifest,
            .brand_favicon_16 => embed.brand_favicon_16,
            .brand_favicon_32 => embed.brand_favicon_32,
            .brand_apple_touch_icon => embed.brand_apple_touch_icon,
            .brand_android_chrome_192 => embed.brand_android_chrome_192,
            .brand_android_chrome_512 => embed.brand_android_chrome_512,
            .brand_splash_mark_256 => embed.brand_splash_mark_256,
            .brand_about_variant_96 => embed.brand_about_variant_96,
            .build_info => build_info_json,
            .host_config => "",
            .artifact => embed.wasm_bytes,
        };
    }

    /// `Content-Type` header value for a successful GET on this asset.
    pub fn contentType(self: Asset) []const u8 {
        return switch (self) {
            .page => "text/html",
            .artifact => "application/wasm",
            .build_info, .host_config => "application/json",
            .site_webmanifest => "application/manifest+json",
            .brand_favicon_16,
            .brand_favicon_32,
            .brand_apple_touch_icon,
            .brand_android_chrome_192,
            .brand_android_chrome_512,
            .brand_splash_mark_256,
            .brand_about_variant_96,
            => "image/png",
        };
    }
};

/// Known GET paths under the loopback static host (plus dynamic `host_config` body at serve time).
/// `js`: index of the module in `embed.js_modules`. `asset`: any other served file.
pub const RouteResult = union(enum) {
    js: usize,
    asset: Asset,

    /// True for the one route whose body is formatted from live `Config` at serve time.
    pub fn isHostConfig(self: RouteResult) bool {
        return switch (self) {
            .js => false,
            .asset => |asset| asset == .host_config,
        };
    }
};

const js_count = embed.js_modules.len;
const asset_count = @typeInfo(Asset).@"enum".field_names.len;

/// Path of each non-JS asset; `host_config` and `build_info` bodies are not files.
const asset_paths = std.enums.directEnumArray(Asset, []const u8, 0, .{
    .page = "/",
    .site_webmanifest = "/site.webmanifest",
    .brand_favicon_16 = "/branding/favicon-16x16.png",
    .brand_favicon_32 = "/branding/favicon-32x32.png",
    .brand_apple_touch_icon = "/branding/apple-touch-icon.png",
    .brand_android_chrome_192 = "/branding/android-chrome-192x192.png",
    .brand_android_chrome_512 = "/branding/android-chrome-512x512.png",
    .brand_splash_mark_256 = "/branding/splash-mark-256.png",
    .brand_about_variant_96 = "/branding/about-variant-96.png",
    .build_info = "/build-info.json",
    .host_config = "/host-config.json",
    .artifact = "/artifact.wasm",
});

/// Maps request paths to embedded assets; tracks which routes were hit (tests and delivery checks).
pub const Router = struct {
    delivered_js: [js_count]bool,
    delivered_assets: [asset_count]bool,

    pub const Error = error{NotFound};

    /// Empty delivery bitmaps — every route starts unserved.
    pub fn init() Router {
        return .{
            .delivered_js = std.mem.zeroes([js_count]bool),
            .delivered_assets = std.mem.zeroes([asset_count]bool),
        };
    }

    /// Normalized HTTP path (e.g. `/board.js`); unknown paths are `Error.NotFound`.
    pub fn route(path: []const u8) Error!RouteResult {
        for (embed.js_modules, 0..) |module, index| {
            if (std.mem.eql(u8, path, module.path)) return .{ .js = index };
        }
        for (asset_paths, 0..) |asset_path, tag| {
            if (std.mem.eql(u8, path, asset_path)) return .{ .asset = @fromBackingInt(@intCast(tag)) };
        }
        return Error.NotFound;
    }

    /// Records that this asset was returned at least once (idempotent per route).
    pub fn markDelivered(self: *Router, result: RouteResult) void {
        switch (result) {
            .js => |index| self.delivered_js[index] = true,
            .asset => |asset| self.delivered_assets[@backingInt(asset)] = true,
        }
    }

    /// True when every JS module and every `Asset` has been marked delivered.
    pub fn allDelivered(self: *const Router) bool {
        for (self.delivered_js) |d| {
            if (!d) return false;
        }
        for (self.delivered_assets) |d| {
            if (!d) return false;
        }
        return true;
    }

    /// Embedded bytes for static routes; empty for `.host_config` (formatted from live `Config` in the host).
    pub fn body(result: RouteResult) []const u8 {
        return switch (result) {
            .js => |index| embed.js_modules[index].body,
            .asset => |asset| asset.body(),
        };
    }

    /// `Content-Type` header value for a successful GET on this route.
    pub fn contentType(result: RouteResult) []const u8 {
        return switch (result) {
            .js => "text/javascript",
            .asset => |asset| asset.contentType(),
        };
    }
};
