const std = @import("std");
const wayland = @import("wayland");
const vk = @import("vulkan");
const c = @import("c");
const Loop = @import("../Loop.zig");
const Client = @import("../wl/Client.zig");
const Keyboard = @import("../wl/Keyboard.zig");
const Context = @import("../gfx/Context.zig");
const Swapchain = @import("../gfx/Swapchain.zig");
const Surface = @import("../Surface.zig");
const Scene = @import("Scene.zig");
const Auth = @import("Auth.zig");
const Status = @import("Status.zig");
const PointerFocus = @import("../wl/PointerFocus.zig");
const anim = @import("../anim.zig");
const Osk = @import("../osk/Osk.zig");
const Board = @import("../osk/Board.zig");
const layout = @import("layout.zig");

const ext = wayland.client.ext;

const Locker = @This();

pub const Timing = struct {
    close_ms: u32 = 1000,
    open_ms: u32 = 2000,
    unlock_pause_ms: u32 = 1100,
    flash_rise_ms: u32 = 280,
    flash_dim_ms: u32 = 1320,
    fail_rise_ms: u32 = 220,
    fail_dim_ms: u32 = 1500,
    fingerprint_timeout_ms: u32 = 15000,
};

pub const Phase = enum { idle, closing, locked, flashing, releasing, opening };

pub const Mode = enum { animated, instant };

pub const Listener = struct {
    ctx: *anyopaque,
    locked: *const fn (ctx: *anyopaque) void,
    secure: *const fn (ctx: *anyopaque) void,
    released: *const fn (ctx: *anyopaque) void,
    unlocked: *const fn (ctx: *anyopaque) void,
};

const LockSurface = struct {
    surface: *Surface,
    closed_draws: u8 = 0,
};

const unlock_glow = rgb(0xD9C4FF);
const fail_glow = rgb(0xFF6B8B);

const Overlay = struct {
    surface: *Surface,
    release_draws: u32 = 0,
    input: [2][4]i32 = .{ .{ -1, -1, -1, -1 }, .{ -1, -1, -1, -1 } },
};

const release_timeout_ms = 250;
const element_window_ms = 1200;

const Prepared = struct {
    output: *Client.Output,
    scene_output: Scene.Output,
    status: Status.Output = .{},
    board: Board.Output = .{},
};

gpa: std.mem.Allocator,
loop: *Loop,
client: *Client,
gfx: *const Context,
scene: *Scene,
status: Status,
status_content: Status.Content = .{},
status_timer: Loop.Timer = undefined,
timing: Timing = .{},
listener: ?Listener = null,

phase: Phase = .idle,
lock: ?*ext.SessionLockV1 = null,
locked_confirmed: bool = false,
shown: bool = false,
surfaces: std.ArrayList(LockSurface) = .empty,
secure_pending: bool = false,
overlays: std.ArrayList(Overlay) = .empty,
release_timer: Loop.Timer = undefined,
release_deadline: Loop.Timer = undefined,
prepared: std.ArrayList(Prepared) = .empty,
keyboard: ?*Keyboard = null,
pointer_focus: ?*PointerFocus = null,
refocus_timer: Loop.Timer = undefined,
refocus_output: ?*Client.Output = null,
tap_timer: Loop.Timer = undefined,
tap_fired: bool = false,
board: ?Board = null,
own_osk: Osk = .{},
osk: *Osk = undefined,
keyboard_changed: ?*const fn (ctx: *anyopaque) void = null,
slide: anim.Anim = .{},
element_taps: u8 = 0,
element_timer: Loop.Timer = undefined,
key_timer: Loop.Timer = undefined,
repeat_id: ?i32 = null,
repeat_event: Keyboard.Event = undefined,
auth: *Auth,

password: [512]u8 = @splat(0),
password_len: usize = 0,
key_count: u32 = 0,
locked_out: bool = false,
caps_on: bool = false,
fingerprint_active: bool = false,
fingerprint_started_ns: u64 = 0,

progress: anim.Anim = .{},
glow: anim.Anim = .{},
star_glow: anim.Anim = .{},
reveal: anim.Anim = .{},
clear_glow: anim.Anim = .{},
caps: anim.Anim = .{},
lockout: anim.Anim = .{},
fingerprint: anim.Anim = .{},
blink: [5]anim.Anim = @splat(.{}),
glow_color: [3]f32 = unlock_glow,
fail_running_until: u64 = 0,
flash_started_ns: u64 = 0,
unlock_timer: Loop.Timer = undefined,

