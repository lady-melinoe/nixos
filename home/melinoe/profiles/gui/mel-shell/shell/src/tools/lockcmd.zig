const std = @import("std");
const Loop = @import("../Loop.zig");
const Signals = @import("../Signals.zig");
const Client = @import("../wl/Client.zig");
const Context = @import("../gfx/Context.zig");
const Surface = @import("../Surface.zig");
const Scene = @import("../lock/Scene.zig");
const Config = @import("../Config.zig");
const Locker = @import("../lock/Locker.zig");
const hyprland = @import("../compositor/hyprland.zig");
const sys = @import("../sys.zig");

const linux = std.os.linux;

pub const Options = struct {
    wallpaper: []const u8,
    glyph_dir: []const u8,
    environ: *const std.process.Environ.Map,
    test_seconds: ?f32 = null,
    validation: bool = false,
};

const App = struct {
    loop: *Loop,
    locker: *Locker,
    deadline: Loop.Timer = undefined,
    signals: Signals = .{},

    fn unlocked(ctx: *anyopaque) void {
        const app: *App = @ptrCast(@alignCast(ctx));
        std.log.info("unlocked", .{});
        app.loop.stop();
    }

    fn noop(_: *anyopaque) void {}

    fn onDeadline(timer: *Loop.Timer) void {
        const app: *App = @fieldParentPtr("deadline", timer);
        std.log.warn("test deadline reached, unlocking", .{});
        app.locker.forceUnlock();
    }

    fn onSignal(ctx: *anyopaque, signal: u32) void {
        const app: *App = @ptrCast(@alignCast(ctx));
        std.log.warn("signal {d}: unlocking (test build)", .{signal});
        app.locker.forceUnlock();
    }
};

pub fn run(gpa: std.mem.Allocator, io: std.Io, options: Options) !void {
    const mask = Signals.set(&.{ .INT, .TERM, .HUP });
    Signals.block(&mask);

    var loop = try Loop.init();
    defer loop.deinit();
    const client = try Client.create(gpa);
    defer client.destroy();
    try client.attach(&loop);

    var gfx = try Context.init(gpa, .{ .validation = options.validation });
    defer gfx.deinit();
    const scene = try Scene.init(gpa, io, &gfx, .{ .wallpaper = options.wallpaper, .glyph_dir = options.glyph_dir });
    defer scene.deinit(gpa);

    for (client.outputs.items) |output| output.sdr_white_nits = hyprland.sdrWhite(gpa, options.environ, output.name);

    const config = Config.load(gpa, io, options.environ);
    const locker = try Locker.create(gpa, &loop, client, &gfx, scene, config.lock.timing);
    defer locker.destroy();
    var app: App = .{ .loop = &loop, .locker = locker };
    locker.listener = .{ .ctx = &app, .locked = App.noop, .secure = App.noop, .released = App.noop, .unlocked = App.unlocked };

    defer app.signals.close();
    try app.signals.listen(&loop, &mask, .{ .ctx = &app, .func = App.onSignal });

    try app.deadline.init(&loop, App.onDeadline);
    defer app.deadline.deinit(&loop);
    if (options.test_seconds) |s| app.deadline.arm(@intFromFloat(s * std.time.ns_per_s), 0);

    const t0 = sys.monotonicNs();
    try locker.prepareOutputs();
    std.log.info("lock ready in {d:.0} ms", .{@as(f64, @floatFromInt(sys.monotonicNs() - t0)) / std.time.ns_per_ms});
    if (options.environ.get("MEL_LOCK_AFTER_PID")) |pid_text| {
        const pid = try std.fmt.parseInt(i32, pid_text, 10);
        std.log.info("waiting for pid {d} to exit before locking", .{pid});
        while (linux.errno(linux.kill(pid, @fromBackingInt(@intCast(0)))) == .SUCCESS) {
            var ts: linux.timespec = .{ .sec = 0, .nsec = 2 * std.time.ns_per_ms };
            _ = linux.nanosleep(&ts, null);
        }
        _ = client.display.roundtrip();
    }
    try locker.lockNow(.animated);
    try loop.run();
    _ = client.display.roundtrip();
}
