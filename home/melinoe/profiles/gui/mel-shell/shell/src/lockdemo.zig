const std = @import("std");
const wayland = @import("wayland");
const Loop = @import("Loop.zig");
const Client = @import("wl/Client.zig");
const Context = @import("gfx/Context.zig");
const Swapchain = @import("gfx/Swapchain.zig");
const Surface = @import("Surface.zig");
const Scene = @import("lock/Scene.zig");
const hyprland = @import("compositor/hyprland.zig");

const ext = wayland.client.ext;
const linux = std.os.linux;
const ms = std.time.ns_per_ms;

const close_ns: u64 = 1000 * ms;
const flash_rise_ns: u64 = 280 * ms;
const flash_dim_ns: u64 = 1320 * ms;
const unlock_pause_ns: u64 = 1100 * ms;
const open_ns: u64 = 2000 * ms;

pub const Options = struct {
    wallpaper: []const u8,
    glyph_dir: []const u8,
    environ: *const std.process.Environ.Map,
    hold_seconds: f32 = 3,
    hdr_gain: f32 = 6,
    validation: bool = false,
};

const Prepared = struct {
    output: *Client.Output,
    scene_output: Scene.Output,
};

const Stats = struct {
    times: std.ArrayList(u64) = .empty,
    wait_total: u64 = 0,
    wait_max: u64 = 0,
};

const Demo = struct {
    gpa: std.mem.Allocator,
    loop: *Loop,
    client: *Client,
    gfx: *Context,
    scene: *Scene,
    hold_ns: u64,
    prepared: std.ArrayList(Prepared) = .empty,
    surfaces: std.ArrayList(*Surface) = .empty,
    stats: std.ArrayList(Stats) = .empty,
    lock: ?*ext.SessionLockV1 = null,
    locked_ns: ?u64 = null,
    finished: bool = false,
    done: bool = false,
    abort: bool = false,
    deadline: Loop.Timer = undefined,
    signal_source: Loop.Source = undefined,
    signal_fd: i32 = -1,

    fn frameAt(demo: *const Demo, now: u64) struct { frame: Scene.Frame, end: bool } {
        const start = demo.locked_ns orelse return .{ .frame = .{ .progress = 0 }, .end = false };
        const t = now -| start;
        if (demo.abort) return .{ .frame = .{ .progress = 0 }, .end = true };
        if (t < close_ns) return .{ .frame = .{ .progress = easeInOutCubic(ratio(t, close_ns)) }, .end = false };
        const flash = close_ns + demo.hold_ns;
        var frame: Scene.Frame = .{ .progress = 1, .reveal = 1 };
        if (t >= flash) {
            const f = t - flash;
            const glow: f32 = if (f < flash_rise_ns)
                easeOutCubic(ratio(f, flash_rise_ns))
            else if (f < flash_rise_ns + flash_dim_ns)
                1 - easeOutQuad(ratio(f - flash_rise_ns, flash_dim_ns))
            else
                0;
            frame.glow = glow;
            frame.star_glow = glow;
            const open_at = flash + unlock_pause_ns;
            if (t >= open_at) {
                const o = t - open_at;
                if (o >= open_ns) return .{ .frame = .{ .progress = 0 }, .end = true };
                frame.progress = 1 - easeInOutCubic(ratio(o, open_ns));
            }
        }
        return .{ .frame = frame, .end = false };
    }

    fn draw(ctx: *anyopaque, surface: *Surface, info: Surface.DrawInfo) void {
        const demo: *Demo = @ptrCast(@alignCast(ctx));
        const state = demo.frameAt(info.now_ns);
        const index = std.mem.indexOfScalar(*Surface, demo.surfaces.items, surface) orelse 0;
        const st = &demo.stats.items[index];
        st.times.append(demo.gpa, info.now_ns) catch {};
        st.wait_total += info.wait_ns;
        st.wait_max = @max(st.wait_max, info.wait_ns);

        const prepared = demo.preparedFor(surface.output, info.frame.extent, info.scale) catch |err| {
            std.log.err("prepare failed: {t}", .{err});
            Swapchain.beginRendering(info.frame, .{ 0, 0, 0, 0 });
            info.frame.cmd.endRendering();
            demo.abort = true;
            return;
        };
        Swapchain.beginRendering(info.frame, .{ 0, 0, 0, 0 });
        if (state.frame.progress > 0) prepared.record(demo.scene, info.frame.cmd, state.frame, info.color.outScale(), true);
        info.frame.cmd.endRendering();

        surface.setAnimating(demo.locked_ns != null and !state.end);
        if (state.end and !demo.done) {
            demo.done = true;
            demo.loop.stop();
        }
    }

    fn closed(ctx: *anyopaque, _: *Surface) void {
        const demo: *Demo = @ptrCast(@alignCast(ctx));
        demo.abort = true;
    }

    fn preparedFor(demo: *Demo, output: *Client.Output, extent: @import("vulkan").Extent2D, scale: f32) !*const Scene.Output {
        for (demo.prepared.items) |*p| {
            if (p.output != output) continue;
            if (p.scene_output.width == extent.width and p.scene_output.height == extent.height and p.scene_output.scale == scale) return &p.scene_output;
            std.log.warn("{s}: re-preparing for {d}x{d} at {d}", .{ output.name, extent.width, extent.height, scale });
            p.scene_output.destroy(demo.gfx);
            p.scene_output = try demo.scene.prepare(demo.gpa, extent.width, extent.height, scale);
            return &p.scene_output;
        }
        try demo.prepared.append(demo.gpa, .{ .output = output, .scene_output = try demo.scene.prepare(demo.gpa, extent.width, extent.height, scale) });
        return &demo.prepared.items[demo.prepared.items.len - 1].scene_output;
    }

    fn lockListener(_: *ext.SessionLockV1, event: ext.SessionLockV1.Event, demo: *Demo) void {
        switch (event) {
            .locked => {
                std.log.info("locked", .{});
                demo.locked_ns = Surface.monotonicNs();
                for (demo.surfaces.items) |s| s.setAnimating(true);
            },
            .finished => {
                std.log.err("compositor refused or ended the lock", .{});
                demo.finished = true;
                demo.loop.stop();
            },
        }
    }

    fn onDeadline(timer: *Loop.Timer) void {
        const demo: *Demo = @fieldParentPtr("deadline", timer);
        std.log.err("deadline reached, unlocking", .{});
        demo.loop.stop();
    }

    fn onSignal(ctx: *anyopaque, _: u32) void {
        const demo: *Demo = @ptrCast(@alignCast(ctx));
        var info: linux.signalfd_siginfo = undefined;
        _ = linux.read(demo.signal_fd, @ptrCast(&info), @sizeOf(linux.signalfd_siginfo));
        std.log.warn("signal {d}, unlocking", .{info.signo});
        demo.loop.stop();
    }
};

