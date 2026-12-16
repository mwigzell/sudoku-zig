//! Android build entry: cross-compile the JNI `.so`, package a debug-signed APK and a release-signed App Bundle (no Gradle).
const std = @import("std");

/// Bionic link stubs for `aarch64-linux-android` (matches common arm64 AVDs on Apple Silicon).
pub const android_api_level: u32 = 30;

pub const LibName = "sudoku_zig";
pub const ApkName = "sudoku.apk";
const OutDir = "zig-out/android";
const BundleOutDir = "zig-out/android-bundle";
const SoSubPathDebug = "libsudoku_zig.so";
/// Segment alignment a 16 KB-page device needs from a native library (Android 15+ images can use 16 KB pages).
const PageAlignBytes: u64 = 16 * 1024;
/// The x86_64 build: emulators on x86_64 hosts, alongside the arm64 device build.
const SoSubPathDebugX86 = "x86_64/libsudoku_zig.so";
const SoSubPathRelease = "release/libsudoku_zig.so";
const SoSubPathSymbols = "symbols/arm64-v8a/libsudoku_zig.so";
const SoPathDebug = "zig-out/lib/" ++ SoSubPathDebug;
const SoPathDebugX86 = "zig-out/lib/" ++ SoSubPathDebugX86;
const SoPathRelease = "zig-out/lib/" ++ SoSubPathRelease;
const SoPathSymbols = "zig-out/lib/" ++ SoSubPathSymbols;
const AndroidStepDesc = "Build a debug-signed Android APK (arm64-v8a + x86_64, no Gradle)";
const AndroidTestStepDesc = "Run the UiAutomator file bridge tests against a connected emulator";
const AndroidGateStepDesc = "Run the named file bridge methods on one device and record the evidence (needs -Dandroid-methods)";
const AndroidBundleStepDesc = "Build a release-signed Android App Bundle for Google Play (arm64-v8a, no Gradle)";
const BootstrapRoot = "src/android/bootstrap";
const ManifestPath = BootstrapRoot ++ "/AndroidManifest.xml";
const ResourcePath = BootstrapRoot ++ "/res";
const JniHelpersC = "src/android/jni_helpers.c";
const TestOutDir = "zig-out/android-test";
const TestManifestPath = "src/android/test/AndroidManifest.xml";
const TestJavaSource = "src/android/test/FileBridgeTest.java";

/// The NDK sysroot library directory for an Android ABI, as the linker names it.
fn androidLibDir(arch: std.Target.Cpu.Arch) []const u8 {
    return switch (arch) {
        .aarch64 => "aarch64-linux-android",
        .x86_64 => "x86_64-linux-android",
        else => @panic("unsupported Android ABI"),
    };
}

/// Cross-compile the JNI library for one Android ABI and install it under `zig-out/lib/<dest_sub_path>`.
/// The sources are shared, so an ABI costs one call: this is where an emulator ABI is added or retired.
fn addAndroidLib(
    b: *std.Build,
    sysroot: []const u8,
    arch: std.Target.Cpu.Arch,
    optimize: std.builtin.OptimizeMode,
    dest_sub_path: []const u8,
    wasm_emit: *std.Build.Step,
    gen_build_info: *std.Build.Step,
) *std.Build.Step.InstallArtifact {
    const module = b.createModule(.{
        .root_source_file = b.path("src/entry_android.zig"),
        .target = b.resolveTargetQuery(.{
            .cpu_arch = arch,
            .os_tag = .linux,
            .abi = .android,
            .android_api_level = android_api_level,
        }),
        .optimize = optimize,
        .link_libc = true,
    });
    module.addLibraryPath(.{ .cwd_relative = b.pathJoin(&.{
        sysroot,
        "usr",
        "lib",
        androidLibDir(arch),
        b.fmt("{d}", .{android_api_level}),
    }) });
    module.linkSystemLibrary("dl", .{});
    module.linkSystemLibrary("log", .{});

    // The self-hosted x86_64 backend and linker ignore the page-size option below; LLVM with LLD honours it.
    const lib = b.addLibrary(.{
        .name = LibName,
        .root_module = module,
        .linkage = .dynamic,
        .use_llvm = if (arch == .x86_64) true else null,
        .use_lld = if (arch == .x86_64) true else null,
    });
    lib.root_module.addCSourceFile(.{ .file = b.path(JniHelpersC) });
    lib.setLibCFile(bionicLibCFile(b, sysroot, android_api_level, arch));
    lib.root_module.pic = true;
    // x86_64 links with 4 KB segments by default; a 16 KB-page device refuses such a library. arm64's default is already larger.
    if (arch == .x86_64) lib.link_z_max_page_size = PageAlignBytes;
    lib.step.dependOn(wasm_emit);
    lib.step.dependOn(gen_build_info);
    return b.addInstallArtifact(lib, .{ .dest_sub_path = dest_sub_path });
}