pub fn create(gpa: std.mem.Allocator, loop: *Loop, client: *Client, gfx: *const Context, scene: *Scene) !*Locker {
    const locker = try gpa.create(Locker);
    errdefer gpa.destroy(locker);
    locker.* = .{
        .gpa = gpa,
        .loop = loop,
        .client = client,
        .gfx = gfx,
        .scene = scene,
        .auth = undefined,
        .status = try Status.init(gpa, gfx, Scene.default_output_format, .{}),
    };
    errdefer locker.status.deinit();
    locker.osk = &locker.own_osk;
    try locker.status_timer.init(loop, statusTick);
    locker.auth = try Auth.create(gpa, loop, .{ .ctx = locker, .finished = authFinished, .error_message = authErrorMessage });
    try locker.unlock_timer.init(loop, deferredUnlock);
    try locker.release_timer.init(loop, releaseNow);
    try locker.release_deadline.init(loop, releaseTimeout);
    try locker.refocus_timer.init(loop, refocusNow);
    try locker.tap_timer.init(loop, tapHold);
    try locker.element_timer.init(loop, elementTapsExpired);
    try locker.key_timer.init(loop, keyRepeat);
    locker.pointer_focus = PointerFocus.create(gpa, client) catch |err| blk: {
        std.log.warn("pointer tracking unavailable: {t}", .{err});
        break :blk null;
    };
    if (locker.pointer_focus) |pf| pf.addTapListener(.{ .ctx = locker, .pressed = onPress, .released = onRelease, .down = onDown, .up = onUp });
    if (client.seat) |seat| {
        locker.keyboard = try Keyboard.create(gpa, loop, client, seat, .{ .ctx = locker, .key = onKey, .caps_changed = onCaps });
    }
    return locker;
}

pub fn destroy(locker: *Locker) void {
    locker.destroySurfaces();
    for (locker.prepared.items) |*p| {
        p.scene_output.destroy(locker.gfx);
        p.status.destroy(locker.gfx);
        p.board.destroy(locker.gfx);
    }
    if (locker.board) |*b| b.deinit();
    locker.status.deinit();
    locker.prepared.deinit(locker.gpa);
    locker.surfaces.deinit(locker.gpa);
    locker.overlays.deinit(locker.gpa);
    if (locker.keyboard) |kb| kb.destroy();
    locker.auth.destroy();
    locker.unlock_timer.deinit(locker.loop);
    locker.release_timer.deinit(locker.loop);
    locker.release_deadline.deinit(locker.loop);
    locker.refocus_timer.deinit(locker.loop);
    locker.tap_timer.deinit(locker.loop);
    locker.element_timer.deinit(locker.loop);
    locker.key_timer.deinit(locker.loop);
    if (locker.pointer_focus) |pf| pf.destroy();
    locker.status_timer.deinit(locker.loop);
    locker.clearPassword();
    locker.gpa.destroy(locker);
}

pub fn prepareOutputs(locker: *Locker) !void {
    locker.status_content = Status.read();
    for (locker.client.outputs.items) |output| {
        if (!output.ready) continue;
        const scale = output.fractionalScale();
        _ = try locker.preparedFor(output, .{ .width = @intCast(output.width), .height = @intCast(output.height) }, scale);
    }
}

pub fn isLocked(locker: *const Locker) bool {
    return locker.lock != null;
}

pub fn isSecure(locker: *const Locker) bool {
    return locker.phase == .locked and locker.locked_confirmed and !locker.secure_pending;
}

pub fn lockNow(locker: *Locker, mode: Mode) !void {
    switch (locker.phase) {
        .locked => return,
        .closing => {
            if (mode == .instant) {
                locker.progress.set(1);
                locker.kick();
            }
            return;
        },
        .flashing, .releasing => {
            locker.cancelUnlock();
            return;
        },
        .idle, .opening => {},
    }
    const manager = locker.client.session_lock orelse return error.NoSessionLock;
    const reopening = locker.phase == .opening;
    try locker.prepareOutputs();
    locker.clearPassword();
    locker.key_count = 0;
    locker.element_taps = 0;
    locker.osk.releaseAll();
    locker.stopRepeat();
    if (locker.osk.open and !locker.ensureBoard()) locker.osk.open = false;
    locker.slide.set(if (locker.osk.open) 1 else 0);
    if (locker.board) |*b| b.version +%= 1;
    locker.glow.set(0);
    locker.star_glow.set(0);
    locker.reveal.set(0);
    locker.clear_glow.set(0);
    locker.fingerprint.set(0);
    locker.glow_color = unlock_glow;
    locker.locked_confirmed = false;
    locker.secure_pending = true;
    switch (mode) {
        .instant => {
            locker.progress.set(1);
            locker.shown = true;
        },
        .animated => if (reopening) {
            locker.progress.stop();
        } else {
            locker.progress.set(0);
            locker.shown = false;
        },
    }
    locker.phase = .closing;
    locker.status_timer.arm(1, 5 * std.time.ns_per_s);

    const lock = try manager.lock();
    locker.lock = lock;
    lock.setListener(*Locker, lockListener, locker);
    for (locker.client.outputs.items) |output| {
        if (!output.ready) continue;
        try locker.createLockSurface(output);
    }
    locker.kick();
}

fn createLockSurface(locker: *Locker, output: *Client.Output) !void {
    const lock = locker.lock orelse return;
    const surface = try Surface.createLock(locker.gpa, locker.client, locker.gfx, locker.loop, output, lock, .{
        .ctx = locker,
        .draw = draw,
        .closed = surfaceClosed,
    });
    errdefer surface.destroy();
    try locker.surfaces.append(locker.gpa, .{ .surface = surface });
}