fn ratio(t: u64, total: u64) f32 {
    return @min(1, @as(f32, @floatFromInt(t)) / @as(f32, @floatFromInt(total)));
}

fn easeInOutCubic(t: f32) f32 {
    return if (t < 0.5) 4 * t * t * t else 1 - std.math.pow(f32, -2 * t + 2, 3) / 2;
}

fn easeOutCubic(t: f32) f32 {
    return 1 - std.math.pow(f32, 1 - t, 3);
}

fn easeOutQuad(t: f32) f32 {
    return 1 - (1 - t) * (1 - t);
}

pub fn run(gpa: std.mem.Allocator, io: std.Io, options: Options) !void {
    var mask = linux.sigemptyset();
    linux.sigaddset(&mask, .INT);
    linux.sigaddset(&mask, .TERM);
    linux.sigaddset(&mask, .HUP);
    _ = linux.sigprocmask(linux.SIG.BLOCK, &mask, null);

    var loop = try Loop.init();
    defer loop.deinit();
    const client = try Client.create(gpa);
    defer client.destroy();
    try client.attach(&loop);
    const lock_manager = client.session_lock orelse return error.NoSessionLock;

    var gfx = try Context.init(gpa, .{ .validation = options.validation });
    defer gfx.deinit();

    const t0 = Surface.monotonicNs();
    const scene = try Scene.init(gpa, io, &gfx, .{ .wallpaper = options.wallpaper, .glyph_dir = options.glyph_dir, .style = .{ .hdr_glow_gain = options.hdr_gain } });
    defer scene.deinit(gpa);

    var demo: Demo = .{
        .gpa = gpa,
        .loop = &loop,
        .client = client,
        .gfx = &gfx,
        .scene = scene,
        .hold_ns = @intFromFloat(options.hold_seconds * std.time.ns_per_s),
    };
    defer {
        for (demo.prepared.items) |*p| p.scene_output.destroy(&gfx);
        demo.prepared.deinit(gpa);
        for (demo.stats.items) |*s| s.times.deinit(gpa);
        demo.stats.deinit(gpa);
        demo.surfaces.deinit(gpa);
    }

    for (client.outputs.items) |output| {
        if (!output.ready) continue;
        output.sdr_white_nits = hyprland.sdrWhite(gpa, options.environ, output.name);
        if (output.sdr_white_nits) |w| std.log.info("{s}: compositor SDR white {d} nits", .{ output.name, w });
        const scale = output.fractionalScale();
        const w: u32 = @intCast(output.width);
        const h: u32 = @intCast(output.height);
        std.log.info("{s}: preparing {d}x{d} at scale {d} (logical {d}x{d})", .{ output.name, w, h, scale, output.logical_width, output.logical_height });
        try demo.prepared.append(gpa, .{ .output = output, .scene_output = try scene.prepare(gpa, w, h, scale) });
    }
    std.log.info("scene ready in {d:.0} ms", .{@as(f64, @floatFromInt(Surface.monotonicNs() - t0)) / ms});

    demo.signal_fd = @intCast(linux.signalfd(-1, &mask, linux.SFD.CLOEXEC | linux.SFD.NONBLOCK));
    defer _ = linux.close(demo.signal_fd);
    demo.signal_source = .{ .ctx = &demo, .func = Demo.onSignal };
    try loop.add(demo.signal_fd, Loop.readable, &demo.signal_source);

    try demo.deadline.init(&loop, Demo.onDeadline);
    defer demo.deadline.deinit(&loop);
    const total = close_ns + demo.hold_ns + unlock_pause_ns + open_ns;
    demo.deadline.arm(total + 10 * std.time.ns_per_s, 0);

    const lock = try lock_manager.lock();
    demo.lock = lock;
    lock.setListener(*Demo, Demo.lockListener, &demo);

    for (client.outputs.items) |output| {
        if (!output.ready) continue;
        const surface = try Surface.createLock(gpa, client, &gfx, &loop, output, lock, .{ .ctx = &demo, .draw = Demo.draw, .closed = Demo.closed });
        try demo.surfaces.append(gpa, surface);
        try demo.stats.append(gpa, .{});
    }
    defer for (demo.surfaces.items) |s| s.destroy();

    try loop.run();

    gfx.device.deviceWaitIdle() catch {};
    if (demo.finished) {
        lock.destroy();
    } else {
        lock.unlockAndDestroy();
        std.log.info("unlocked", .{});
    }
    _ = client.display.roundtrip();

    for (demo.surfaces.items, demo.stats.items) |s, st| {
        report(gpa, s.output.name, st.times.items);
        if (st.times.items.len > 0) std.debug.print("  begin wait mean {d:.2} ms, max {d:.2} ms\n", .{ toMs(st.wait_total) / @as(f64, @floatFromInt(st.times.items.len)), toMs(st.wait_max) });
    }
}

fn report(gpa: std.mem.Allocator, name: []const u8, times: []const u64) void {
    if (times.len < 3) {
        std.debug.print("{s}: frames {d}\n", .{ name, times.len });
        return;
    }
    const gaps = gpa.alloc(u64, times.len - 1) catch return;
    defer gpa.free(gaps);
    var over: usize = 0;
    for (gaps, times[0 .. times.len - 1], times[1..]) |*g, a, b| {
        g.* = b - a;
        if (g.* > 16 * ms) over += 1;
    }
    const first_gaps = @min(gaps.len, 4);
    std.mem.sort(u64, gaps[first_gaps..], {}, std.sort.asc(u64));
    const rest = gaps[first_gaps..];
    if (rest.len == 0) return;
    std.debug.print("{s}: frames {d}, gap median {d:.2} ms, p95 {d:.2} ms, max {d:.2} ms, gaps over 16 ms: {d}\n", .{
        name,
        times.len,
        toMs(rest[rest.len / 2]),
        toMs(rest[rest.len * 95 / 100]),
        toMs(rest[rest.len - 1]),
        over,
    });
}

fn toMs(ns: u64) f64 {
    return @as(f64, @floatFromInt(ns)) / ms;
}