pub fn addAndroidStep(b: *std.Build, deps: struct {
    wasm_emit: *std.Build.Step,
    gen_build_info: *std.Build.Step,
    version_name: []const u8,
    version_code: u32,
    /// Runs only the FileBridgeTest method with this name.
    test_filter: ?[]const u8,
}) *std.Build.Step {
    // Registered before either toolchain check: `zig build android-gate -Dandroid-methods=…` has to
    // report the missing NDK or SDK, not an unknown option.
    const android_methods = b.option([]const u8, "android-methods", "Comma-separated FileBridgeTest methods `android-gate` must run");
    const evidence_out = b.option([]const u8, "evidence-out", "Where `android-gate` writes its evidence JSON (default: zig-out/android-evidence.json)");
    const android_issue = b.option(u32, "android-issue", "The issue whose branch requires `android-gate`'s evidence");
    const android_why = b.option([]const u8, "android-why", "Why `android-gate` requires the named methods, recorded with each");
    const ndk_opt = b.option([]const u8, "ndk", "Android NDK root (default: $ANDROID_NDK_HOME or $ANDROID_NDK_ROOT)");
    const ndk_root = resolveNdkRoot(b, ndk_opt) orelse {
        const fail = b.addSystemCommand(&.{
            "sh",
            "-c",
            "echo 'error: Android NDK not found. Set ANDROID_NDK_HOME or install NDK (Side by side) via SDK Manager.' >&2; exit 1",
        });
        const android_lib_fail = b.step("android-lib", "Cross-compile libsudoku_zig.so for aarch64-linux-android (arm64-v8a)");
        android_lib_fail.dependOn(&fail.step);
        const android_fail = b.step("android", AndroidStepDesc);
        android_fail.dependOn(&fail.step);
        const android_test_fail = b.step("android-test", AndroidTestStepDesc);
        android_test_fail.dependOn(&fail.step);
        const android_gate_fail = b.step("android-gate", AndroidGateStepDesc);
        android_gate_fail.dependOn(&fail.step);
        const android_bundle_fail = b.step("android-bundle", AndroidBundleStepDesc);
        android_bundle_fail.dependOn(&fail.step);
        return android_fail;
    };

    // Keep debug APK debug-friendly by default; callers can still override with -Doptimize.
    const optimize_debug = b.standardOptimizeOption(.{ .preferred_optimize_mode = .Debug });
    // The bundle's native library is always built with release optimization.
    const optimize_release: std.builtin.OptimizeMode = .ReleaseSmall;
    // The unstripped symbols copy keeps full debug info for Play Console symbolication,
    // but is never bundled into the AAB or installed on a device.
    const optimize_symbols: std.builtin.OptimizeMode = .ReleaseSafe;

    const host_prebuilt = resolveHostPrebuiltTag(b, ndk_root);
    const sysroot = b.pathJoin(&.{
        ndk_root,
        "toolchains",
        "llvm",
        "prebuilt",
        host_prebuilt,
        "sysroot",
    });

    const install_debug = addAndroidLib(b, sysroot, .aarch64, optimize_debug, SoSubPathDebug, deps.wasm_emit, deps.gen_build_info);
    const install_debug_x86 = addAndroidLib(b, sysroot, .x86_64, optimize_debug, SoSubPathDebugX86, deps.wasm_emit, deps.gen_build_info);

    const android_lib_step = b.step("android-lib", "Cross-compile libsudoku_zig.so for arm64-v8a and x86_64 (no Gradle)");
    android_lib_step.dependOn(&install_debug.step);
    android_lib_step.dependOn(&install_debug_x86.step);

    const install_release = addAndroidLib(b, sysroot, .aarch64, optimize_release, SoSubPathRelease, deps.wasm_emit, deps.gen_build_info);
    const install_symbols = addAndroidLib(b, sysroot, .aarch64, optimize_symbols, SoSubPathSymbols, deps.wasm_emit, deps.gen_build_info);

    const sdk_opt = b.option([]const u8, "sdk", "Android SDK root (default: $ANDROID_HOME or $ANDROID_SDK_ROOT)");
    const sdk_root = resolveSdkRoot(b, sdk_opt) orelse {
        const fail = b.addSystemCommand(&.{
            "sh",
            "-c",
            "echo 'error: Android SDK not found. Set ANDROID_HOME or ANDROID_SDK_ROOT.' >&2; exit 1",
        });
        fail.step.dependOn(&install_debug.step);
        const step = b.step("android", AndroidStepDesc);
        step.dependOn(&fail.step);
        const test_step = b.step("android-test", AndroidTestStepDesc);
        test_step.dependOn(&fail.step);
        const gate_step = b.step("android-gate", AndroidGateStepDesc);
        gate_step.dependOn(&fail.step);
        const bundle_step = b.step("android-bundle", AndroidBundleStepDesc);
        bundle_step.dependOn(&fail.step);
        return step;
    };

    const package_apk = b.addSystemCommand(&.{
        "bash",
        "scripts/android-package.sh",
        sdk_root,
        b.fmt("{d}", .{android_api_level}),
        OutDir,
        BootstrapRoot,
        ManifestPath,
        ResourcePath,
        SoPathDebug,
        SoPathDebugX86,
        ApkName,
        b.fmt("{d}", .{deps.version_code}),
        deps.version_name,
    });
    package_apk.step.dependOn(&install_debug.step);
    package_apk.step.dependOn(&install_debug_x86.step);

    const android_step = b.step("android", AndroidStepDesc);
    android_step.dependOn(&package_apk.step);

    const run_tests = b.addSystemCommand(&.{
        "bash",
        "scripts/android-test.sh",
        sdk_root,
        b.fmt("{d}", .{android_api_level}),
        OutDir ++ "/" ++ ApkName,
        TestOutDir,
        TestManifestPath,
        TestJavaSource,
    });
    if (deps.test_filter) |name| run_tests.addArg(name);
    run_tests.has_side_effects = true;
    run_tests.step.dependOn(&package_apk.step);
    const android_test_step = b.step("android-test", AndroidTestStepDesc);
    android_test_step.dependOn(&run_tests.step);

    // The gate is the host-side tool: one instrumented run for the methods a branch must prove, and
    // the evidence record a reader checks. It runs on the host, so it is built for the host target.
    const gate_exe = b.addExecutable(.{
        .name = "android-gate",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/android/gate.zig"),
            .target = b.graph.host,
            .optimize = .Debug,
            .link_libc = true,
        }),
    });
    const run_gate = b.addRunArtifact(gate_exe);
    run_gate.has_side_effects = true;
    run_gate.step.dependOn(&package_apk.step);
    run_gate.addArgs(&[_][]const u8{
        "--sdk",
        sdk_root,
        "--api",
        b.fmt("{d}", .{android_api_level}),
        "--app-apk",
        OutDir ++ "/" ++ ApkName,
        "--out",
        TestOutDir,
        "--manifest",
        TestManifestPath,
        "--java",
        TestJavaSource,
    });
    if (android_methods) |methods| run_gate.addArgs(&[_][]const u8{ "--methods", methods });
    if (android_why) |why| run_gate.addArgs(&[_][]const u8{ "--why", why });
    if (evidence_out) |path| run_gate.addArgs(&[_][]const u8{ "--evidence-out", path });
    if (android_issue) |issue| run_gate.addArgs(&[_][]const u8{ "--issue", b.fmt("{d}", .{issue}) });
    const android_gate_step = b.step("android-gate", AndroidGateStepDesc);
    android_gate_step.dependOn(&run_gate.step);

    const bundle_aab_name = b.fmt("sudoku-{s}.aab", .{deps.version_name});
    const package_bundle = b.addSystemCommand(&.{
        "bash",
        "scripts/android-bundle.sh",
        sdk_root,
        b.fmt("{d}", .{android_api_level}),
        BundleOutDir,
        BootstrapRoot,
        ManifestPath,
        ResourcePath,
        SoPathRelease,
        bundle_aab_name,
        b.fmt("{d}", .{deps.version_code}),
        deps.version_name,
        SoPathSymbols,
        b.fmt("symbols-{s}.zip", .{deps.version_name}),
    });
    package_bundle.has_side_effects = true;
    package_bundle.step.dependOn(&install_release.step);
    package_bundle.step.dependOn(&install_symbols.step);
    const android_bundle_step = b.step("android-bundle", AndroidBundleStepDesc);
    android_bundle_step.dependOn(&package_bundle.step);
    return android_step;
}

