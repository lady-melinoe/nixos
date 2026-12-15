const std = @import("std");
const wayland = @import("wayland");
const c = @import("c");
const Client = @import("Client.zig");
const Surface = @import("../Surface.zig");
const sys = @import("../sys.zig");

const zwp = wayland.client.zwp;
const linux = std.os.linux;
const VirtualKeyboard = @This();

pub const Mod = enum { shift, ctrl, alt, super, rshift, rctrl, ralt };

const mod_keys = std.EnumArray(Mod, struct { code: u32, mask: u32 }).init(.{
    .shift = .{ .code = 42, .mask = 1 },
    .ctrl = .{ .code = 29, .mask = 4 },
    .alt = .{ .code = 56, .mask = 8 },
    .super = .{ .code = 125, .mask = 64 },
    .rshift = .{ .code = 54, .mask = 1 },
    .rctrl = .{ .code = 97, .mask = 4 },
    .ralt = .{ .code = 100, .mask = 8 },
});

const source =
    \\xkb_keymap {
    \\  xkb_keycodes { include "evdev+aliases(qwerty)" };
    \\  xkb_types { include "complete" };
    \\  xkb_compat { include "complete" };
    \\  xkb_symbols {
    \\    include "pc+us+inet(evdev)"
    \\    replace key <FK13> { [ EuroSign ] };
    \\    replace key <FK14> { [ sterling ] };
    \\    replace key <FK15> { [ degree ] };
    \\  };
    \\};
;

const codes = [_]struct { []const u8, u32 }{
    .{ "esc", 1 },        .{ "1", 2 },          .{ "2", 3 },           .{ "3", 4 },
    .{ "4", 5 },          .{ "5", 6 },          .{ "6", 7 },           .{ "7", 8 },
    .{ "8", 9 },          .{ "9", 10 },         .{ "0", 11 },          .{ "minus", 12 },
    .{ "equal", 13 },     .{ "backspace", 14 }, .{ "tab", 15 },        .{ "q", 16 },
    .{ "w", 17 },         .{ "e", 18 },         .{ "r", 19 },          .{ "t", 20 },
    .{ "y", 21 },         .{ "u", 22 },         .{ "i", 23 },          .{ "o", 24 },
    .{ "p", 25 },         .{ "leftbrace", 26 }, .{ "rightbrace", 27 }, .{ "enter", 28 },
    .{ "a", 30 },         .{ "s", 31 },         .{ "d", 32 },          .{ "f", 33 },
    .{ "g", 34 },         .{ "h", 35 },         .{ "j", 36 },          .{ "k", 37 },
    .{ "l", 38 },         .{ "semicolon", 39 }, .{ "apostrophe", 40 }, .{ "grave", 41 },
    .{ "backslash", 43 }, .{ "z", 44 },         .{ "x", 45 },          .{ "c", 46 },
    .{ "v", 47 },         .{ "b", 48 },         .{ "n", 49 },          .{ "m", 50 },
    .{ "comma", 51 },     .{ "dot", 52 },       .{ "slash", 53 },      .{ "space", 57 },
    .{ "f1", 59 },        .{ "f2", 60 },        .{ "f3", 61 },         .{ "f4", 62 },
    .{ "f5", 63 },        .{ "f6", 64 },        .{ "f7", 65 },         .{ "f8", 66 },
    .{ "f9", 67 },        .{ "f10", 68 },       .{ "f11", 87 },        .{ "f12", 88 },
    .{ "home", 102 },     .{ "up", 103 },       .{ "pageup", 104 },    .{ "left", 105 },
    .{ "right", 106 },    .{ "end", 107 },      .{ "down", 108 },      .{ "pagedown", 109 },
    .{ "insert", 110 },   .{ "delete", 111 },
    .{ "€", 183 },
    .{ "£", 184 },
    .{ "°", 185 },
};