fn cancelUnlock(locker: *Locker) void {
    locker.release_timer.disarm();
    locker.release_deadline.disarm();
    locker.glow.set(0);
    locker.star_glow.set(0);
    locker.reveal.set(0);
    locker.progress.set(1);
    locker.phase = .locked;
    locker.secure_pending = true;
    for (locker.surfaces.items) |*s| s.closed_draws = 0;
    locker.kick();
}

pub fn outputAdded(locker: *Locker, output: *Client.Output) void {
    _ = locker.preparedFor(output, .{ .width = @intCast(output.width), .height = @intCast(output.height) }, output.fractionalScale()) catch |err| {
        std.log.err("{s}: lock prepare failed: {t}", .{ output.name, err });
    };
    if (locker.lock != null) locker.createLockSurface(output) catch |err| std.log.err("{s}: lock surface failed: {t}", .{ output.name, err });
    if (locker.overlays.items.len > 0) locker.createOverlay(output);
    locker.kick();
}

pub fn outputRemoved(locker: *Locker, output: *Client.Output) void {
    locker.gfx.device.deviceWaitIdle() catch {};
    var i: usize = 0;
    while (i < locker.surfaces.items.len) {
        if (locker.surfaces.items[i].surface.output == output) {
            locker.surfaces.items[i].surface.destroy();
            _ = locker.surfaces.swapRemove(i);
        } else i += 1;
    }
    i = 0;
    while (i < locker.overlays.items.len) {
        if (locker.overlays.items[i].surface.output == output) {
            locker.overlays.items[i].surface.destroy();
            _ = locker.overlays.swapRemove(i);
        } else i += 1;
    }
    i = 0;
    while (i < locker.prepared.items.len) {
        if (locker.prepared.items[i].output == output) {
            locker.prepared.items[i].scene_output.destroy(locker.gfx);
            locker.prepared.items[i].status.destroy(locker.gfx);
            _ = locker.prepared.swapRemove(i);
        } else i += 1;
    }
    if (locker.refocus_output == output) locker.refocus_output = null;
}

pub fn forceUnlock(locker: *Locker) void {
    if (locker.phase == .idle) return;
    locker.finishUnlock();
}

fn destroySurfaces(locker: *Locker) void {
    for (locker.surfaces.items) |s| s.surface.destroy();
    locker.surfaces.clearRetainingCapacity();
}

fn destroyOverlays(locker: *Locker) void {
    for (locker.overlays.items) |o| o.surface.destroy();
    locker.overlays.clearRetainingCapacity();
}

fn createOverlays(locker: *Locker) void {
    if (locker.overlays.items.len > 0 or locker.client.layer_shell == null) return;
    for (locker.client.outputs.items) |output| {
        if (output.ready) locker.createOverlay(output);
    }
}

fn createOverlay(locker: *Locker, output: *Client.Output) void {
    const surface = Surface.createLayer(locker.gpa, locker.client, locker.gfx, locker.loop, output, .{
        .layer = .overlay,
        .anchor = .{ .top = true, .bottom = true, .left = true, .right = true },
        .exclusive_zone = -1,
        .namespace = "melinoe-lock-release",
    }, .{ .ctx = locker, .draw = draw, .closed = surfaceClosed }) catch |err| {
        std.log.warn("release overlay failed on {s}: {t}", .{ output.name, err });
        return;
    };
    surface.setInputRects(&.{});
    locker.overlays.append(locker.gpa, .{ .surface = surface }) catch {
        surface.destroy();
        return;
    };
    surface.setAnimating(true);
}

fn releaseLock(locker: *Locker) void {
    locker.gfx.device.deviceWaitIdle() catch {};
    const held = locker.lock != null;
    if (locker.lock) |lock| {
        if (locker.locked_confirmed) lock.unlockAndDestroy() else lock.destroy();
    }
    locker.lock = null;
    locker.locked_confirmed = false;
    locker.secure_pending = false;
    locker.destroySurfaces();
    _ = locker.client.display.flush();
    if (held) if (locker.listener) |l| l.released(l.ctx);
}

fn finishUnlock(locker: *Locker) void {
    locker.release_timer.disarm();
    locker.release_deadline.disarm();
    locker.releaseLock();
    locker.destroyOverlays();
    _ = locker.client.display.flush();
    locker.phase = .idle;
    locker.shown = false;
    locker.status_timer.disarm();
    locker.stopFingerprint();
    locker.clearPassword();
    if (locker.listener) |l| l.unlocked(l.ctx);
}

fn lockListener(_: *ext.SessionLockV1, event: ext.SessionLockV1.Event, locker: *Locker) void {
    switch (event) {
        .locked => {
            locker.locked_confirmed = true;
            locker.shown = true;
            if (locker.phase == .closing and locker.progress.value < 1) {
                const now = Surface.monotonicNs();
                const remaining = 1 - locker.progress.value;
                locker.progress.run(now, &.{.{ .to = 1, .ms = @intFromFloat(@as(f32, @floatFromInt(locker.timing.close_ms)) * remaining), .ease = .in_out_cubic }});
            }
            locker.kick();
            if (locker.listener) |l| l.locked(l.ctx);
        },
        .finished => {
            std.log.err("session lock refused or ended by the compositor", .{});
            locker.finishUnlock();
        },
    }
}

