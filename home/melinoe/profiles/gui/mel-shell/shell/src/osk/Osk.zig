const std = @import("std");
const VirtualKeyboard = @import("../wl/VirtualKeyboard.zig");
const Status = @import("../lock/Status.zig");

const Osk = @This();

pub const height = 256;
pub const columns = 15;

pub const Mod = VirtualKeyboard.Mod;

pub const Kind = union(enum) {
    key: struct { name: []const u8, shift: bool = false },
    mod: Mod,
    caps,
    text,
    layer: u1,
};

pub const Key = struct {
    label: []const u8,
    shifted: []const u8,
    width: f32,
    kind: Kind,
    scheme: u2 = 0,
};

fn k(label: []const u8, shifted: []const u8, name: []const u8) Key {
    return .{ .label = label, .shifted = shifted, .width = 1, .kind = .{ .key = .{ .name = name } } };
}
fn s(label: []const u8, width: f32, name: []const u8) Key {
    return .{ .label = label, .shifted = label, .width = width, .kind = .{ .key = .{ .name = name } }, .scheme = 1 };
}
fn enter(width: f32) Key {
    return .{ .label = "⏎", .shifted = "⏎", .width = width, .kind = .{ .key = .{ .name = "enter" } }, .scheme = 2 };
}
fn sh(label: []const u8, name: []const u8) Key {
    return .{ .label = label, .shifted = label, .width = 1, .kind = .{ .key = .{ .name = name, .shift = true } } };
}
fn mod(label: []const u8, shifted: []const u8, width: f32, which: Mod) Key {
    return .{ .label = label, .shifted = shifted, .width = width, .kind = .{ .mod = which }, .scheme = 1 };
}
fn act(label: []const u8, width: f32, kind: Kind, scheme: u2) Key {
    return .{ .label = label, .shifted = label, .width = width, .kind = kind, .scheme = scheme };
}

pub const layers = [2][5][]const Key{
    .{
        &.{ k("`", "~", "grave"), k("1", "!", "1"), k("2", "@", "2"), k("3", "#", "3"), k("4", "$", "4"), k("5", "%", "5"), k("6", "^", "6"), k("7", "&", "7"), k("8", "*", "8"), k("9", "(", "9"), k("0", ")", "0"), k("-", "_", "minus"), k("=", "+", "equal"), s("⌫", 2, "backspace") },
        &.{ s("Tab", 1.5, "tab"), k("q", "Q", "q"), k("w", "W", "w"), k("e", "E", "e"), k("r", "R", "r"), k("t", "T", "t"), k("y", "Y", "y"), k("u", "U", "u"), k("i", "I", "i"), k("o", "O", "o"), k("p", "P", "p"), k("[", "{", "leftbrace"), k("]", "}", "rightbrace"), .{ .label = "\\", .shifted = "|", .width = 1.5, .kind = .{ .key = .{ .name = "backslash" } } } },
        &.{ s("Esc", 1.75, "esc"), k("a", "A", "a"), k("s", "S", "s"), k("d", "D", "d"), k("f", "F", "f"), k("g", "G", "g"), k("h", "H", "h"), k("j", "J", "j"), k("k", "K", "k"), k("l", "L", "l"), k(";", ":", "semicolon"), k("'", "\"", "apostrophe"), enter(2.25) },
        &.{ act("⇪", 0.375, .caps, 1), mod("⇧", "⇫", 1.625, .shift), k("z", "Z", "z"), k("x", "X", "x"), k("c", "C", "c"), k("v", "V", "v"), k("b", "B", "b"), k("n", "N", "n"), k("m", "M", "m"), k(",", "<", "comma"), k(".", ">", "dot"), k("/", "?", "slash"), mod("⇧", "⇫", 1, .rshift), s("↑", 1, "up"), s("Del", 1, "delete") },
        &.{ act("⌨", 0.75, .{ .layer = 1 }, 2), mod("Ctrl", "Ctrl", 1.5, .ctrl), mod("Sup", "Sup", 1, .super), mod("Alt", "Alt", 1, .alt), .{ .label = "", .shifted = "", .width = 5.25, .kind = .{ .key = .{ .name = "space" } } }, mod("Alt", "Alt", 1, .ralt), mod("Ctrl", "Ctrl", 1.5, .rctrl), s("←", 1, "left"), s("↓", 1, "down"), s("→", 1, "right") },
    },
    .{
        &.{ s("Esc", 1.5, "esc"), s("F1", 1, "f1"), s("F2", 1, "f2"), s("F3", 1, "f3"), s("F4", 1, "f4"), s("F5", 1, "f5"), s("F6", 1, "f6"), s("F7", 1, "f7"), s("F8", 1, "f8"), s("F9", 1, "f9"), s("F10", 1, "f10"), s("F11", 1, "f11"), s("F12", 1, "f12"), s("Del", 1.5, "delete") },
        &.{ sh("!", "1"), sh("@", "2"), sh("#", "3"), sh("$", "4"), sh("%", "5"), sh("^", "6"), sh("&", "7"), sh("*", "8"), sh("(", "9"), sh(")", "0"), sh("_", "minus"), sh("+", "equal"), sh("|", "backslash"), s("⌫", 2, "backspace") },
        &.{ s("Tab", 1.5, "tab"), sh("~", "grave"), k("`", "`", "grave"), sh("{", "leftbrace"), sh("}", "rightbrace"), k("[", "[", "leftbrace"), k("]", "]", "rightbrace"), sh("<", "comma"), sh(">", "dot"), sh("\"", "apostrophe"), k("'", "'", "apostrophe"), sh(":", "semicolon"), k(";", ";", "semicolon"), enter(1.5) },
        &.{ s("PgUp", 1.5, "pageup"), k("-", "-", "minus"), k("=", "=", "equal"), k("\\", "\\", "backslash"), k("/", "/", "slash"), sh("?", "slash"), k(",", ",", "comma"), k(".", ".", "dot"), act("€", 1, .text, 0), act("£", 1, .text, 0), act("°", 1, .text, 0), s("PgDn", 1.5, "pagedown"), s("↑", 1, "up"), s("Ins", 1, "insert") },
        &.{ act("⌨", 0.75, .{ .layer = 0 }, 2), mod("Ctrl", "Ctrl", 1.5, .ctrl), mod("Sup", "Sup", 1, .super), mod("Alt", "Alt", 1, .alt), .{ .label = "", .shifted = "", .width = 4.75, .kind = .{ .key = .{ .name = "space" } } }, s("Home", 1.5, "home"), s("End", 1.5, "end"), s("←", 1, "left"), s("↓", 1, "down"), s("→", 1, "right") },
    },
};

