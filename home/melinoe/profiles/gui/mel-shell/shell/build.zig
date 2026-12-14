const std = @import("std");
const Scanner = @import("wayland").Scanner;

const vertex_shaders = [_][]const u8{ "fullscreen", "stamp", "quad" };
const fragment_shaders = [_][]const u8{ "test", "panel", "stamp", "lock/bg", "lock/blur", "lock/etch", "lock/grad", "lock/offsets", "lock/frost", "text", "image" };

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const scanner = Scanner.create(b, .{});
    const wlr_protocols = b.graph.environ_map.get("WLR_PROTOCOLS") orelse @panic("set WLR_PROTOCOLS");
    scanner.addSystemProtocol("stable/xdg-shell/xdg-shell.xml");
    scanner.addSystemProtocol("stable/viewporter/viewporter.xml");
    scanner.addCustomProtocol(.{ .cwd_relative = b.fmt("{s}/unstable/wlr-layer-shell-unstable-v1.xml", .{wlr_protocols}) });
    scanner.addSystemProtocol("staging/ext-session-lock/ext-session-lock-v1.xml");
    scanner.addSystemProtocol("staging/fractional-scale/fractional-scale-v1.xml");
    scanner.addSystemProtocol("staging/color-management/color-management-v1.xml");
    scanner.addSystemProtocol("unstable/xdg-output/xdg-output-unstable-v1.xml");
    scanner.addCustomProtocol(.{ .cwd_relative = b.fmt("{s}/unstable/wlr-screencopy-unstable-v1.xml", .{wlr_protocols}) });
    scanner.addCustomProtocol(b.path("protocols/virtual-keyboard-unstable-v1.xml"));
    scanner.generate("zwp_virtual_keyboard_manager_v1", 1);
    scanner.generate("wl_compositor", 6);
    scanner.generate("wl_output", 4);
    scanner.generate("wl_seat", 7);
    scanner.generate("wp_viewporter", 1);
    scanner.generate("xdg_wm_base", 2);
    scanner.generate("zwlr_layer_shell_v1", 4);
    scanner.generate("ext_session_lock_manager_v1", 1);
    scanner.generate("wp_fractional_scale_manager_v1", 1);
    scanner.generate("wp_color_manager_v1", 1);
    scanner.generate("zxdg_output_manager_v1", 3);
    scanner.generate("zwlr_screencopy_manager_v1", 3);
    scanner.generate("wl_shm", 1);
    const wayland = b.createModule(.{ .root_source_file = scanner.result });

    const registry = b.option([]const u8, "vk-registry", "Path to vk.xml") orelse
        b.graph.environ_map.get("VK_REGISTRY") orelse @panic("set VK_REGISTRY or -Dvk-registry");
    const vulkan = b.dependency("vulkan", .{
        .registry = std.Build.LazyPath{ .cwd_relative = registry },
    }).module("vulkan-zig");

    const shaders = b.createModule(.{ .root_source_file = compileShaders(b) });

    const c_libs = [_][]const u8{ "xkbcommon", "pam", "freetype2", "harfbuzz", "fontconfig", "libsystemd", "libpulse", "cairo", "librsvg-2.0" };
    const translate_c = b.addTranslateC(.{
        .root_source_file = b.path("src/c.h"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    for (c_libs) |lib| translate_c.linkSystemLibrary(lib, .{});
    const c = translate_c.createModule();

    const exe = b.addExecutable(.{
        .name = "mel-shell",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "wayland", .module = wayland },
                .{ .name = "vulkan", .module = vulkan },
                .{ .name = "shaders", .module = shaders },
                .{ .name = "c", .module = c },
            },
        }),
    });
    exe.root_module.linkSystemLibrary("wayland-client", .{});
    exe.root_module.linkSystemLibrary("vulkan", .{});
    for (c_libs) |lib| exe.root_module.linkSystemLibrary(lib, .{});
    b.installArtifact(exe);

    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    b.step("run", "Run mel-shell").dependOn(&run.step);

    const install_spv = b.addInstallDirectory(.{
        .source_dir = compiledDir(b),
        .install_dir = .prefix,
        .install_subdir = "share/mel-shell/shaders",
    });
    b.step("shaders", "Compile shaders to zig-out/share/mel-shell/shaders").dependOn(&install_spv.step);
}

var compiled: ?*std.Build.Step.WriteFile = null;

fn compiledDir(b: *std.Build) std.Build.LazyPath {
    _ = compileShaders(b);
    return compiled.?.getDirectory();
}

fn compileShaders(b: *std.Build) std.Build.LazyPath {
    if (compiled) |wf| return wf.getDirectory().path(b, "shaders.zig");
    const wf = b.addWriteFiles();
    compiled = wf;
    var src: std.ArrayList(u8) = .empty;
    src.appendSlice(b.allocator, "const std = @import(\"std\");\n") catch @panic("OOM");
    inline for (vertex_shaders) |name| {
        _ = wf.addCopyFile(glslc(b, name ++ ".vert"), name ++ ".vert.spv");
        src.appendSlice(b.allocator, "pub const " ++ name ++ "_vert = @embedFile(\"" ++ name ++ ".vert.spv\");\n") catch @panic("OOM");
    }
    src.appendSlice(b.allocator, "const fragments = .{\n") catch @panic("OOM");
    inline for (fragment_shaders) |name| {
        _ = wf.addCopyFile(glslc(b, name ++ ".frag"), name ++ ".frag.spv");
        src.appendSlice(b.allocator, "    .{ \"" ++ name ++ "\", @embedFile(\"" ++ name ++ ".frag.spv\") },\n") catch @panic("OOM");
    }
    src.appendSlice(b.allocator,
        \\};
        \\pub fn fragment(name: []const u8) ?[]const u8 {
        \\    inline for (fragments) |f| if (std.mem.eql(u8, name, f[0])) return f[1];
        \\    return null;
        \\}
        \\
    ) catch @panic("OOM");
    return wf.add("shaders.zig", src.items);
}

fn glslc(b: *std.Build, file: []const u8) std.Build.LazyPath {
    const cmd = b.addSystemCommand(&.{ "glslc", "--target-env=vulkan1.3", "-O", "-Werror", "-o" });
    const out = cmd.addOutputFileArg(b.fmt("{s}.spv", .{file}));
    cmd.addFileArg(b.path(b.fmt("shaders/{s}", .{file})));
    return out;
}