fn statusTick(timer: *Loop.Timer) void {
    const locker: *Locker = @fieldParentPtr("status_timer", timer);
    const next = Status.read();
    if (std.mem.eql(u8, std.mem.asBytes(&next), std.mem.asBytes(&locker.status_content))) return;
    locker.status_content = next;
    for (locker.surfaces.items) |s| s.surface.requestDraw();
}

fn surfaceClosed(_: *anyopaque, _: *Surface) void {}

fn kick(locker: *Locker) void {
    for (locker.surfaces.items) |s| s.surface.setAnimating(true);
    for (locker.overlays.items) |o| o.surface.setAnimating(true);
}

fn beginRelease(locker: *Locker) void {
    if (locker.overlays.items.len == 0) {
        locker.startOpening(Surface.monotonicNs());
        return;
    }
    locker.phase = .releasing;
    for (locker.overlays.items) |*o| o.release_draws = 0;
    locker.release_deadline.arm(release_timeout_ms * std.time.ns_per_ms, 0);
    locker.kick();
}

fn startOpening(locker: *Locker, now: u64) void {
    locker.phase = .opening;
    locker.progress.run(now, &.{.{ .to = 0, .ms = @intFromFloat(@as(f32, @floatFromInt(locker.timing.open_ms)) * locker.progress.value), .ease = .in_out_cubic }});
    locker.kick();
}

fn releaseNow(timer: *Loop.Timer) void {
    const locker: *Locker = @fieldParentPtr("release_timer", timer);
    locker.completeRelease();
}

fn releaseTimeout(timer: *Loop.Timer) void {
    const locker: *Locker = @fieldParentPtr("release_deadline", timer);
    if (locker.phase != .releasing) return;
    std.log.warn("release overlays not presented within {d} ms, releasing anyway", .{release_timeout_ms});
    locker.completeRelease();
}

fn completeRelease(locker: *Locker) void {
    if (locker.phase != .releasing) return;
    locker.release_deadline.disarm();
    locker.releaseLock();
    locker.startOpening(Surface.monotonicNs());
}

const gap_step: f32 = 10;

fn snapGap(gap: f32, opening: bool) f32 {
    if (gap <= 0 and !opening) return 0;
    return (@floor(@max(gap, 0) / gap_step) + 1) * gap_step;
}

const tap_hold_ms = 100;

fn lockSurfaceFor(locker: *Locker, wl_surface: *wayland.client.wl.Surface) ?*Surface {
    for (locker.surfaces.items) |s| if (s.surface.wl_surface == wl_surface) return s.surface;
    return null;
}

fn centreHit(locker: *Locker, wl_surface: *wayland.client.wl.Surface, start: [2]f64, pos: [2]f64) bool {
    if (locker.phase != .locked or locker.progress.value < 1) return false;
    const surface = locker.lockSurfaceFor(wl_surface) orelse return false;
    const cx = @as(f64, @floatFromInt(surface.logical_width)) / 2;
    const cy = @as(f64, @floatFromInt(surface.logical_height)) / 2;
    if (@abs(start[0] - cx) > 50 or @abs(start[1] - cy) > 50) return false;
    return inCentrePentagon(pos[0] - cx, cy - pos[1]);
}

fn centreTapped(locker: *Locker) void {
    if (locker.tap_fired) return;
    locker.tap_fired = true;
    locker.tap_timer.disarm();
    locker.startFingerprint(Surface.monotonicNs());
    locker.kick();
}

fn onPress(ctx: *anyopaque, wl_surface: *wayland.client.wl.Surface, pos: [2]f64) void {
    const locker: *Locker = @ptrCast(@alignCast(ctx));
    locker.tap_fired = false;
    if (locker.centreHit(wl_surface, pos, pos)) locker.tap_timer.arm(tap_hold_ms * std.time.ns_per_ms, 0);
}

fn onRelease(ctx: *anyopaque, wl_surface: *wayland.client.wl.Surface, start: [2]f64, pos: [2]f64) void {
    const locker: *Locker = @ptrCast(@alignCast(ctx));
    locker.tap_timer.disarm();
    if (locker.centreHit(wl_surface, start, pos)) locker.centreTapped();
    if (locker.elementHit(wl_surface, start)) |a| if (locker.elementHit(wl_surface, pos) == a) locker.elementTapped();
    locker.tap_fired = false;
}

fn elementHit(locker: *Locker, wl_surface: *wayland.client.wl.Surface, pos: [2]f64) ?usize {
    if (locker.phase != .locked or locker.progress.value < 1) return null;
    const surface = locker.lockSurfaceFor(wl_surface) orelse return null;
    const cx = @as(f64, @floatFromInt(surface.logical_width)) / 2;
    const cy = @as(f64, @floatFromInt(surface.logical_height)) / 2;
    for (0..layout.elements.names.len) |i| {
        const at = layout.circlePoint(5, layout.elements.radius, layout.elements.offset, i);
        if (@abs(pos[0] - cx - at[0]) <= 32 and @abs(pos[1] - cy - at[1]) <= 32) return i;
    }
    return null;
}

