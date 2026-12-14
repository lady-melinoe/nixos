const std = @import("std");
const wayland = @import("wayland");
const c = @import("c");
const Loop = @import("../Loop.zig");
const Client = @import("Client.zig");

const wl = wayland.client.wl;
const linux = std.os.linux;

const Keyboard = @This();

pub const Event = struct {
    sym: u32,
    text: []const u8,
    ctrl: bool,
    repeat: bool,
};

pub const Listener = struct {
    ctx: *anyopaque,
    key: *const fn (ctx: *anyopaque, event: Event) void,
    caps_changed: *const fn (ctx: *anyopaque, caps: bool) void,
};

gpa: std.mem.Allocator,
client: *Client,
seat: *wl.Seat,
keyboard: ?*wl.Keyboard = null,
listener: Listener,
xkb: *c.xkb_context,
keymap: ?*c.xkb_keymap = null,
state: ?*c.xkb_state = null,
caps: bool = false,
repeat_rate: i32 = 25,
repeat_delay: i32 = 600,
repeat_key: ?u32 = null,
repeat_timer: Loop.Timer = undefined,
loop: *Loop,

pub fn create(gpa: std.mem.Allocator, loop: *Loop, client: *Client, seat: *wl.Seat, listener: Listener) !*Keyboard {
    const kb = try gpa.create(Keyboard);
    errdefer gpa.destroy(kb);
    kb.* = .{
        .gpa = gpa,
        .client = client,
        .seat = seat,
        .listener = listener,
        .xkb = c.xkb_context_new(c.XKB_CONTEXT_NO_FLAGS) orelse return error.XkbContext,
        .loop = loop,
    };
    try kb.repeat_timer.init(loop, onRepeat);
    client.addSeatListener(.{ .ctx = kb, .capabilities = seatCaps });
    return kb;
}

pub fn destroy(kb: *Keyboard) void {
    kb.client.removeSeatListener(kb);
    kb.repeat_timer.deinit(kb.loop);
    if (kb.keyboard) |k| k.release();
    if (kb.state) |s| c.xkb_state_unref(s);
    if (kb.keymap) |m| c.xkb_keymap_unref(m);
    c.xkb_context_unref(kb.xkb);
    kb.gpa.destroy(kb);
}

fn seatCaps(ctx: *anyopaque, seat: *wl.Seat, caps: wl.Seat.Capability) void {
    const kb: *Keyboard = @ptrCast(@alignCast(ctx));
    if (caps.keyboard and kb.keyboard == null) {
        const k = seat.getKeyboard() catch return;
        k.setListener(*Keyboard, keyboardListener, kb);
        kb.keyboard = k;
    } else if (!caps.keyboard) {
        if (kb.keyboard) |k| k.release();
        kb.keyboard = null;
        kb.repeat_timer.disarm();
    }
}

fn keyboardListener(_: *wl.Keyboard, event: wl.Keyboard.Event, kb: *Keyboard) void {
    switch (event) {
        .keymap => |k| {
            defer _ = linux.close(k.fd);
            if (k.format != .xkb_v1) return;
            const map = linux.mmap(null, k.size, .{ .READ = true }, .{ .TYPE = .PRIVATE }, k.fd, 0);
            if (linux.errno(map) != .SUCCESS) return;
            defer _ = linux.munmap(@ptrFromInt(map), k.size);
            const text: [*:0]const u8 = @ptrFromInt(map);
            const keymap = c.xkb_keymap_new_from_string(kb.xkb, text, c.XKB_KEYMAP_FORMAT_TEXT_V1, c.XKB_KEYMAP_COMPILE_NO_FLAGS) orelse {
                std.log.err("keyboard: keymap compile failed", .{});
                return;
            };
            const state = c.xkb_state_new(keymap) orelse {
                c.xkb_keymap_unref(keymap);
                return;
            };
            if (kb.state) |s| c.xkb_state_unref(s);
            if (kb.keymap) |m| c.xkb_keymap_unref(m);
            kb.keymap = keymap;
            kb.state = state;
        },
        .enter => {},
        .leave => {
            kb.repeat_key = null;
            kb.repeat_timer.disarm();
        },
        .key => |k| {
            const code = k.key + 8;
            if (k.state == .pressed) {
                kb.emit(code, false);
                if (kb.keymap) |m| if (c.xkb_keymap_key_repeats(m, code) != 0 and kb.repeat_rate > 0) {
                    kb.repeat_key = code;
                    kb.repeat_timer.arm(@as(u64, @intCast(kb.repeat_delay)) * std.time.ns_per_ms, std.time.ns_per_s / @as(u64, @intCast(kb.repeat_rate)));
                };
            } else if (kb.repeat_key == code) {
                kb.repeat_key = null;
                kb.repeat_timer.disarm();
            }
        },
        .modifiers => |m| {
            const state = kb.state orelse return;
            _ = c.xkb_state_update_mask(state, m.mods_depressed, m.mods_latched, m.mods_locked, 0, 0, m.group);
            const caps = c.xkb_state_mod_name_is_active(state, c.XKB_MOD_NAME_CAPS, c.XKB_STATE_MODS_LOCKED) > 0;
            if (caps != kb.caps) {
                kb.caps = caps;
                kb.listener.caps_changed(kb.listener.ctx, caps);
            }
        },
        .repeat_info => |r| {
            kb.repeat_rate = r.rate;
            kb.repeat_delay = r.delay;
        },
    }
}

fn emit(kb: *Keyboard, code: u32, repeat: bool) void {
    const state = kb.state orelse return;
    const sym = c.xkb_state_key_get_one_sym(state, code);
    var buf: [64]u8 = undefined;
    const n = c.xkb_state_key_get_utf8(state, code, &buf, buf.len);
    const len: usize = if (n > 0) @min(@as(usize, @intCast(n)), buf.len - 1) else 0;
    const ctrl = c.xkb_state_mod_name_is_active(state, c.XKB_MOD_NAME_CTRL, c.XKB_STATE_MODS_EFFECTIVE) > 0;
    kb.listener.key(kb.listener.ctx, .{ .sym = sym, .text = buf[0..len], .ctrl = ctrl, .repeat = repeat });
    std.crypto.secureZero(u8, &buf);
}

fn onRepeat(timer: *Loop.Timer) void {
    const kb: *Keyboard = @fieldParentPtr("repeat_timer", timer);
    const code = kb.repeat_key orelse return;
    kb.emit(code, true);
}