keyboard: ?*VirtualKeyboard = null,
open: bool = false,
page: u1 = 0,
caps: bool = false,
physical_caps: bool = false,
caps_led: ?u8 = null,
latched: std.EnumSet(Mod) = .empty,
held: [8]?Hold = @splat(null),

const Hold = struct {
    id: i32,
    key: *const Key,
    code: ?u32 = null,
    mods: std.EnumSet(Mod) = .empty,
    used: bool = false,
    sent: bool = false,
};

pub fn reset(osk: *Osk) void {
    osk.releaseAll();
    osk.page = 0;
    osk.latched = .empty;
}

pub fn keyAt(osk: *const Osk, x: f64, y: f64, width: f64) ?*const Key {
    if (x < 0 or y < 0 or x >= width or y >= height) return null;
    const row: usize = @intFromFloat(y / (@as(f64, height) / 5));
    const unit = width / columns;
    var left: f64 = 0;
    for (layers[osk.page][@min(row, 4)]) |*key| {
        left += key.width * unit;
        if (x < left) return key;
    }
    return null;
}

pub fn caption(osk: *const Osk, key: *const Key) []const u8 {
    const letter = key.label.len == 1 and std.ascii.isAlphabetic(key.label[0]);
    const shift = osk.latched.contains(.shift) or osk.latched.contains(.rshift);
    const shifted = switch (key.kind) {
        .mod => |m| osk.latched.contains(m),
        else => if (letter) shift != osk.caps else shift,
    };
    return if (shifted) key.shifted else key.label;
}

pub fn lit(osk: *const Osk, key: *const Key) bool {
    for (osk.held) |slot| if (slot) |h| if (h.key == key) return true;
    return switch (key.kind) {
        .mod => |m| osk.latched.contains(m),
        .caps => osk.caps,
        else => false,
    };
}

fn hold(osk: *Osk, entry: Hold) bool {
    for (osk.held) |slot| if (slot) |h| if (h.id == entry.id or h.key == entry.key) return false;
    for (&osk.held) |*slot| if (slot.* == null) {
        slot.* = entry;
        return true;
    };
    return false;
}

fn toggleCaps(osk: *Osk) void {
    osk.caps = !osk.caps;
    if (osk.keyboard) |vk| vk.setCaps(osk.caps);
}