fn elementTapped(locker: *Locker) void {
    if (locker.element_taps == 0) locker.element_timer.arm(element_window_ms * std.time.ns_per_ms, 0);
    locker.element_taps += 1;
    if (locker.element_taps < 3) return;
    locker.element_taps = 0;
    locker.element_timer.disarm();
    locker.toggleKeyboard();
}

fn ensureBoard(locker: *Locker) bool {
    if (locker.board != null) return true;
    locker.board = Board.init(locker.gpa, locker.gfx, Scene.default_output_format) catch |err| {
        std.log.err("lock keyboard unavailable: {t}", .{err});
        return false;
    };
    return true;
}

pub fn toggleKeyboard(locker: *Locker) void {
    if (!locker.ensureBoard()) return;
    locker.osk.open = !locker.osk.open;
    if (!locker.osk.open) locker.osk.reset();
    locker.board.?.version +%= 1;
    locker.slide.to(Surface.monotonicNs(), if (locker.osk.open) 1 else 0, 220, .out_cubic);
    if (locker.keyboard_changed) |f| if (locker.listener) |l| f(l.ctx);
    locker.kick();
}

fn elementTapsExpired(timer: *Loop.Timer) void {
    const locker: *Locker = @fieldParentPtr("element_timer", timer);
    locker.element_taps = 0;
}

fn onDown(ctx: *anyopaque, id: i32, wl_surface: *wayland.client.wl.Surface, pos: [2]f64) void {
    const locker: *Locker = @ptrCast(@alignCast(ctx));
    if (!locker.osk.open or (locker.phase != .locked and locker.phase != .closing)) return;
    const surface = locker.lockSurfaceFor(wl_surface) orelse return;
    if (!showsKeyboard(locker, surface.output)) return;
    const top = @as(f64, @floatFromInt(surface.logical_height)) - Osk.height;
    const key = locker.osk.keyAt(pos[0], pos[1] - top, @floatFromInt(surface.logical_width)) orelse return;
    var event: Keyboard.Event = .{ .sym = 0, .text = "", .ctrl = false, .repeat = false };
    switch (locker.osk.direct(id, key)) {
        .none, .changed => {},
        .text => |text| event.text = text,
        .backspace => |ctrl| {
            event.sym = c.XKB_KEY_BackSpace;
            event.ctrl = ctrl;
        },
        .enter => event.sym = c.XKB_KEY_Return,
        .escape => event.sym = c.XKB_KEY_Escape,
    }
    if (locker.board) |*b| b.version +%= 1;
    if (event.sym == c.XKB_KEY_BackSpace or event.text.len > 0) {
        locker.repeat_id = id;
        locker.repeat_event = event;
        locker.key_timer.arm(600 * std.time.ns_per_ms, 40 * std.time.ns_per_ms);
    }
    if (event.sym != 0 or event.text.len > 0) onKey(locker, event);
    locker.kick();
}

fn onUp(ctx: *anyopaque, id: i32) void {
    const locker: *Locker = @ptrCast(@alignCast(ctx));
    if (locker.repeat_id == id) locker.stopRepeat();
    if (locker.phase != .locked and locker.phase != .closing and locker.phase != .flashing) return;
    if (!locker.osk.release(id)) return;
    if (locker.board) |*b| b.version +%= 1;
    locker.kick();
}

fn stopRepeat(locker: *Locker) void {
    locker.repeat_id = null;
    locker.key_timer.disarm();
}

fn keyRepeat(timer: *Loop.Timer) void {
    const locker: *Locker = @fieldParentPtr("key_timer", timer);
    if (locker.repeat_id == null or !locker.osk.open or (locker.phase != .locked and locker.phase != .closing)) return locker.stopRepeat();
    onKey(locker, locker.repeat_event);
}

fn showsKeyboard(locker: *const Locker, output: *const Client.Output) bool {
    return locker.client.outputs.items.len == 1 or std.mem.eql(u8, output.name, "eDP-1");
}

fn tapHold(timer: *Loop.Timer) void {
    const locker: *Locker = @fieldParentPtr("tap_timer", timer);
    const pf = locker.pointer_focus orelse return;
    const press = pf.activePress() orelse return;
    if (locker.centreHit(press.surface, press.start, press.now)) locker.centreTapped();
}

fn inCentrePentagon(dx: f64, dy: f64) bool {
    const apothem = 114 * @cos(2 * std.math.pi / 5.0);
    for (0..5) |k| {
        const a = 2 * std.math.pi * @as(f64, @floatFromInt(k)) / 5 + 3 * std.math.pi / 2.0 + std.math.pi / 5.0;
        if (dx * @cos(a) + dy * @sin(a) > apothem) return false;
    }
    return true;
}

fn refocusNow(timer: *Loop.Timer) void {
    const locker: *Locker = @fieldParentPtr("refocus_timer", timer);
    const output = locker.refocus_output orelse return;
    if (locker.pointer_focus) |pf| pf.requestRefocus(output.wl_output);
}

fn overlayFor(locker: *Locker, surface: *Surface) ?*Overlay {
    for (locker.overlays.items) |*o| if (o.surface == surface) return o;
    return null;
}

fn acceptingInput(locker: *const Locker, now: u64) bool {
    return (locker.phase == .closing or locker.phase == .locked) and
        !locker.auth.busy(.password) and now >= locker.fail_running_until;
}