gpa: std.mem.Allocator,
keyboard: *zwp.VirtualKeyboardV1,
mods: std.EnumArray(Mod, u8) = .initFill(0),
caps: bool = false,

pub fn create(gpa: std.mem.Allocator, client: *Client) !*VirtualKeyboard {
    const manager = client.virtual_keyboard orelse return error.NoVirtualKeyboard;
    const seat = client.seat orelse return error.NoSeat;

    const context = c.xkb_context_new(c.XKB_CONTEXT_NO_FLAGS) orelse return error.XkbContext;
    defer c.xkb_context_unref(context);
    const keymap = c.xkb_keymap_new_from_string(context, source, c.XKB_KEYMAP_FORMAT_TEXT_V1, c.XKB_KEYMAP_COMPILE_NO_FLAGS) orelse return error.XkbKeymap;
    defer c.xkb_keymap_unref(keymap);
    const text = c.xkb_keymap_get_as_string(keymap, c.XKB_KEYMAP_FORMAT_TEXT_V1) orelse return error.XkbKeymap;
    defer std.c.free(text);
    const bytes = std.mem.span(text);
    const size = bytes.len + 1;

    const rc = linux.memfd_create("mel-keymap", linux.MFD.CLOEXEC);
    if (linux.errno(rc) != .SUCCESS) return error.Memfd;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    var sent: usize = 0;
    while (sent < size) {
        const n = linux.write(fd, @ptrCast(text + sent), size - sent);
        if (linux.errno(n) != .SUCCESS) return error.Write;
        sent += n;
    }

    const vk = try gpa.create(VirtualKeyboard);
    errdefer gpa.destroy(vk);
    vk.* = .{ .gpa = gpa, .keyboard = try manager.createVirtualKeyboard(seat) };
    vk.keyboard.keymap(1, fd, @intCast(size));
    return vk;
}

pub fn destroy(vk: *VirtualKeyboard) void {
    vk.keyboard.destroy();
    vk.gpa.destroy(vk);
}

fn send(vk: *VirtualKeyboard, code: u32, pressed: bool) void {
    const ms: u32 = @truncate(sys.monotonicNs() / std.time.ns_per_ms);
    vk.keyboard.key(ms, code, if (pressed) 1 else 0);
}

fn sendMods(vk: *VirtualKeyboard) void {
    var mask: u32 = 0;
    for (std.enums.values(Mod)) |m| if (vk.mods.get(m) > 0) {
        mask |= mod_keys.get(m).mask;
    };
    vk.keyboard.modifiers(mask, 0, if (vk.caps) 2 else 0, 0);
}

pub fn setCaps(vk: *VirtualKeyboard, caps: bool) void {
    vk.caps = caps;
    vk.sendMods();
}

pub fn press(vk: *VirtualKeyboard, name: []const u8, mods: std.EnumSet(Mod)) ?u32 {
    const code = for (codes) |entry| {
        if (std.mem.eql(u8, entry[0], name)) break entry[1];
    } else return null;
    for (std.enums.values(Mod)) |m| if (mods.contains(m)) vk.holdMod(m);
    vk.send(code, true);
    return code;
}

pub fn release(vk: *VirtualKeyboard, code: u32, mods: std.EnumSet(Mod)) void {
    vk.send(code, false);
    for (std.enums.values(Mod)) |m| if (mods.contains(m)) vk.releaseMod(m);
}

pub fn holdMod(vk: *VirtualKeyboard, m: Mod) void {
    if (vk.mods.get(m) == 0) vk.send(mod_keys.get(m).code, true);
    vk.mods.getPtr(m).* += 1;
    vk.sendMods();
}

pub fn releaseMod(vk: *VirtualKeyboard, m: Mod) void {
    if (vk.mods.get(m) == 0) return;
    vk.mods.getPtr(m).* -= 1;
    if (vk.mods.get(m) == 0) vk.send(mod_keys.get(m).code, false);
    vk.sendMods();
}