fn resolveNdkRoot(b: *std.Build, override: ?[]const u8) ?[]const u8 {
    if (override) |p| return p;
    if (lookupEnvBuild(b, "ANDROID_NDK_HOME")) |p| return p;
    return lookupEnvBuild(b, "ANDROID_NDK_ROOT");
}

fn resolveSdkRoot(b: *std.Build, override: ?[]const u8) ?[]const u8 {
    if (override) |p| return p;
    if (lookupEnvBuild(b, "ANDROID_HOME")) |p| return p;
    return lookupEnvBuild(b, "ANDROID_SDK_ROOT");
}

fn lookupEnvBuild(b: *std.Build, name: []const u8) ?[]const u8 {
    if (b.graph.environ_map.get(name)) |value| {
        if (value.len != 0) return value;
    }

    // Defensive fallback: walk the map directly in case hash lookup misses.
    // This keeps env resolution resilient across toolchain/runtime quirks.
    var it = b.graph.environ_map.iterator();
    while (it.next()) |entry| {
        if (!std.mem.eql(u8, entry.key_ptr.*, name)) continue;
        if (entry.value_ptr.*.len == 0) return null;
        return entry.value_ptr.*;
    }
    return null;
}

fn bionicLibCFile(b: *std.Build, sysroot: []const u8, api_level: u32, arch: std.Target.Cpu.Arch) std.Build.LazyPath {
    const crt_dir = detectCrtDir(b, sysroot, api_level, arch);
    const wf = b.addWriteFiles();
    const contents = b.fmt(
        \\include_dir={s}/usr/include
        \\sys_include_dir={s}/usr/include/{s}
        \\crt_dir={s}
        \\msvc_lib_dir=
        \\kernel32_lib_dir=
        \\cc_dir={s}
        \\gcc_dir={s}
        \\darwin_sdk_dir=
        \\
    , .{ sysroot, sysroot, androidLibDir(arch), crt_dir, crt_dir, crt_dir });
    return wf.add("android-bionic-libc.txt", contents);
}