fn clearPassword(locker: *Locker) void {
    std.crypto.secureZero(u8, &locker.password);
    locker.password_len = 0;
}

fn onKey(ctx: *anyopaque, event: Keyboard.Event) void {
    const locker: *Locker = @ptrCast(@alignCast(ctx));
    const now = Surface.monotonicNs();
    if (!locker.acceptingInput(now)) return;
    switch (event.sym) {
        c.XKB_KEY_Escape => {
            locker.clearPassword();
            locker.clearAnim(now);
        },
        c.XKB_KEY_BackSpace => {
            if (locker.password_len == 0) {
                locker.clearAnim(now);
            } else if (event.ctrl) {
                locker.clearPassword();
                locker.keyPulse(now);
            } else {
                locker.password_len = prevCodepoint(locker.password[0..locker.password_len]);
                std.crypto.secureZero(u8, locker.password[locker.password_len..]);
                locker.keyPulse(now);
            }
        },
        c.XKB_KEY_Return, c.XKB_KEY_KP_Enter => {
            if (locker.password_len == 0) locker.startFingerprint(now) else locker.submit();
        },
        else => {
            if (event.text.len == 0 or event.ctrl) return;
            if (event.text[0] < 32 or event.text[0] == 127) return;
            if (locker.password_len + event.text.len > locker.password.len) return;
            @memcpy(locker.password[locker.password_len..][0..event.text.len], event.text);
            locker.password_len += event.text.len;
            locker.keyPulse(now);
        },
    }
    locker.kick();
}

fn prevCodepoint(s: []const u8) usize {
    var i = s.len;
    while (i > 0) {
        i -= 1;
        if (s[i] & 0xC0 != 0x80) return i;
    }
    return 0;
}

fn onCaps(ctx: *anyopaque, on: bool) void {
    const locker: *Locker = @ptrCast(@alignCast(ctx));
    if (locker.osk.followCaps(on)) if (locker.board) |*board| {
        board.version +%= 1;
    };
    locker.caps_on = on;
    locker.caps.to(Surface.monotonicNs(), if (on) 1 else 0, 350, .in_out_quad);
    locker.kick();
}

fn keyPulse(locker: *Locker, now: u64) void {
    locker.key_count += 1;
    const k: i64 = @intCast(locker.key_count);
    const slot: usize = @intCast(@mod(2 - (k - 1), 5));
    locker.blink[slot].run(now, &.{
        .{ .to = 1, .ms = 60, .ease = .out_cubic },
        .{ .to = 0, .ms = 450, .ease = .out_quad },
    });
}

fn clearAnim(locker: *Locker, now: u64) void {
    locker.clear_glow.run(now, &.{
        .{ .to = 1, .ms = 90, .ease = .out_cubic },
        .{ .to = 0, .ms = 600, .ease = .out_quad },
    });
}

fn submit(locker: *Locker) void {
    if (locker.auth.busy(.password)) return;
    locker.auth.start(.password, locker.password[0..locker.password_len]) catch |err| {
        std.log.err("auth start failed: {t}", .{err});
        locker.authFailed(Surface.monotonicNs(), false);
    };
    locker.clearPassword();
}

fn startFingerprint(locker: *Locker, now: u64) void {
    locker.fingerprint_started_ns = now;
    if (locker.fingerprint_active) return;
    locker.fingerprint_active = true;
    locker.fingerprint.to(now, 1, 350, .out_cubic);
    locker.auth.start(.fingerprint, "") catch {
        locker.stopFingerprint();
    };
}

fn stopFingerprint(locker: *Locker) void {
    if (!locker.fingerprint_active) return;
    locker.fingerprint_active = false;
    locker.auth.cancel(.fingerprint);
    locker.fingerprint.to(Surface.monotonicNs(), 0, 350, .out_cubic);
}

fn authFinished(ctx: *anyopaque, kind: Auth.Kind, result: Auth.Result) void {
    const locker: *Locker = @ptrCast(@alignCast(ctx));
    const now = Surface.monotonicNs();
    if (kind == .fingerprint) {
        locker.fingerprint_active = false;
        locker.fingerprint.to(now, 0, 350, .out_cubic);
        if (result == .success) locker.flashUnlock(now);
        locker.kick();
        return;
    }
    if (result == .success) {
        locker.locked_out = false;
        locker.lockout.to(now, 0, 400, .linear);
        locker.flashUnlock(now);
    } else {
        locker.authFailed(now, result == .max_tries);
    }
    locker.kick();
}

fn authErrorMessage(ctx: *anyopaque, kind: Auth.Kind) void {
    const locker: *Locker = @ptrCast(@alignCast(ctx));
    if (kind == .fingerprint and locker.fingerprint_active) {
        const now = Surface.monotonicNs();
        if (now >= locker.fail_running_until) locker.failAnim(now);
        locker.kick();
    }
}

fn authFailed(locker: *Locker, now: u64, max_tries: bool) void {
    locker.locked_out = max_tries;
    locker.lockout.to(now, if (max_tries) 1 else 0, 400, .linear);
    locker.failAnim(now);
}

