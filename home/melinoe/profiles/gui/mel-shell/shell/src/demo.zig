const std = @import("std");
const Loop = @import("Loop.zig");
const Client = @import("wl/Client.zig");
const Context = @import("gfx/Context.zig");
const FullscreenPass = @import("gfx/FullscreenPass.zig");
const Swapchain = @import("gfx/Swapchain.zig");
const Surface = @import("Surface.zig");
const shaders = @import("shaders");

const fade_ns: u64 = 400 * std.time.ns_per_ms;

const Push = extern struct {
    size: [2]f32,
    alpha: f32,
    out_scale: f32,
    headroom: f32,
    radius: f32,
};

const Demo = struct {
    loop: *Loop,
    pass: FullscreenPass,
    hold_ns: u64,
    start_ns: ?u64 = null,
    surfaces: std.ArrayList(*Surface) = .empty,
    finished: usize = 0,
    times: std.ArrayList(u64) = .empty,
    gpa: std.mem.Allocator,

    fn draw(ctx: *anyopaque, surface: *Surface, info: Surface.DrawInfo) void {
        const demo: *Demo = @ptrCast(@alignCast(ctx));
        const start = demo.start_ns orelse blk: {
            demo.start_ns = info.now_ns;
            break :blk info.now_ns;
        };
        const t = info.now_ns - start;
        demo.times.append(demo.gpa, info.now_ns) catch {};
        const total = fade_ns * 2 + demo.hold_ns;
        const alpha: f32 = if (t < fade_ns)
            smooth(@as(f32, @floatFromInt(t)) / @as(f32, @floatFromInt(fade_ns)))
        else if (t < fade_ns + demo.hold_ns)
            1.0
        else if (t < total)
            smooth(1.0 - @as(f32, @floatFromInt(t - fade_ns - demo.hold_ns)) / @as(f32, @floatFromInt(fade_ns)))
        else
            0.0;

        const scale = info.scale;
        const push: Push = .{
            .size = .{ @floatFromInt(info.frame.extent.width), @floatFromInt(info.frame.extent.height) },
            .alpha = alpha,
            .out_scale = info.color.outScale(),
            .headroom = info.color.headroom(),
            .radius = 12 * scale,
        };
        Swapchain.beginRendering(info.frame, .{ 0, 0, 0, 0 });
        demo.pass.record(info.frame.cmd, info.frame.extent.width, info.frame.extent.height, std.mem.asBytes(&push));
        info.frame.cmd.endRendering();

        const fading = t < total;
        surface.setAnimating(fading);
        if (!fading) {
            demo.finished += 1;
            if (demo.finished >= demo.surfaces.items.len) demo.loop.stop();
        }
    }

    fn closed(ctx: *anyopaque, _: *Surface) void {
        const demo: *Demo = @ptrCast(@alignCast(ctx));
        demo.loop.stop();
    }

    fn smooth(x: f32) f32 {
        const c = std.math.clamp(x, 0, 1);
        return c * c * (3 - 2 * c);
    }
};

pub fn run(gpa: std.mem.Allocator, hold_seconds: f32) !void {
    var loop = try Loop.init();
    defer loop.deinit();
    const client = try Client.create(gpa);
    defer client.destroy();
    try client.attach(&loop);

    var gfx = try Context.init(gpa, .{});
    defer gfx.deinit();

    var demo: Demo = .{
        .loop = &loop,
        .gpa = gpa,
        .pass = try FullscreenPass.init(&gfx, shaders.fragment("panel").?, Surface.format),
        .hold_ns = @intFromFloat(hold_seconds * std.time.ns_per_s),
    };
    defer demo.pass.deinit(&gfx);
    defer demo.surfaces.deinit(gpa);

    for (client.outputs.items) |output| {
        if (!output.ready) continue;
        const surface = try Surface.createLayer(gpa, client, &gfx, &loop, output, .{
            .layer = .overlay,
            .anchor = .{ .bottom = true, .right = true },
            .width = 240,
            .height = 48,
            .margin = .{ 0, 24, 24, 0 },
            .namespace = "mel-shell-demo",
        }, .{ .ctx = &demo, .draw = Demo.draw, .closed = Demo.closed });
        try demo.surfaces.append(gpa, surface);
    }
    defer for (demo.surfaces.items) |s| s.destroy();

    try loop.run();
    gfx.device.deviceWaitIdle() catch {};
    report(gpa, demo.times.items);
    demo.times.deinit(gpa);
}

fn report(gpa: std.mem.Allocator, times: []const u64) void {
    if (times.len < 3) {
        std.debug.print("frames: {d}\n", .{times.len});
        return;
    }
    const gaps = gpa.alloc(u64, times.len - 1) catch return;
    defer gpa.free(gaps);
    var over: usize = 0;
    for (gaps, times[0 .. times.len - 1], times[1..]) |*g, a, b| {
        g.* = b - a;
        if (g.* > 16 * std.time.ns_per_ms) over += 1;
    }
    std.mem.sort(u64, gaps, {}, std.sort.asc(u64));
    const ms = struct {
        fn f(ns: u64) f64 {
            return @as(f64, @floatFromInt(ns)) / std.time.ns_per_ms;
        }
    }.f;
    std.debug.print("frames: {d}, gap median {d:.2} ms, p95 {d:.2} ms, max {d:.2} ms, gaps over 16 ms: {d}\n", .{
        times.len, ms(gaps[gaps.len / 2]), ms(gaps[gaps.len * 95 / 100]), ms(gaps[gaps.len - 1]), over,
    });
}
