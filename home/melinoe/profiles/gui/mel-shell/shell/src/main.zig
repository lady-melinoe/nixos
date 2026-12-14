const std = @import("std");
const Loop = @import("Loop.zig");
const Client = @import("wl/Client.zig");
const Context = @import("gfx/Context.zig");
const FullscreenPass = @import("gfx/FullscreenPass.zig");
const Still = @import("gfx/Still.zig");
const probe = @import("probe.zig");
const cmtest = @import("cmtest.zig");
const demo = @import("demo.zig");
const lockstill = @import("lockstill.zig");
const lockdemo = @import("lockdemo.zig");
const capture = @import("capture.zig");
const lockcmd = @import("lockcmd.zig");
const Shell = @import("shell/Shell.zig");
const Service = @import("shell/Service.zig");
const hyprland = @import("compositor/hyprland.zig");
const shaders = @import("shaders");

const usage =
    \\usage: mel-shell <command>
    \\
    \\  outputs                              list outputs, then follow hotplug until interrupted
    \\  still <shader|file.spv> <W>x<H> <out> [peak]
    \\                                       render a fragment shader offscreen to <out>.ppm and <out>.rgba16f
    \\  lock-still <wallpaper.png> <W>x<H> <scale> <out> [progress] [reveal] [star_glow]
    \\                                       render the lock scene offscreen to <out>.ppm
    \\  lock-demo <wallpaper.png> [hold]   lock, close the doors, hold, flash, open, unlock
    \\  capture <prefix> [count] [interval_ms] [downscale]
    \\                                       screenshot the first output to <prefix>NNN-Tms.ppm
    \\  run [wallpaper.png] [--locked]     run the shell; wallpaper defaults to $MEL_WALLPAPER
    \\  lock                                 ask the running shell to lock (starts it through D-Bus activation if installed)
    \\  osk                                  toggle the on-screen keyboard
    \\  lockImmediate                        lock with the doors already closed (no animation)
    \\  lock-test <wallpaper.png> [test_seconds]
    \\                                       lock until a password or fingerprint unlocks; optional auto-unlock for testing
    \\  probe                                report compositor protocols and Vulkan surface formats
    \\
;

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 2) return fail(usage, .{});
    const cmd = args[1];
    if (std.mem.eql(u8, cmd, "outputs")) {
        try runOutputs(init.gpa);
    } else if (std.mem.eql(u8, cmd, "still")) {
        if (args.len < 5) return fail(usage, .{});
        try runStill(init, args[2], args[3], args[4], if (args.len > 5) args[5] else "4");
    } else if (std.mem.eql(u8, cmd, "cm-test")) {
        if (args.len < 4) return fail(usage, .{});
        const cs = std.meta.stringToEnum(@import("vulkan").ColorSpaceKHR, args[2]) orelse return fail("bad colorspace\n", .{});
        try cmtest.run(init.gpa, cs, std.mem.eql(u8, args[3], "first"));
    } else if (std.mem.eql(u8, cmd, "panel-demo")) {
        try demo.run(init.gpa, if (args.len > 2) try std.fmt.parseFloat(f32, args[2]) else 3);
    } else if (std.mem.eql(u8, cmd, "lock-still")) {
        if (args.len < 6) return fail(usage, .{});
        const x = std.mem.findScalar(u8, args[3], 'x') orelse return fail("bad size\n", .{});
        const num = struct {
            fn f(a: []const [:0]const u8, i: usize, d: f32) !f32 {
                return if (a.len > i) std.fmt.parseFloat(f32, a[i]) else d;
            }
        }.f;
        try lockstill.run(init.gpa, init.io, init.arena.allocator(), .{
            .wallpaper = args[2],
            .glyph_dir = init.environ_map.get("MEL_GLYPHS") orelse "assets/glyphs",
            .width = try std.fmt.parseInt(u32, args[3][0..x], 10),
            .height = try std.fmt.parseInt(u32, args[3][x + 1 ..], 10),
            .scale = try std.fmt.parseFloat(f32, args[4]),
            .out = args[5],
            .frame = .{ .progress = try num(args, 6, 1), .reveal = try num(args, 7, 0), .star_glow = try num(args, 8, 0), .glow = try num(args, 9, 0) },
            .out_scale = if (init.environ_map.get("MEL_OUT_SCALE")) |v| try std.fmt.parseFloat(f32, v) else 1,
            .hdr_gain = if (init.environ_map.get("MEL_HDR_GAIN")) |v| try std.fmt.parseFloat(f32, v) else 6,
            .validation = init.environ_map.get("MEL_VK_VALIDATION") != null,
        });
    } else if (std.mem.eql(u8, cmd, "lock-demo")) {
        if (args.len < 3) return fail(usage, .{});
        try lockdemo.run(init.gpa, init.io, .{
            .wallpaper = args[2],
            .glyph_dir = init.environ_map.get("MEL_GLYPHS") orelse "assets/glyphs",
            .environ = init.environ_map,
            .hdr_gain = if (init.environ_map.get("MEL_HDR_GAIN")) |v| try std.fmt.parseFloat(f32, v) else 6,
            .hold_seconds = if (args.len > 3) try std.fmt.parseFloat(f32, args[3]) else 3,
            .validation = init.environ_map.get("MEL_VK_VALIDATION") != null,
        });
    } else if (std.mem.eql(u8, cmd, "capture")) {
        if (args.len < 3) return fail(usage, .{});
        const n = if (args.len > 3) try std.fmt.parseInt(u32, args[3], 10) else 1;
        const interval = if (args.len > 4) try std.fmt.parseInt(u32, args[4], 10) else 500;
        const down = if (args.len > 5) try std.fmt.parseInt(u32, args[5], 10) else 4;
        try capture.run(init.gpa, init.io, args[2], n, interval, down);
    } else if (std.mem.eql(u8, cmd, "hypr-sdr")) {
        if (args.len < 3) return fail(usage, .{});
        std.debug.print("{?d}\n", .{hyprland.sdrWhite(init.gpa, init.environ_map, args[2])});
    } else if (std.mem.eql(u8, cmd, "run")) {
        var wallpaper: ?[]const u8 = null;
        var start_locked = false;
        for (args[2..]) |a| {
            if (std.mem.eql(u8, a, "--locked")) start_locked = true else wallpaper = a;
        }
        try Shell.run(init.gpa, init.io, .{
            .wallpaper = wallpaper orelse init.environ_map.get("MEL_WALLPAPER") orelse return fail(usage, .{}),
            .glyph_dir = init.environ_map.get("MEL_GLYPHS") orelse "assets/glyphs",
            .environ = init.environ_map,
            .start_locked = start_locked,
            .test_unlock_seconds = if (init.environ_map.get("MEL_TEST_UNLOCK_SECONDS")) |v| try std.fmt.parseFloat(f32, v) else null,
            .validation = init.environ_map.get("MEL_VK_VALIDATION") != null,
        });
    } else if (std.mem.eql(u8, cmd, "lock")) {
        try Service.call("Lock");
    } else if (std.mem.eql(u8, cmd, "lockImmediate")) {
        try Service.call("LockImmediate");
    } else if (std.mem.eql(u8, cmd, "osk")) {
        try Service.call("ToggleKeyboard");
    } else if (std.mem.eql(u8, cmd, "lock-test")) {
        if (args.len < 3) return fail(usage, .{});
        try lockcmd.run(init.gpa, init.io, .{
            .wallpaper = args[2],
            .glyph_dir = init.environ_map.get("MEL_GLYPHS") orelse "assets/glyphs",
            .environ = init.environ_map,
            .test_seconds = if (args.len > 3) try std.fmt.parseFloat(f32, args[3]) else null,
            .validation = init.environ_map.get("MEL_VK_VALIDATION") != null,
        });
    } else if (std.mem.eql(u8, cmd, "probe")) {
        try probe.run(init.gpa);
    } else {
        return fail(usage, .{});
    }
}