fn failAnim(locker: *Locker, now: u64) void {
    locker.star_glow.stop();
    locker.glow_color = fail_glow;
    locker.glow.run(now, &.{
        .{ .to = 1, .ms = locker.timing.fail_rise_ms, .ease = .out_cubic },
        .{ .to = 0, .ms = locker.timing.fail_dim_ms, .ease = .out_quad },
    });
    locker.fail_running_until = now + @as(u64, locker.timing.fail_rise_ms + locker.timing.fail_dim_ms) * std.time.ns_per_ms;
}

fn flashUnlock(locker: *Locker, now: u64) void {
    if (locker.phase != .closing and locker.phase != .locked) return;
    locker.stopFingerprint();
    locker.phase = .flashing;
    locker.flash_started_ns = now;
    locker.glow_color = unlock_glow;
    locker.fail_running_until = 0;
    const steps = [_]anim.Step{
        .{ .to = 1, .ms = locker.timing.flash_rise_ms, .ease = .out_cubic },
        .{ .to = 0, .ms = locker.timing.flash_dim_ms, .ease = .out_quad },
    };
    locker.glow.run(now, &steps);
    locker.star_glow.run(now, &steps);
    locker.reveal.run(now, steps[0..1]);
}

fn advance(locker: *Locker, now: u64) void {
    locker.progress.update(now);
    locker.glow.update(now);
    locker.star_glow.update(now);
    locker.reveal.update(now);
    locker.clear_glow.update(now);
    locker.caps.update(now);
    locker.lockout.update(now);
    locker.fingerprint.update(now);
    locker.slide.update(now);
    for (&locker.blink) |*b| b.update(now);

    if (locker.fingerprint_active and now - locker.fingerprint_started_ns > @as(u64, locker.timing.fingerprint_timeout_ms) * std.time.ns_per_ms) {
        locker.stopFingerprint();
    }

    switch (locker.phase) {
        .closing => if (locker.progress.value >= 1 and !locker.progress.active()) {
            locker.phase = .locked;
            locker.createOverlays();
        },
        .flashing => if (now - locker.flash_started_ns >= @as(u64, locker.timing.unlock_pause_ms) * std.time.ns_per_ms) {
            locker.createOverlays();
            locker.beginRelease();
        },
        else => {},
    }
}

fn animating(locker: *const Locker) bool {
    if (locker.phase == .closing or locker.phase == .flashing or locker.phase == .releasing or locker.phase == .opening) return true;
    if (locker.secure_pending) return true;
    if (locker.fingerprint_active) return true;
    const anims = [_]*const anim.Anim{ &locker.progress, &locker.glow, &locker.star_glow, &locker.reveal, &locker.clear_glow, &locker.caps, &locker.lockout, &locker.fingerprint, &locker.slide };
    for (anims) |a| if (a.active()) return true;
    for (&locker.blink) |*b| if (b.active()) return true;
    return false;
}

fn currentFrame(locker: *const Locker, now: u64) Scene.Frame {
    const pulse: f32 = if (locker.fingerprint.value > 0) blk: {
        const t = @as(f32, @floatFromInt((now - locker.fingerprint_started_ns) % (3000 * std.time.ns_per_ms))) / @as(f32, 1500 * std.time.ns_per_ms);
        const s = if (t < 1) anim.Ease.in_out_sine.apply(t) else 1 - anim.Ease.in_out_sine.apply(t - 1);
        break :blk 0.4 + 0.6 * s;
    } else 0;
    var blink: [5]f32 = undefined;
    for (&blink, locker.blink) |*b, a| b.* = a.value;
    return .{
        .progress = if (locker.shown) locker.progress.value else 0,
        .reveal = locker.reveal.value,
        .star_glow = locker.star_glow.value,
        .glow = locker.glow.value,
        .glow_color = locker.glow_color,
        .hdr_glow = locker.phase == .flashing or locker.phase == .releasing or locker.phase == .opening,
        .clear_glow = locker.clear_glow.value,
        .fingerprint = locker.fingerprint.value * pulse,
        .caps = locker.caps.value,
        .lockout = locker.lockout.value,
        .blink = blink,
    };
}