fn hostPrebuiltCandidates() []const []const u8 {
    const builtin = @import("builtin");
    return switch (builtin.os.tag) {
        .macos => switch (builtin.cpu.arch) {
            .aarch64 => &.{ "darwin-arm64", "darwin-x86_64" },
            .x86_64 => &.{ "darwin-x86_64", "darwin-arm64" },
            else => @panic("unsupported macOS CPU arch for Android NDK cross-compile"),
        },
        .linux => switch (builtin.cpu.arch) {
            .aarch64 => &.{ "linux-aarch64", "linux-x86_64" },
            .x86_64 => &.{ "linux-x86_64", "linux-aarch64" },
            else => @panic("unsupported Linux CPU arch for Android NDK cross-compile"),
        },
        .windows => switch (builtin.cpu.arch) {
            .aarch64 => &.{ "windows-arm64", "windows-x86_64" },
            .x86_64 => &.{ "windows-x86_64", "windows-arm64" },
            else => @panic("unsupported Windows CPU arch for Android NDK cross-compile"),
        },
        else => @panic("unsupported host OS for Android NDK cross-compile"),
    };
}

fn detectCrtDir(b: *std.Build, sysroot: []const u8, api_level: u32, arch: std.Target.Cpu.Arch) []const u8 {
    const io = b.graph.io;
    const abi = androidLibDir(arch);
    const api_dir = b.pathJoin(&.{ sysroot, "usr", "lib", abi, b.fmt("{d}", .{api_level}) });
    if (std.Io.Dir.cwd().access(io, api_dir, .{})) |_| return api_dir else |_| {}

    const abi_dir = b.pathJoin(&.{ sysroot, "usr", "lib", abi });
    if (std.Io.Dir.cwd().access(io, abi_dir, .{})) |_| return abi_dir else |_| {}

    const lib64_dir = b.pathJoin(&.{ sysroot, "usr", "lib64" });
    if (std.Io.Dir.cwd().access(io, lib64_dir, .{})) |_| return lib64_dir else |_| {}

    const lib_dir = b.pathJoin(&.{ sysroot, "usr", "lib" });
    if (std.Io.Dir.cwd().access(io, lib_dir, .{})) |_| return lib_dir else |_| {}

    @panic("could not find Android NDK crt dir; checked common NDK layouts");
}

fn resolveHostPrebuiltTag(b: *std.Build, ndk_root: []const u8) []const u8 {
    const io = b.graph.io;
    for (hostPrebuiltCandidates()) |tag| {
        const path = b.pathJoin(&.{ ndk_root, "toolchains", "llvm", "prebuilt", tag });
        std.Io.Dir.cwd().access(io, path, .{}) catch continue;
        return tag;
    }
    @panic("could not find Android NDK host prebuilt dir for this host");
}