fn consumeLatched(osk: *Osk) void {
    var keep: std.EnumSet(Mod) = .empty;
    for (&osk.held) |*slot| if (slot.*) |*h| switch (h.key.kind) {
        .mod => |m| {
            h.used = true;
            if (osk.latched.contains(m)) keep.insert(m);
        },
        else => {},
    };
    osk.latched = keep;
}

pub fn followCaps(osk: *Osk, on: bool) bool {
    if (on == osk.physical_caps) return false;
    osk.physical_caps = on;
    if (osk.caps == on) return false;
    osk.toggleCaps();
    return true;
}

fn readLed(index: u8) ?bool {
    var path: [64]u8 = undefined;
    const led = std.fmt.bufPrintSentinel(&path, "/sys/class/leds/input{d}::capslock/brightness", .{index}, 0) catch return null;
    var buf: [8]u8 = undefined;
    const data = Status.readSmall(led, &buf) orelse return null;
    return data.len > 0 and data[0] != '0';
}

pub fn followCapsLed(osk: *Osk) bool {
    if (osk.caps_led) |index| if (readLed(index)) |on| return osk.followCaps(on);
    var index: u8 = 0;
    while (index < 64) : (index += 1) if (readLed(index)) |on| {
        osk.caps_led = index;
        return osk.followCaps(on);
    };
    return false;
}

pub fn press(osk: *Osk, id: i32, key: *const Key) void {
    if (!osk.hold(.{ .id = id, .key = key })) return;
    switch (key.kind) {
        .key, .text => {
            var mods = osk.latched;
            if (key.kind == .key and key.kind.key.shift) mods.insert(.shift);
            const name = if (key.kind == .key) key.kind.key.name else key.label;
            if (osk.keyboard) |vk| if (vk.press(name, mods)) |code| {
                for (&osk.held) |*slot| if (slot.*) |*h| if (h.id == id) {
                    h.code = code;
                    h.mods = mods;
                };
            };
            osk.consumeLatched();
        },
        .mod => |m| {
            osk.latched.toggle(m);
            if (osk.keyboard) |vk| {
                vk.holdMod(m);
                for (&osk.held) |*slot| if (slot.*) |*h| if (h.id == id) {
                    h.sent = true;
                };
            }
        },
        .caps => osk.toggleCaps(),
        .layer => |page| osk.page = page,
    }
}

pub fn release(osk: *Osk, id: i32) bool {
    for (&osk.held) |*slot| if (slot.*) |h| if (h.id == id) {
        slot.* = null;
        if (h.code) |code| if (osk.keyboard) |vk| vk.release(code, h.mods);
        switch (h.key.kind) {
            .mod => |m| {
                if (h.sent) if (osk.keyboard) |vk| vk.releaseMod(m);
                if (h.used) osk.latched.remove(m);
            },
            else => {},
        }
        return true;
    };
    return false;
}

pub fn releaseAll(osk: *Osk) void {
    for (osk.held) |slot| if (slot) |h| {
        _ = osk.release(h.id);
    };
}

pub const Direct = union(enum) {
    none,
    changed,
    text: []const u8,
    backspace: bool,
    enter,
    escape,
};

pub fn direct(osk: *Osk, id: i32, key: *const Key) Direct {
    if (!osk.hold(.{ .id = id, .key = key })) return .none;
    switch (key.kind) {
        .key => |out| {
            const ctrl = osk.latched.contains(.ctrl) or osk.latched.contains(.rctrl);
            const chorded = ctrl or osk.latched.contains(.alt) or osk.latched.contains(.ralt) or osk.latched.contains(.super);
            const caption_now = osk.caption(key);
            osk.consumeLatched();
            if (std.mem.eql(u8, out.name, "backspace")) return .{ .backspace = ctrl };
            if (std.mem.eql(u8, out.name, "enter")) return .enter;
            if (std.mem.eql(u8, out.name, "esc")) return .escape;
            if (chorded) return .changed;
            if (std.mem.eql(u8, out.name, "space")) return .{ .text = " " };
            if (std.mem.eql(u8, out.name, "up") or std.mem.eql(u8, out.name, "down") or std.mem.eql(u8, out.name, "left") or std.mem.eql(u8, out.name, "right")) return .changed;
            if (std.unicode.utf8CountCodepoints(caption_now) catch 0 != 1) return .changed;
            return .{ .text = caption_now };
        },
        .mod => |m| osk.latched.toggle(m),
        .caps => osk.toggleCaps(),
        .text => {
            osk.consumeLatched();
            return .{ .text = key.label };
        },
        .layer => |page| osk.page = page,
    }
    return .changed;
}