fn fail(comptime fmt: []const u8, args: anytype) error{InvalidArguments} {
    std.debug.print(fmt, args);
    return error.InvalidArguments;
}

const OutputPrinter = struct {
    fn added(_: *anyopaque, o: *Client.Output) void {
        std.debug.print("+ {s}: {d}x{d} @ {d}.{d:0>3} Hz, scale {d}, \"{s}\"\n", .{
            o.name, o.width, o.height, @as(u32, @intCast(@divTrunc(o.refresh_mhz, 1000))), @as(u32, @intCast(@mod(o.refresh_mhz, 1000))), o.scale, o.description,
        });
    }
    fn removed(_: *anyopaque, o: *Client.Output) void {
        std.debug.print("- {s}\n", .{o.name});
    }
};

fn runOutputs(gpa: std.mem.Allocator) !void {
    var loop = try Loop.init();
    defer loop.deinit();
    const client = try Client.create(gpa);
    defer client.destroy();
    var dummy: u8 = 0;
    for (client.outputs.items) |o| if (o.ready) OutputPrinter.added(&dummy, o);
    client.listener = .{ .ctx = &dummy, .output_added = OutputPrinter.added, .output_removed = OutputPrinter.removed };
    try client.attach(&loop);
    try loop.run();
}

const TestPush = extern struct {
    size: [2]f32,
    time: f32,
    peak: f32,
};

fn runStill(init: std.process.Init, shader: []const u8, size: []const u8, out: []const u8, peak: []const u8) !void {
    const gpa = init.gpa;
    const io = init.io;
    const arena = init.arena.allocator();

    const x = std.mem.findScalar(u8, size, 'x') orelse return fail("bad size {s}\n", .{size});
    const width = try std.fmt.parseInt(u32, size[0..x], 10);
    const height = try std.fmt.parseInt(u32, size[x + 1 ..], 10);

    const spv: []const u8 = if (std.mem.endsWith(u8, shader, ".spv"))
        try std.Io.Dir.cwd().readFileAlloc(io, shader, arena, .limited(16 << 20))
    else
        shaders.fragment(shader) orelse return fail("unknown shader {s}\n", .{shader});

    var ctx = try Context.init(gpa, .{ .validation = init.environ_map.get("MEL_VK_VALIDATION") != null });
    defer ctx.deinit();
    var pass = try FullscreenPass.init(&ctx, spv, Still.format);
    defer pass.deinit(&ctx);

    const push: TestPush = .{
        .size = .{ @floatFromInt(width), @floatFromInt(height) },
        .time = 0,
        .peak = try std.fmt.parseFloat(f32, peak),
    };
    const img = try Still.render(&ctx, &pass, width, height, std.mem.asBytes(&push));
    defer img.deinit(gpa);

    const ppm = try std.fmt.allocPrint(arena, "{s}.ppm", .{out});
    const raw = try std.fmt.allocPrint(arena, "{s}.rgba16f", .{out});
    try Still.writePreviewPpm(io, img, ppm);
    try Still.writeRaw(io, img, raw);
    std.debug.print("{s}: {d}x{d}, max component {d:.3}, wrote {s} and {s}\n", .{ ctx.deviceName(), width, height, img.maxComponent(), ppm, raw });
}
