const std = @import("std");
const Loop = @import("../Loop.zig");
const Client = @import("../wl/Client.zig");
const Context = @import("../gfx/Context.zig");
const Surface = @import("../Surface.zig");
const Scene = @import("../lock/Scene.zig");
const Locker = @import("../lock/Locker.zig");
const Bus = @import("../dbus/Bus.zig");
const Logind = @import("Logind.zig");
const Service = @import("Service.zig");
const Mpris = @import("Mpris.zig");
const Bar = @import("../bar/Bar.zig");
const Tray = @import("../bar/Tray.zig");
const Osk = @import("../osk/Osk.zig");
const VirtualKeyboard = @import("../wl/VirtualKeyboard.zig");
const hyprland = @import("../compositor/hyprland.zig");

const linux = std.os.linux;
const Shell = @This();

pub const Options = struct {
    wallpaper: []const u8,
    glyph_dir: []const u8,
    environ: *const std.process.Environ.Map,
    start_locked: bool = false,
    test_unlock_seconds: ?f32 = null,
    validation: bool = false,
};

gpa: std.mem.Allocator,
options: Options,
loop: *Loop,
client: *Client,
locker: *Locker,
user_bus: ?*Bus = null,
system_bus: ?*Bus = null,
logind: ?*Logind = null,
service: ?*Service = null,
bar: ?*Bar = null,
tray: ?*Tray = null,
osk: Osk = .{},
sleep_pending: bool = false,
signal_fd: i32 = -1,
signal_source: Loop.Source = undefined,
test_timer: Loop.Timer = undefined,

pub fn run(gpa: std.mem.Allocator, io: std.Io, options: Options) !void {
    var mask = linux.sigemptyset();
    linux.sigaddset(&mask, .INT);
    linux.sigaddset(&mask, .TERM);
    _ = linux.sigprocmask(linux.SIG.BLOCK, &mask, null);

    const t0 = Surface.monotonicNs();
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

    const locker = try Locker.create(gpa, &loop, client, &gfx, scene);
    defer locker.destroy();

    var shell: Shell = .{ .gpa = gpa, .options = options, .loop = &loop, .client = client, .locker = locker };
    shell.osk.keyboard = VirtualKeyboard.create(gpa, client) catch |err| blk: {
        std.log.warn("on-screen keyboard cannot type: {t}", .{err});
        break :blk null;
    };
    defer if (shell.osk.keyboard) |k| {
        shell.osk.releaseAll();
        k.destroy();
    };
    locker.osk = &shell.osk;
    locker.keyboard_changed = onKeyboardChanged;
    locker.listener = .{ .ctx = &shell, .locked = onLocked, .secure = onSecure, .released = onReleased, .unlocked = onUnlocked };
    client.listener = .{ .ctx = &shell, .output_added = onOutputAdded, .output_removed = onOutputRemoved };

    try shell.test_timer.init(&loop, onTestTimer);
    defer shell.test_timer.deinit(&loop);
    shell.signal_fd = @intCast(linux.signalfd(-1, &mask, linux.SFD.CLOEXEC | linux.SFD.NONBLOCK));
    defer _ = linux.close(shell.signal_fd);
    shell.signal_source = .{ .ctx = &shell, .func = onSignal };
    try loop.add(shell.signal_fd, Loop.readable, &shell.signal_source);

    try locker.prepareOutputs();

    shell.system_bus = Bus.open(gpa, &loop, .system) catch null;
    defer if (shell.system_bus) |b| b.close();
    if (shell.system_bus) |bus| {
        shell.logind = Logind.create(gpa, bus, .{ .ctx = &shell, .lock = onLogindLock, .prepare_for_sleep = onPrepareForSleep, .resumed = onResumed }) catch |err| blk: {
            std.log.warn("logind integration unavailable: {t}", .{err});
            break :blk null;
        };
    }
    defer if (shell.logind) |l| l.destroy();

    const relock = if (shell.logind) |l| l.locked_hint else false;
    if (options.start_locked or relock) {
        if (relock) std.log.warn("session was locked when the shell started, locking again", .{});
        shell.requestLock(.instant);
    }

    shell.user_bus = try Bus.open(gpa, &loop, .user);
    defer if (shell.user_bus) |b| b.close();
    shell.service = try Service.create(gpa, shell.user_bus.?, .{ .ctx = &shell, .lock = onServiceLock, .locked = serviceLocked, .keyboard = onServiceKeyboard });
    defer if (shell.service) |s| s.destroy();

    shell.tray = Tray.create(gpa, shell.user_bus.?, options.environ) catch |err| blk: {
        std.log.warn("tray unavailable: {t}", .{err});
        break :blk null;
    };
    defer if (shell.tray) |t| t.destroy();

    shell.bar = Bar.create(gpa, &loop, client, &gfx, options.environ, locker.pointer_focus, &shell.osk, .{ .ctx = &shell, .lock = onBarLock }, shell.system_bus, shell.tray) catch |err| blk: {
        std.log.err("bar unavailable: {t}", .{err});
        break :blk null;
    };
    defer if (shell.bar) |b| b.destroy();

    std.log.info("mel-shell ready in {d:.0} ms", .{@as(f64, @floatFromInt(Surface.monotonicNs() - t0)) / std.time.ns_per_ms});
    try loop.run();

    if (locker.isLocked()) {
        if (options.test_unlock_seconds != null) {
            locker.forceUnlock();
        } else {
            std.log.warn("exiting while locked: the compositor keeps the session locked until mel-shell restarts", .{});
        }
    }
    _ = client.display.roundtrip();
}