fn draw(ctx: *anyopaque, surface: *Surface, info: Surface.DrawInfo) void {
    const locker: *Locker = @ptrCast(@alignCast(ctx));
    const now = info.now_ns;
    if (locker.phase != .releasing) locker.advance(now);
    const frame = locker.currentFrame(now);
    const overlay = locker.overlayFor(surface);
    {
        const lw: f32 = @floatFromInt(info.logical_width);
        const lh: i32 = @intCast(info.logical_height);
        const half = @floor(lw / 2);
        const p = if (frame.progress > 0) std.math.clamp(frame.progress, 0, 1) else 0;
        const left_end = half * p;
        const right_start = lw - (lw - half) * p;
        const opening = locker.phase == .opening;
        const left_w: i32 = @intFromFloat(@max(0, half - snapGap(half - left_end, opening)));
        const right_x: i32 = @intFromFloat(@min(lw, half + snapGap(right_start - half, opening)));
        const lw_i: i32 = @intCast(info.logical_width);
        const doors = [2][4]i32{ .{ 0, 0, left_w, lh }, .{ right_x, 0, lw_i - right_x, lh } };
        if (overlay) |o| {
            var input = doors;
            if (locker.osk.open and showsKeyboard(locker, surface.output) and (locker.phase == .releasing or locker.phase == .opening)) {
                for (&input) |*r| r[3] = @max(0, lh - Osk.height);
            }
            if (!std.meta.eql(input, o.input)) {
                o.input = input;
                surface.setInputRects(&input);
                if (locker.pointer_focus) |pf| if (pf.pointerOn(surface.wl_surface)) |pos| {
                    const px: i32 = @intFromFloat(@floor(pos[0]));
                    if (px >= left_w and px < right_x) {
                        locker.refocus_output = surface.output;
                        locker.refocus_timer.arm(1, 0);
                    }
                };
            }
        }
        if (locker.scene.wallpaper_opaque and p > 0) {
            surface.setOpaqueRects(&doors);
        } else surface.setOpaqueRects(&.{});
    }

    Swapchain.beginRendering(info.frame, .{ 0, 0, 0, 0 });
    if (frame.progress > 0) {
        if (locker.preparedFor(surface.output, info.frame.extent, info.scale)) |prepared| {
            prepared.scene_output.record(locker.scene, info.frame.cmd, frame, info.color.outScale(), true);
            const w: f32 = @floatFromInt(info.frame.extent.width);
            const half = @floor(w / 2);
            const right_edge = w + (w - half) * (1 - frame.progress);
            const keyboard_px: f32 = if (locker.slide.value > 0 and showsKeyboard(locker, surface.output)) Osk.height * info.scale * locker.slide.value else 0;
            locker.status.record(&prepared.status, info.frame.cmd, .{ info.frame.extent.width, info.frame.extent.height - @as(u32, @intFromFloat(@round(keyboard_px))) }, right_edge, info.color.outScale(), true);
            if (keyboard_px > 0) if (locker.board) |*board| {
                if (board.update(&prepared.board, locker.osk, info.frame.extent.width, info.scale)) {
                    board.record(&prepared.board, info.frame.cmd, .{ info.frame.extent.width, info.frame.extent.height }, locker.slide.value, info.color.outScale());
                } else |err| std.log.err("lock keyboard: {t}", .{err});
            };
        } else |err| std.log.err("lock prepare failed: {t}", .{err});
    }
    info.frame.cmd.endRendering();

    if (locker.secure_pending and locker.locked_confirmed and frame.progress >= 1) {
        for (locker.surfaces.items) |*ls| if (ls.surface == surface) {
            ls.closed_draws +|= 1;
        };
        var all = locker.surfaces.items.len > 0;
        for (locker.surfaces.items) |ls| if (ls.closed_draws < 2) {
            all = false;
        };
        if (all) {
            locker.secure_pending = false;
            if (locker.listener) |l| l.secure(l.ctx);
        }
    }

    if (overlay) |o| if (locker.phase == .releasing) {
        o.release_draws += 1;
        var all = true;
        for (locker.overlays.items) |other| if (other.release_draws < 2) {
            all = false;
        };
        if (all) locker.release_timer.arm(1, 0);
    };

    if (locker.phase == .opening and !locker.progress.active() and locker.progress.value <= 0) {
        surface.setAnimating(false);
        locker.unlock_timer.arm(1, 0);
        return;
    }
    surface.setAnimating(locker.shown and locker.animating());
}

fn deferredUnlock(timer: *Loop.Timer) void {
    const locker: *Locker = @fieldParentPtr("unlock_timer", timer);
    if (locker.phase == .opening) locker.finishUnlock();
}

fn preparedFor(locker: *Locker, output: *Client.Output, extent: vk.Extent2D, scale: f32) !*Prepared {
    const p = try locker.preparedScene(output, extent, scale);
    _ = locker.status.update(&p.status, &locker.status_content, scale) catch |err| std.log.err("status text failed: {t}", .{err});
    return p;
}

fn preparedScene(locker: *Locker, output: *Client.Output, extent: vk.Extent2D, scale: f32) !*Prepared {
    for (locker.prepared.items) |*p| {
        if (p.output != output) continue;
        if (p.scene_output.width == extent.width and p.scene_output.height == extent.height and @abs(p.scene_output.scale - scale) < 0.001) return p;
        std.log.warn("{s}: re-preparing lock for {d}x{d} at {d}", .{ output.name, extent.width, extent.height, scale });
        p.scene_output.destroy(locker.gfx);
        p.scene_output = try locker.scene.prepare(locker.gpa, extent.width, extent.height, scale);
        return p;
    }
    try locker.prepared.append(locker.gpa, .{ .output = output, .scene_output = try locker.scene.prepare(locker.gpa, extent.width, extent.height, scale) });
    return &locker.prepared.items[locker.prepared.items.len - 1];
}

fn rgb(hex: u24) [3]f32 {
    return .{
        @as(f32, @floatFromInt((hex >> 16) & 0xff)) / 255,
        @as(f32, @floatFromInt((hex >> 8) & 0xff)) / 255,
        @as(f32, @floatFromInt(hex & 0xff)) / 255,
    };
}
