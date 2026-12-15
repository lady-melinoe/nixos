const std = @import("std");
const vk = @import("vulkan");
const c = @import("c");
const wayland = @import("wayland");
const Loop = @import("../Loop.zig");
const Client = @import("../wl/Client.zig");
const Keyboard = @import("../wl/Keyboard.zig");
const Osk = @import("../osk/Osk.zig");
const Board = @import("../osk/Board.zig");
const anim = @import("../anim.zig");
const sys = @import("../sys.zig");
const Scene = @import("Scene.zig");
const Locker = @import("Locker.zig");

const Keypad = @This();

const slide_ms = 220;
const repeat_delay_ms = 600;
const repeat_interval_ms = 40;

board: ?Board = null,
own_osk: Osk = .{},
osk: *Osk = undefined,
slide: anim.Anim = .{},
repeat_id: ?i32 = null,
repeat_event: Keyboard.Event = undefined,
repeat_timer: Loop.Timer = undefined,

fn host(keys: *Keypad) *Locker {
    return @alignCast(@fieldParentPtr("keys", keys));
}

pub fn init(keys: *Keypad, loop: *Loop) !void {
    keys.osk = &keys.own_osk;
    try keys.repeat_timer.init(loop, onRepeat);
}

pub fn deinit(keys: *Keypad, loop: *Loop) void {
    if (keys.board) |*b| b.deinit();
    keys.repeat_timer.deinit(loop);
}

pub fn redraw(keys: *Keypad) void {
    if (keys.board) |*b| b.version +%= 1;
}

fn ensureBoard(keys: *Keypad) bool {
    if (keys.board != null) return true;
    const locker = keys.host();
    keys.board = Board.init(locker.gpa, locker.gfx, Scene.default_output_format) catch |err| {
        std.log.err("lock keyboard unavailable: {t}", .{err});
        return false;
    };
    return true;
}

pub fn prepare(keys: *Keypad) void {
    keys.osk.releaseAll();
    keys.stopRepeat();
    if (keys.osk.open and !keys.ensureBoard()) keys.osk.open = false;
    keys.slide.set(if (keys.osk.open) 1 else 0);
    keys.redraw();
}

pub fn toggle(keys: *Keypad) bool {
    if (!keys.ensureBoard()) return false;
    keys.osk.open = !keys.osk.open;
    if (!keys.osk.open) keys.osk.reset();
    keys.redraw();
    keys.slide.to(sys.monotonicNs(), if (keys.osk.open) 1 else 0, slide_ms, .out_cubic);
    return true;
}

pub fn showsOn(keys: *Keypad, output: *const Client.Output) bool {
    return keys.host().client.outputs.items.len == 1 or std.mem.eql(u8, output.name, "eDP-1");
}

pub fn down(keys: *Keypad, id: i32, wl_surface: *wayland.client.wl.Surface, pos: [2]f64) ?Keyboard.Event {
    const locker = keys.host();
    if (!keys.osk.open or (locker.phase != .locked and locker.phase != .closing)) return null;
    const surface = locker.lockSurfaceFor(wl_surface) orelse return null;
    if (!keys.showsOn(surface.output)) return null;
    const top = @as(f64, @floatFromInt(surface.logical_height)) - Osk.height;
    const key = keys.osk.keyAt(pos[0], pos[1] - top, @floatFromInt(surface.logical_width)) orelse return null;
    var event: Keyboard.Event = .{ .sym = 0, .text = "", .ctrl = false, .repeat = false };
    switch (keys.osk.direct(id, key)) {
        .none, .changed => {},
        .text => |text| event.text = text,
        .backspace => |ctrl| {
            event.sym = c.XKB_KEY_BackSpace;
            event.ctrl = ctrl;
        },
        .enter => event.sym = c.XKB_KEY_Return,
        .escape => event.sym = c.XKB_KEY_Escape,
    }
    keys.redraw();
    if (event.sym == c.XKB_KEY_BackSpace or event.text.len > 0) {
        keys.repeat_id = id;
        keys.repeat_event = event;
        keys.repeat_timer.arm(repeat_delay_ms * std.time.ns_per_ms, repeat_interval_ms * std.time.ns_per_ms);
    }
    return event;
}

pub fn up(keys: *Keypad, id: i32) bool {
    const locker = keys.host();
    if (keys.repeat_id == id) keys.stopRepeat();
    if (locker.phase != .locked and locker.phase != .closing and locker.phase != .flashing) return false;
    if (!keys.osk.release(id)) return false;
    keys.redraw();
    return true;
}

fn stopRepeat(keys: *Keypad) void {
    keys.repeat_id = null;
    keys.repeat_timer.disarm();
}

fn onRepeat(timer: *Loop.Timer) void {
    const keys: *Keypad = @fieldParentPtr("repeat_timer", timer);
    const locker = keys.host();
    if (keys.repeat_id == null or !keys.osk.open or (locker.phase != .locked and locker.phase != .closing)) return keys.stopRepeat();
    Locker.onKey(locker, keys.repeat_event);
}

pub fn height(keys: *Keypad, output: *const Client.Output, scale: f32) f32 {
    return if (keys.slide.value > 0 and keys.showsOn(output)) Osk.height * scale * keys.slide.value else 0;
}

pub fn record(keys: *Keypad, out: *Board.Output, cmd: vk.CommandBufferProxy, target: [2]u32, scale: f32, out_scale: f32) void {
    const board = if (keys.board) |*b| b else return;
    if (board.update(out, keys.osk, target[0], scale)) {
        board.record(out, cmd, target, keys.slide.value, out_scale);
    } else |err| std.log.err("lock keyboard: {t}", .{err});
}