fn requestLock(shell: *Shell, mode: Locker.Mode) void {
    const was_locked = shell.locker.isLocked();
    if (shell.user_bus) |bus| if (!was_locked) Mpris.pauseAll(bus);
    shell.locker.lockNow(mode) catch |err| {
        std.log.err("lock failed: {t}", .{err});
        return;
    };
    if (shell.options.test_unlock_seconds) |s| if (!was_locked) shell.test_timer.arm(@intFromFloat(s * std.time.ns_per_s), 0);
}

fn onServiceLock(ctx: *anyopaque, immediate: bool) void {
    const shell: *Shell = @ptrCast(@alignCast(ctx));
    std.log.info("{s} requested over D-Bus", .{if (immediate) "immediate lock" else "lock"});
    shell.requestLock(if (immediate) .instant else .animated);
}

fn onBarLock(ctx: *anyopaque) void {
    const shell: *Shell = @ptrCast(@alignCast(ctx));
    std.log.info("lock requested from the bar", .{});
    shell.requestLock(.animated);
}

fn onServiceKeyboard(ctx: *anyopaque) void {
    const shell: *Shell = @ptrCast(@alignCast(ctx));
    if (shell.locker.isLocked()) shell.locker.toggleKeyboard() else if (shell.bar) |b| b.toggleKeyboard();
}

fn onKeyboardChanged(ctx: *anyopaque) void {
    const shell: *Shell = @ptrCast(@alignCast(ctx));
    if (shell.bar) |b| b.syncKeyboard();
}

fn serviceLocked(ctx: *anyopaque) bool {
    const shell: *Shell = @ptrCast(@alignCast(ctx));
    return shell.locker.isLocked();
}

fn onLogindLock(ctx: *anyopaque) void {
    const shell: *Shell = @ptrCast(@alignCast(ctx));
    std.log.info("lock requested by logind", .{});
    shell.requestLock(.animated);
}

fn onPrepareForSleep(ctx: *anyopaque) void {
    const shell: *Shell = @ptrCast(@alignCast(ctx));
    std.log.info("preparing for sleep", .{});
    shell.requestLock(.instant);
    if (shell.locker.isSecure()) {
        if (shell.logind) |l| l.releaseInhibitor();
    } else {
        shell.sleep_pending = true;
    }
}

fn onResumed(ctx: *anyopaque) void {
    const shell: *Shell = @ptrCast(@alignCast(ctx));
    shell.sleep_pending = false;
    std.log.info("resumed", .{});
}

fn onLocked(ctx: *anyopaque) void {
    const shell: *Shell = @ptrCast(@alignCast(ctx));
    if (shell.logind) |l| l.setLockedHint(true);
}

fn onSecure(ctx: *anyopaque) void {
    const shell: *Shell = @ptrCast(@alignCast(ctx));
    if (shell.sleep_pending) {
        shell.sleep_pending = false;
        std.log.info("lock presented, letting sleep continue", .{});
        if (shell.logind) |l| l.releaseInhibitor();
    }
}

fn onReleased(ctx: *anyopaque) void {
    const shell: *Shell = @ptrCast(@alignCast(ctx));
    shell.test_timer.disarm();
    if (shell.logind) |l| l.setLockedHint(false);
}

fn onUnlocked(_: *anyopaque) void {
    std.log.info("unlocked", .{});
}

fn onOutputAdded(ctx: *anyopaque, output: *Client.Output) void {
    const shell: *Shell = @ptrCast(@alignCast(ctx));
    output.sdr_white_nits = hyprland.sdrWhite(shell.gpa, shell.options.environ, output.name);
    std.log.info("output added: {s}", .{output.name});
    shell.locker.outputAdded(output);
    if (shell.bar) |b| b.outputAdded(output);
}

fn onOutputRemoved(ctx: *anyopaque, output: *Client.Output) void {
    const shell: *Shell = @ptrCast(@alignCast(ctx));
    std.log.info("output removed: {s}", .{output.name});
    shell.locker.outputRemoved(output);
    if (shell.bar) |b| b.outputRemoved(output);
}

fn onTestTimer(timer: *Loop.Timer) void {
    const shell: *Shell = @fieldParentPtr("test_timer", timer);
    std.log.warn("test unlock deadline reached", .{});
    shell.locker.forceUnlock();
}

fn onSignal(ctx: *anyopaque, _: u32) void {
    const shell: *Shell = @ptrCast(@alignCast(ctx));
    var info: linux.signalfd_siginfo = undefined;
    _ = linux.read(shell.signal_fd, @ptrCast(&info), @sizeOf(linux.signalfd_siginfo));
    std.log.info("signal {d}, exiting", .{info.signo});
    shell.loop.stop();
}
