const std = @import("std");
const wayland = @import("wayland");
const vk = @import("vulkan");
const c = @import("c");
const shaders = @import("shaders");
const Loop = @import("../Loop.zig");
const Client = @import("../wl/Client.zig");
const PointerFocus = @import("../wl/PointerFocus.zig");
const Surface = @import("../Surface.zig");
const Context = @import("../gfx/Context.zig");
const Swapchain = @import("../gfx/Swapchain.zig");
const Pass = @import("../gfx/Pass.zig");
const Texture = @import("../gfx/Texture.zig");
const Fonts = @import("../text/Fonts.zig");
const Status = @import("../lock/Status.zig");
const hyprland = @import("../compositor/hyprland.zig");
const anim = @import("../anim.zig");
const Osk = @import("../osk/Osk.zig");
const View = @import("../osk/View.zig");
const Canvas = @import("../gfx/Canvas.zig");
const Audio = @import("Audio.zig");
const Backlight = @import("Backlight.zig");
const Radio = @import("Radio.zig");
const Tray = @import("Tray.zig");
const Popup = @import("Popup.zig");
const Bus = @import("../dbus/Bus.zig");

const wl = wayland.client.wl;
const linux = std.os.linux;
const Bar = @This();

const height = 36;
const full_height = height + Osk.height;
const slide_ms = 220;
const scroll_per_step = 7.5;
const scroll_notch = 15;
const backlight_step = 2;

const font_size = 13;
const margin = 3;
const spacing = 4;
const title_margin = 27;
const idle_title = "Trans Lives Matter <3";
const menu_width = 100;
const tray_menu_width = 140;
const max_popup_height = 700;
const icon_size = 18;
const icon_gap = 7;
const tip_delay_ms = 500;
const hold_ms = 500;
const caps_poll_ms = 250;

const Action = enum { suspend_, hibernate, shutdown, reboot, logout, lock };
const power_rows = [_]Popup.Row{
    powerRow("Suspend", .suspend_),
    powerRow("Hibernate", .hibernate),
    powerRow("Shutdown", .shutdown),
    .{ .kind = .separator },
    powerRow("Reboot", .reboot),
    .{ .kind = .separator },
    powerRow("Log Out", .logout),
    .{ .kind = .separator },
    powerRow("Lock", .lock),
};

fn powerRow(label: []const u8, action: Action) Popup.Row {
    return .{ .label = label, .id = @intFromEnum(action) };
}

pub const Actions = struct {
    ctx: *anyopaque,
    lock: *const fn (ctx: *anyopaque) void,
};

const Rgb = Canvas.Rgb;
const bg: Rgb = .{ 0x24, 0x08, 0x44 };
const light: Rgb = .{ 0xE8, 0xE0, 0xFF };
const title_color: Rgb = .{ 0xF8, 0xF5, 0xFF };
const dark: Rgb = .{ 0x2A, 0x2A, 0x2E };
const lavender: Rgb = .{ 0xAC, 0x70, 0xFF };
const pale_violet: Rgb = .{ 0xC6, 0x8A, 0xFF };
const teal: Rgb = .{ 0x52, 0xFF, 0xBD };
const fuchsia: Rgb = .{ 0xFF, 0x4A, 0xD9 };

const Module = enum { tray, keyboard, network, bluetooth, audio, backlight, temperature, cpu, battery, clock, power, title };
const module_count = @typeInfo(Module).@"enum".field_names.len;

const Target = union(enum) { network, bluetooth, tray: u32 };

const TrayHit = struct { serial: u32, x0: f32, x1: f32 };

const Push = extern struct {
    rect: [4]f32,
    target: [2]f32,
    pad: [2]f32 = .{ 0, 0 },
    params: [4]f32,
    unused: f32 = 0,
};

const Battery = struct {
    percent: u32,
    charging: bool,
    seconds: u64,
};

gpa: std.mem.Allocator,
loop: *Loop,
client: *Client,
gfx: *const Context,
environ: *const std.process.Environ.Map,
actions: Actions,
pointer_focus: ?*PointerFocus,
popup: ?Popup = null,
tray: ?*Tray = null,
tray_hits: [24]TrayHit = undefined,
tray_count: usize = 0,
pending_menu: ?u32 = null,
tip_target: ?Target = null,
tip_timer: Loop.Timer = undefined,
hold_timer: Loop.Timer = undefined,
caps_timer: Loop.Timer = undefined,
holding: ?u32 = null,
held: bool = false,
focused: u64 = 0,
audio: ?*Audio = null,
backlight: Backlight = .{},
system_bus: ?*Bus = null,
network: Radio.Network = .{},
bluetooth: Radio.Bluetooth = .{},
scroll: f64 = 0,
close_timer: Loop.Timer = undefined,
fonts: Fonts,
key_fonts: Fonts,
osk: *Osk,
slide: anim.Anim = .{},
sampler: vk.Sampler,
pass: Pass,
surface: ?*Surface = null,
texture: ?Texture = null,
dirty: bool = true,
hits: [module_count][2]f32 = @splat(.{ 0, 0 }),

timer: Loop.Timer = undefined,
blink_timer: Loop.Timer = undefined,
blinking: bool = false,
blink_on: bool = true,
ticks: u64 = 0,

clock: [16]u8 = undefined,
clock_len: usize = 0,
show_date: bool = false,
battery: ?Battery = null,
show_time: bool = false,
show_ip: bool = false,
bt_index: usize = 0,
cpu_percent: u32 = 0,
cpu_idle: u64 = 0,
cpu_total: u64 = 0,
temperature: u32 = 0,

events_fd: i32 = -1,
events_source: Loop.Source = undefined,
line: [4096]u8 = undefined,
line_len: usize = 0,
line_overflow: bool = false,
class: [128]u8 = undefined,
class_len: usize = 0,
title: [1024]u8 = undefined,
title_len: usize = 0,

pub fn create(gpa: std.mem.Allocator, loop: *Loop, client: *Client, gfx: *const Context, environ: *const std.process.Environ.Map, pointer_focus: ?*PointerFocus, osk: *Osk, actions: Actions, system_bus: ?*Bus, tray: ?*Tray) !*Bar {
    const bar = try gpa.create(Bar);
    errdefer gpa.destroy(bar);

    var fonts = try Fonts.init("Symbols Nerd Font");
    errdefer fonts.deinit();
    var key_fonts = try Fonts.init("Sans");
    errdefer key_fonts.deinit();
    const sampler = try gfx.device.createSampler(&.{
        .mag_filter = .nearest,
        .min_filter = .nearest,
        .mipmap_mode = .nearest,
        .address_mode_u = .clamp_to_edge,
        .address_mode_v = .clamp_to_edge,
        .address_mode_w = .clamp_to_edge,
        .mip_lod_bias = 0,
        .anisotropy_enable = .false,
        .max_anisotropy = 1,
        .compare_enable = .false,
        .compare_op = .always,
        .min_lod = 0,
        .max_lod = 0,
        .border_color = .float_transparent_black,
        .unnormalized_coordinates = .false,
    }, null);
    errdefer gfx.device.destroySampler(sampler, null);
    var pass = try Pass.init(gfx, .{
        .vertex = shaders.quad_vert,
        .fragment = shaders.fragment("image") orelse return error.MissingShader,
        .format = Surface.format,
        .textures = 1,
        .sampler = sampler,
        .blend = .premultiplied,
    });
    errdefer pass.deinit(gfx);

    bar.* = .{ .gpa = gpa, .loop = loop, .client = client, .gfx = gfx, .environ = environ, .actions = actions, .pointer_focus = pointer_focus, .fonts = fonts, .key_fonts = key_fonts, .osk = osk, .sampler = sampler, .pass = pass };
    try bar.timer.init(loop, onTick);
    try bar.blink_timer.init(loop, onBlink);
    try bar.close_timer.init(loop, onCloseTimer);
    try bar.tip_timer.init(loop, onTipTimer);
    try bar.hold_timer.init(loop, onHoldTimer);
    try bar.caps_timer.init(loop, onCapsTimer);
    bar.system_bus = system_bus;
    bar.tray = tray;
    if (tray) |t| t.listener = .{ .ctx = bar, .changed = onTrayChanged, .menu = onTrayMenu };
    bar.backlight.init(loop, .{ .ctx = bar, .changed = onSensor });
    bar.audio = Audio.create(gpa, loop, .{ .ctx = bar, .changed = onSensor }) catch |err| blk: {
        std.log.warn("bar: no audio: {t}", .{err});
        break :blk null;
    };
    bar.refresh();
    bar.timer.arm(std.time.ns_per_s, std.time.ns_per_s);
    bar.connectEvents() catch |err| std.log.warn("bar: no hyprland events: {t}", .{err});
    if (pointer_focus) |pf| pf.addTapListener(.{ .ctx = bar, .pressed = onPress, .released = onRelease, .moved = onMoved, .down = onDown, .up = onUp, .alt = onAlt, .scroll = onScroll });
    if (client.outputs.items.len > 0) bar.open(client.outputs.items[0]);
    return bar;
}

pub fn destroy(bar: *Bar) void {
    bar.closePopup();
    if (bar.tray) |t| t.listener = null;
    bar.tip_timer.deinit(bar.loop);
    bar.hold_timer.deinit(bar.loop);
    bar.caps_timer.deinit(bar.loop);
    bar.close_timer.deinit(bar.loop);
    bar.key_fonts.clearCache(bar.gpa);
    if (bar.audio) |a| a.destroy();
    bar.backlight.deinit();
    bar.key_fonts.deinit();
    if (bar.surface) |s| s.destroy();
    if (bar.events_fd >= 0) {
        bar.loop.remove(bar.events_fd);
        _ = linux.close(bar.events_fd);
    }
    bar.timer.deinit(bar.loop);
    bar.blink_timer.deinit(bar.loop);
    bar.gfx.device.deviceWaitIdle() catch {};
    if (bar.texture) |*t| t.destroy(bar.gfx);
    bar.pass.deinit(bar.gfx);
    bar.gfx.device.destroySampler(bar.sampler, null);
    bar.fonts.deinit();
    bar.gpa.destroy(bar);
}

fn open(bar: *Bar, output: *Client.Output) void {
    bar.surface = Surface.createLayer(bar.gpa, bar.client, bar.gfx, bar.loop, output, .{
        .layer = .top,
        .anchor = .{ .left = true, .right = true, .bottom = true },
        .height = full_height,
        .exclusive_zone = bar.zone(),
        .namespace = "bar",
    }, .{ .ctx = bar, .draw = draw, .closed = closed }) catch |err| {
        std.log.err("bar surface failed: {t}", .{err});
        return;
    };
    bar.dirty = true;
}

pub fn outputAdded(bar: *Bar, output: *Client.Output) void {
    if (bar.surface == null) bar.open(output);
}

pub fn outputRemoved(bar: *Bar, output: *Client.Output) void {
    const s = bar.surface orelse return;
    if (s.output != output) return;
    bar.closePopup();
    s.destroy();
    bar.surface = null;
    for (bar.client.outputs.items) |other| if (other != output) return bar.open(other);
}

fn zone(bar: *const Bar) i32 {
    return if (bar.osk.open) full_height else height;
}

pub fn toggleKeyboard(bar: *Bar) void {
    bar.osk.open = !bar.osk.open;
    if (!bar.osk.open) bar.osk.reset();
    bar.watchCaps();
    bar.slide.to(Surface.monotonicNs(), if (bar.osk.open) 1 else 0, slide_ms, .out_cubic);
    if (bar.surface) |s| if (s.layer_surface) |ls| ls.setExclusiveZone(bar.zone());
    bar.invalidate();
}

pub fn syncKeyboard(bar: *Bar) void {
    bar.slide.set(if (bar.osk.open) 1 else 0);
    bar.watchCaps();
    if (bar.surface) |s| if (s.layer_surface) |ls| ls.setExclusiveZone(bar.zone());
    bar.invalidate();
}

fn watchCaps(bar: *Bar) void {
    if (!bar.osk.open) return bar.caps_timer.disarm();
    _ = bar.osk.followCapsLed();
    bar.caps_timer.arm(caps_poll_ms * std.time.ns_per_ms, caps_poll_ms * std.time.ns_per_ms);
}

fn onCapsTimer(timer: *Loop.Timer) void {
    const bar: *Bar = @fieldParentPtr("caps_timer", timer);
    if (bar.osk.followCapsLed()) bar.invalidate();
}

fn offset(bar: *const Bar) f32 {
    return Osk.height * (1 - bar.slide.value);
}

fn expanded(bar: *const Bar) bool {
    return bar.osk.open or bar.slide.value > 0;
}

fn iconAt(bar: *const Bar, x: f64) ?TrayHit {
    for (bar.tray_hits[0..bar.tray_count]) |hit| if (x >= hit.x0 and x < hit.x1) return hit;
    return null;
}

fn barPoint(bar: *const Bar, surface: *wl.Surface, pos: [2]f64) ?f64 {
    const s = bar.surface orelse return null;
    const y = pos[1] - bar.offset();
    if (s.wl_surface != surface or y < 0 or y >= height) return null;
    return pos[0];
}

fn onDown(ctx: *anyopaque, id: i32, surface: *wl.Surface, pos: [2]f64) void {
    const bar: *Bar = @ptrCast(@alignCast(ctx));
    bar.held = false;
    bar.stopTooltip();
    if (bar.barPoint(surface, pos)) |x| {
        if (bar.iconAt(x)) |hit| {
            bar.holding = hit.serial;
            bar.hold_timer.arm(hold_ms * std.time.ns_per_ms, 0);
        }
        return;
    }
    const s = bar.surface orelse return;
    if (s.wl_surface != surface or !bar.osk.open) return;
    const key = bar.osk.keyAt(pos[0], pos[1] - bar.offset() - height, @floatFromInt(s.logical_width)) orelse return;
    _ = bar.osk.followCapsLed();
    bar.osk.press(id, key);
    bar.invalidate();
}

fn onUp(ctx: *anyopaque, id: i32) void {
    const bar: *Bar = @ptrCast(@alignCast(ctx));
    bar.holding = null;
    bar.hold_timer.disarm();
    if (bar.osk.release(id)) bar.invalidate();
}

fn onHoldTimer(timer: *Loop.Timer) void {
    const bar: *Bar = @fieldParentPtr("hold_timer", timer);
    const serial = bar.holding orelse return;
    const pf = bar.pointer_focus orelse return;
    const press = pf.activePress() orelse return;
    const x = bar.barPoint(press.surface, press.now) orelse return;
    const hit = bar.iconAt(x) orelse return;
    if (hit.serial != serial) return;
    bar.held = true;
    bar.trayMenu(serial);
}

fn onAlt(ctx: *anyopaque, surface: *wl.Surface, pos: [2]f64, button: u32) void {
    const bar: *Bar = @ptrCast(@alignCast(ctx));
    const x = bar.barPoint(surface, pos) orelse return;
    const hit = bar.iconAt(x) orelse return;
    bar.stopTooltip();
    if (button == 0x111) return bar.trayMenu(hit.serial);
    const tray = bar.tray orelse return;
    const item = tray.find(hit.serial) orelse return;
    tray.secondaryActivate(item, @intFromFloat(x), 0);
}

fn trayMenu(bar: *Bar, serial: u32) void {
    const tray = bar.tray orelse return;
    const item = tray.find(serial) orelse return;
    const same = if (bar.popup) |p| p.kind == .tray and p.kind.tray == serial else false;
    bar.closePopup();
    if (same) return;
    if (item.menu_path.len == 0) {
        const hit = for (bar.tray_hits[0..bar.tray_count]) |h| {
            if (h.serial == serial) break h;
        } else return;
        return tray.contextMenu(item, @intFromFloat(hit.x0), 0);
    }
    bar.pending_menu = serial;
    tray.openMenu(item);
}

fn onTrayChanged(ctx: *anyopaque) void {
    const bar: *Bar = @ptrCast(@alignCast(ctx));
    if (bar.popup) |p| switch (p.kind) {
        .tray => |serial| if (bar.tray.?.find(serial) == null) bar.closePopup(),
        else => {},
    };
    bar.invalidate();
}

fn onTrayMenu(ctx: *anyopaque, serial: u32) void {
    const bar: *Bar = @ptrCast(@alignCast(ctx));
    if (bar.popup) |p| if (p.kind == .tray and p.kind.tray == serial) return bar.updatePopup();
    if (bar.pending_menu != serial) return;
    bar.pending_menu = null;
    bar.openPopup(.{ .tray = serial });
}

fn popupAnchor(bar: *const Bar, kind: Popup.Kind) ?f32 {
    switch (kind) {
        .power => return null,
        .tray => |serial| for (bar.tray_hits[0..bar.tray_count]) |hit| {
            if (hit.serial == serial) return (hit.x0 + hit.x1) / 2;
        },
        .tooltip => if (bar.tip_target) |target| switch (target) {
            .tray => |serial| return bar.popupAnchor(.{ .tray = serial }),
            .network => return (bar.hits[@intFromEnum(Module.network)][0] + bar.hits[@intFromEnum(Module.network)][1]) / 2,
            .bluetooth => return (bar.hits[@intFromEnum(Module.bluetooth)][0] + bar.hits[@intFromEnum(Module.bluetooth)][1]) / 2,
        },
    }
    return null;
}

fn buildRows(bar: *Bar, popup: *Popup) !void {
    _ = popup.arena.reset(.retain_capacity);
    popup.rows = &.{};
    popup.hover = null;
    const arena = popup.arena.allocator();
    var rows: std.ArrayList(Popup.Row) = .empty;
    switch (popup.kind) {
        .power => return {
            popup.rows = &power_rows;
        },
        .tray => {
            const entries = bar.tray.?.entries.items;
            var depth: u8 = 0;
            for (entries) |entry| depth = @max(depth, entry.depth);
            while (true) : (depth -= 1) {
                const start = rows.items.len;
                for (entries) |entry| {
                    if (entry.depth != depth) continue;
                    if (entry.separator and (rows.items.len == start or rows.items[rows.items.len - 1].kind == .separator)) continue;
                    try rows.append(arena, .{
                        .label = try arena.dupe(u8, entry.label),
                        .id = entry.id,
                        .kind = if (entry.separator) .separator else .item,
                        .enabled = entry.enabled,
                        .mark = if (entry.submenu) (if (entry.expanded) .opened else .closed) else switch (entry.toggle) {
                            .none => .none,
                            .off => .unchecked,
                            .on => .checked,
                        },
                    });
                }
                if (rows.items.len > start and rows.items[rows.items.len - 1].kind == .separator) _ = rows.pop();
                if (depth == 0) break;
                if (rows.items.len > start) try rows.append(arena, .{ .kind = .gap });
            }
        },
        .tooltip => switch (bar.tip_target orelse return) {
            .network => try bar.networkTip(arena, &rows),
            .bluetooth => try bar.bluetoothTip(arena, &rows),
            .tray => |serial| if (bar.tray.?.find(serial)) |item| {
                const title = if (item.tip_title.len > 0) item.tip_title else item.title;
                try textRows(arena, &rows, title);
                try textRows(arena, &rows, item.tip_body);
            },
        },
    }
    popup.rows = rows.items;
}

fn textRows(arena: std.mem.Allocator, rows: *std.ArrayList(Popup.Row), text: []const u8) !void {
    var plain: std.ArrayList(u8) = .empty;
    var tag = false;
    for (text) |byte| {
        if (byte == '<') tag = true else if (byte == '>' and tag) tag = false else if (!tag) try plain.append(arena, byte);
    }
    var lines = std.mem.tokenizeScalar(u8, plain.items, '\n');
    while (lines.next()) |line| {
        if (rows.items.len >= 16) return;
        try rows.append(arena, .{ .kind = .text, .label = utf8Prefix(line, 200) });
    }
}

fn networkTip(bar: *Bar, arena: std.mem.Allocator, rows: *std.ArrayList(Popup.Row)) !void {
    var list: [*c]c.struct_ifaddrs = null;
    if (c.getifaddrs(&list) != 0) return textRows(arena, rows, "Network Status");
    defer c.freeifaddrs(list);
    var names: [8][]const u8 = undefined;
    var count: usize = 0;
    var it = list;
    while (it != null) : (it = it.*.ifa_next) {
        const name = std.mem.span(it.*.ifa_name);
        if (std.mem.eql(u8, name, "lo") or it.*.ifa_addr == null or count == names.len) continue;
        for (names[0..count]) |seen| {
            if (std.mem.eql(u8, seen, name)) break;
        } else {
            names[count] = name;
            count += 1;
        }
    }
    for (names[0..count]) |name| {
        var v4: std.ArrayList(u8) = .empty;
        var v6: std.ArrayList(u8) = .empty;
        it = list;
        while (it != null) : (it = it.*.ifa_next) {
            const addr = it.*.ifa_addr;
            if (addr == null or !std.mem.eql(u8, std.mem.span(it.*.ifa_name), name)) continue;
            const family = addr.*.sa_family;
            if (family != linux.AF.INET and family != linux.AF.INET6) continue;
            var host: [64]u8 = undefined;
            const len: u32 = if (family == linux.AF.INET) 16 else 28;
            if (c.getnameinfo(addr, len, &host, host.len, null, 0, c.NI_NUMERICHOST) != 0) continue;
            const text = std.mem.sliceTo(&host, 0);
            if (std.mem.startsWith(u8, text, "fe80") or std.mem.startsWith(u8, text, "169.254.")) continue;
            const out = if (family == linux.AF.INET) &v4 else &v6;
            if (out.items.len > 0) try out.appendSlice(arena, ", ");
            try out.appendSlice(arena, text);
        }
        if (v4.items.len == 0 and v6.items.len == 0) continue;
        var path: [128]u8 = undefined;
        const wireless = std.fmt.bufPrintSentinel(&path, "/sys/class/net/{s}/wireless", .{name}, 0) catch continue;
        const net = bar.network;
        const header = if (net.connected and c.access(wireless.ptr, c.F_OK) == 0)
            try std.fmt.allocPrint(arena, "{s}  {s} ({d}%)", .{ name, net.name[0..net.name_len], net.signal })
        else
            try arena.dupe(u8, name);
        try rows.append(arena, .{ .kind = .text, .label = header });
        for ([_][]const u8{ v4.items, v6.items }) |addresses| if (addresses.len > 0) {
            try rows.append(arena, .{ .kind = .text, .label = try std.fmt.allocPrint(arena, "    {s}", .{addresses}) });
        };
    }
    if (rows.items.len == 0) try textRows(arena, rows, "No addresses");
}

fn bluetoothTip(bar: *Bar, arena: std.mem.Allocator, rows: *std.ArrayList(Popup.Row)) !void {
    const bt = &bar.bluetooth;
    if (!bt.known or !bt.powered) return textRows(arena, rows, "Bluetooth: Powered Off");
    const adapter = &bt.adapter;
    const title = if (adapter.name_len > 0) adapter.name[0..adapter.name_len] else "Bluetooth Adapter";
    try textRows(arena, rows, try std.fmt.allocPrint(arena, "{s}  {s}", .{ title, adapter.address[0..adapter.address_len] }));
    for (bt.devices[0..bt.device_count]) |*device| {
        const line = if (device.battery) |pct|
            try std.fmt.allocPrint(arena, "   {s}  {s}  {d}%", .{ device.name[0..device.name_len], device.address[0..device.address_len], pct })
        else
            try std.fmt.allocPrint(arena, "   {s}  {s}", .{ device.name[0..device.name_len], device.address[0..device.address_len] });
        try textRows(arena, rows, line);
    }
}

fn placePopup(bar: *Bar, popup: *Popup) void {
    const s = bar.surface orelse return;
    const scale = @as(f32, @floatFromInt(s.scale120)) / 120;
    popup.layout(bar.gpa, &bar.fonts, scale, switch (popup.kind) {
        .power => menu_width,
        .tray => tray_menu_width,
        .tooltip => 0,
    });
    popup.height = @min(popup.height, max_popup_height);
    const room: f32 = @floatFromInt(s.logical_width -| popup.width);
    const left = if (bar.popupAnchor(popup.kind)) |centre| centre - @as(f32, @floatFromInt(popup.width)) / 2 else room;
    popup.left = @intFromFloat(@round(std.math.clamp(left, 0, room)));
}

fn openPopup(bar: *Bar, kind: Popup.Kind) void {
    bar.closePopup();
    const s = bar.surface orelse return;
    bar.popup = .{ .kind = kind, .arena = .init(bar.gpa) };
    const popup = &bar.popup.?;
    bar.buildRows(popup) catch {};
    if (popup.rows.len == 0) return bar.closePopup();
    bar.placePopup(popup);
    popup.surface = Surface.createLayer(bar.gpa, bar.client, bar.gfx, bar.loop, s.output, .{
        .layer = if (kind == .tooltip) .overlay else .top,
        .anchor = .{ .left = true, .bottom = true },
        .width = popup.width,
        .height = popup.height,
        .margin = .{ 0, 0, 0, popup.left },
        .namespace = if (kind == .tooltip) "bar-tooltip" else "bar-menu",
    }, .{ .ctx = bar, .draw = draw, .closed = closed }) catch |err| {
        std.log.err("popup failed: {t}", .{err});
        return bar.closePopup();
    };
}

fn updatePopup(bar: *Bar) void {
    const popup = if (bar.popup) |*p| p else return;
    const before = .{ popup.width, popup.height, popup.left };
    bar.buildRows(popup) catch {};
    if (popup.rows.len == 0) return bar.closePopup();
    bar.placePopup(popup);
    popup.dirty = true;
    const surface = popup.surface orelse return;
    if (std.meta.eql(before, .{ popup.width, popup.height, popup.left })) return surface.requestDraw();
    const ls = surface.layer_surface orelse return;
    ls.setSize(popup.width, popup.height);
    ls.setMargin(0, 0, 0, popup.left);
    surface.wl_surface.commit();
    surface.requestDraw();
}

fn closePopup(bar: *Bar) void {
    bar.close_timer.disarm();
    bar.pending_menu = null;
    var popup = bar.popup orelse return;
    bar.popup = null;
    bar.gfx.device.deviceWaitIdle() catch {};
    if (popup.surface) |s| s.destroy();
    if (popup.texture) |*t| t.destroy(bar.gfx);
    popup.arena.deinit();
    if (popup.kind == .tray) if (bar.tray) |t| t.closeMenu();
}

fn onSensor(ctx: *anyopaque) void {
    const bar: *Bar = @ptrCast(@alignCast(ctx));
    bar.invalidate();
}

fn onScroll(ctx: *anyopaque, surface: *wl.Surface, pos: [2]f64, amount: f64) void {
    const bar: *Bar = @ptrCast(@alignCast(ctx));
    const s = bar.surface orelse return;
    const y = pos[1] - bar.offset();
    if (s.wl_surface != surface or y < 0 or y >= height) return;
    const module = bar.moduleAt(pos[0]) orelse return;
    bar.stopTooltip();
    bar.scroll += amount;
    if (module == .network or module == .bluetooth) {
        if (@abs(bar.scroll) < scroll_notch) return;
        const forward = bar.scroll > 0;
        bar.scroll = 0;
        if (module == .network) {
            bar.show_ip = !bar.show_ip;
        } else {
            const count = bar.bluetooth.device_count;
            if (count < 2) return;
            bar.bt_index = (bar.bt_index % count + (if (forward) 1 else count - 1)) % count;
        }
        return bar.invalidate();
    }
    const steps: i32 = @intFromFloat(std.math.clamp(@trunc(-bar.scroll / scroll_per_step), -20, 20));
    if (steps == 0) return;
    bar.scroll += @as(f64, @floatFromInt(steps)) * scroll_per_step;
    switch (module) {
        .tray => if (bar.tray) |tray| if (bar.iconAt(pos[0])) |hit| {
            if (tray.find(hit.serial)) |item| tray.scroll(item, steps * 120);
        },
        .audio => if (bar.audio) |a| {
            a.step(steps);
            bar.invalidate();
        },
        .backlight => {
            const current = bar.backlight.percent orelse return;
            const next = std.math.clamp(@as(i32, @intCast(current)) + steps * backlight_step, 1, 100);
            var buf: [96]u8 = undefined;
            const command = std.fmt.bufPrint(&buf, "dispatch hl.dsp.exec_cmd([[brightnessctl set {d}%]])", .{next}) catch return;
            bar.dispatch(command);
            bar.backlight.percent = @intCast(next);
            bar.invalidate();
        },
        else => {},
    }
}

fn readRadios(bar: *Bar) bool {
    const bus = bar.system_bus orelse return false;
    const network = Radio.readNetwork(bus);
    const bluetooth = Radio.readBluetooth(bus);
    const changed = !std.meta.eql(network, bar.network) or !std.meta.eql(bluetooth, bar.bluetooth);
    bar.network = network;
    bar.bluetooth = bluetooth;
    bus.dispatch();
    return changed;
}

fn closed(ctx: *anyopaque, surface: *Surface) void {
    const bar: *Bar = @ptrCast(@alignCast(ctx));
    if (bar.surface == surface) bar.surface = null;
    if (bar.popup) |*p| if (p.surface == surface) {
        p.surface = null;
        bar.closePopup();
    };
    surface.destroy();
}

fn invalidate(bar: *Bar) void {
    bar.dirty = true;
    if (bar.surface) |s| s.requestDraw();
}

fn onTick(timer: *Loop.Timer) void {
    const bar: *Bar = @fieldParentPtr("timer", timer);
    bar.ticks += 1;
    bar.refresh();
}

fn onBlink(timer: *Loop.Timer) void {
    const bar: *Bar = @fieldParentPtr("blink_timer", timer);
    bar.blink_on = !bar.blink_on;
    bar.invalidate();
}

fn refresh(bar: *Bar) void {
    var changed = bar.readClock();
    if (bar.ticks % 2 == 0) changed = bar.readCpu() or changed;
    if (bar.ticks % 5 == 0) {
        changed = bar.readTemperature() or changed;
        changed = bar.readBattery() or changed;
    }
    if (bar.ticks % 3 == 0) changed = bar.readRadios() or changed;
    if (changed) bar.invalidate();
}

fn readClock(bar: *Bar) bool {
    var tm: c.struct_tm = undefined;
    const now = c.time(null);
    if (c.localtime_r(&now, &tm) == null) return false;
    var buf: [16]u8 = undefined;
    const text = if (bar.show_date)
        std.fmt.bufPrint(&buf, "{d}-{d:0>2}-{d:0>2}", .{ @as(u32, @intCast(tm.tm_year + 1900)), @as(u32, @intCast(tm.tm_mon + 1)), @as(u32, @intCast(tm.tm_mday)) }) catch return false
    else
        std.fmt.bufPrint(&buf, "{d:0>2}:{d:0>2} {s}", .{ @as(u32, @intCast(@mod(tm.tm_hour + 11, 12) + 1)), @as(u32, @intCast(tm.tm_min)), if (tm.tm_hour < 12) "AM" else "PM" }) catch return false;
    if (std.mem.eql(u8, text, bar.clock[0..bar.clock_len])) return false;
    @memcpy(bar.clock[0..text.len], text);
    bar.clock_len = text.len;
    return true;
}

fn readCpu(bar: *Bar) bool {
    var buf: [256]u8 = undefined;
    const data = Status.readSmall("/proc/stat", &buf) orelse return false;
    var line = std.mem.tokenizeScalar(u8, data[0 .. std.mem.indexOfScalar(u8, data, '\n') orelse data.len], ' ');
    _ = line.next();
    var total: u64 = 0;
    var idle: u64 = 0;
    var i: usize = 0;
    while (line.next()) |field| : (i += 1) {
        const v = std.fmt.parseInt(u64, field, 10) catch break;
        total += v;
        if (i == 3 or i == 4) idle += v;
    }
    const d_total = total -| bar.cpu_total;
    const d_idle = idle -| bar.cpu_idle;
    bar.cpu_total = total;
    bar.cpu_idle = idle;
    if (d_total == 0) return false;
    const percent: u32 = @intCast(((d_total -| d_idle) * 100 + d_total / 2) / d_total);
    defer bar.cpu_percent = percent;
    return percent != bar.cpu_percent;
}

fn readNumber(path: [:0]const u8) ?u64 {
    var buf: [32]u8 = undefined;
    const data = Status.readSmall(path, &buf) orelse return null;
    return std.fmt.parseInt(u64, std.mem.trim(u8, data, " \n"), 10) catch null;
}

fn readTemperature(bar: *Bar) bool {
    const milli = readNumber("/sys/class/thermal/thermal_zone0/temp") orelse 0;
    const value: u32 = @intCast((milli + 500) / 1000);
    defer bar.temperature = value;
    return value != bar.temperature;
}

fn batteryValue(comptime name: []const u8, comptime file: []const u8) ?u64 {
    return readNumber("/sys/class/power_supply/" ++ name ++ "/" ++ file);
}

fn readBattery(bar: *Bar) bool {
    const next: ?Battery = inline for (.{ "BAT0", "BAT1", "BAT2" }) |name| {
        if (batteryValue(name, "capacity")) |percent| {
            var buf: [32]u8 = undefined;
            const state = std.mem.trim(u8, Status.readSmall("/sys/class/power_supply/" ++ name ++ "/status", &buf) orelse "", " \n");
            const charging = std.mem.eql(u8, state, "Charging") or std.mem.eql(u8, state, "Not charging");
            const now = batteryValue(name, "energy_now") orelse batteryValue(name, "charge_now") orelse 0;
            const full = batteryValue(name, "energy_full") orelse batteryValue(name, "charge_full") orelse 0;
            const rate = batteryValue(name, "power_now") orelse batteryValue(name, "current_now") orelse 0;
            const left = if (charging) full -| now else now;
            break .{
                .percent = @intCast(@min(percent, 100)),
                .charging = charging,
                .seconds = if (rate > 0) left * 3600 / rate else 0,
            };
        }
    } else null;
    defer bar.battery = next;
    const critical = if (next) |b| b.percent <= 15 and !b.charging else false;
    if (critical != bar.blinking) {
        bar.blinking = critical;
        bar.blink_on = true;
        if (critical) bar.blink_timer.arm(500 * std.time.ns_per_ms, 500 * std.time.ns_per_ms) else bar.blink_timer.disarm();
    }
    return !std.meta.eql(next, bar.battery);
}

fn connectEvents(bar: *Bar) !void {
    const fd = try hyprland.connectEvents(bar.environ);
    errdefer _ = linux.close(fd);
    bar.events_source = .{ .ctx = bar, .func = onEvents };
    try bar.loop.add(fd, Loop.readable, &bar.events_source);
    bar.events_fd = fd;

    const body = hyprland.request(bar.gpa, bar.environ, "j/activewindow") catch return;
    defer bar.gpa.free(body);
    const Window = struct { class: []const u8 = "", title: []const u8 = "" };
    const parsed = std.json.parseFromSlice(Window, bar.gpa, body, .{ .ignore_unknown_fields = true }) catch return;
    defer parsed.deinit();
    bar.setWindow(parsed.value.class, parsed.value.title);
}

fn onEvents(ctx: *anyopaque, _: u32) void {
    const bar: *Bar = @ptrCast(@alignCast(ctx));
    var buf: [4096]u8 = undefined;
    const n = linux.read(bar.events_fd, &buf, buf.len);
    if (linux.errno(n) != .SUCCESS or n == 0) {
        std.log.warn("bar: hyprland event socket closed", .{});
        bar.loop.remove(bar.events_fd);
        _ = linux.close(bar.events_fd);
        bar.events_fd = -1;
        return;
    }
    for (buf[0..n]) |byte| {
        if (byte == '\n') {
            if (!bar.line_overflow) bar.event(bar.line[0..bar.line_len]);
            bar.line_len = 0;
            bar.line_overflow = false;
        } else if (bar.line_len < bar.line.len) {
            bar.line[bar.line_len] = byte;
            bar.line_len += 1;
        } else bar.line_overflow = true;
    }
}

fn event(bar: *Bar, text: []const u8) void {
    const split = std.mem.indexOf(u8, text, ">>") orelse return;
    const name = text[0..split];
    const data = std.mem.trim(u8, text[split + 2 ..], " \r");
    if (std.mem.eql(u8, name, "activewindow")) {
        const comma = std.mem.indexOfScalar(u8, data, ',') orelse data.len;
        bar.setWindow(data[0..comma], if (comma < data.len) data[comma + 1 ..] else "");
    } else if (std.mem.eql(u8, name, "activewindowv2") and data.len > 0) {
        const address = std.fmt.parseInt(u64, data, 16) catch return;
        if (address == bar.focused) return;
        bar.focused = address;
        if (bar.popup) |p| if (p.kind != .tooltip) bar.closePopup();
    } else if (std.mem.eql(u8, name, "closewindow") or
        (std.mem.eql(u8, name, "activewindowv2") and data.len == 0) or
        (std.mem.eql(u8, name, "workspace") and (data.len == 0 or std.mem.eql(u8, data, "0"))))
    {
        bar.setWindow("", "");
    }
}

fn utf8Prefix(text: []const u8, max: usize) []const u8 {
    if (text.len <= max) return text;
    var end = max;
    while (end > 0 and text[end] & 0xC0 == 0x80) end -= 1;
    return text[0..end];
}

fn setWindow(bar: *Bar, class: []const u8, full_title: []const u8) void {
    const cls = utf8Prefix(class, bar.class.len);
    const cut = std.mem.indexOf(u8, full_title, " — ") orelse full_title.len;
    const title = utf8Prefix(full_title[0..cut], bar.title.len);
    if (std.mem.eql(u8, cls, bar.class[0..bar.class_len]) and std.mem.eql(u8, title, bar.title[0..bar.title_len])) return;
    @memcpy(bar.class[0..cls.len], cls);
    bar.class_len = cls.len;
    @memcpy(bar.title[0..title.len], title);
    bar.title_len = title.len;
    bar.invalidate();
}

fn windowIcon(class: []const u8) ?[]const u8 {
    const icons = [_][2][]const u8{
        .{ "librewolf", "\u{f269}" },
        .{ "krita", "\u{f1fc}" },
        .{ "com.mitchellh.ghostty", "\u{e795}" },
        .{ "emacs", "\u{e632}" },
        .{ "vesktop", "\u{f392}" },
        .{ "GitKraken", "\u{f3a6}" },
        .{ "Spotify", "\u{f1bc}" },
        .{ "org.twosheds.iwgtk", "\u{f1eb}" },
    };
    for (icons) |entry| if (std.mem.eql(u8, entry[0], class)) return entry[1];
    return null;
}

fn windowLabel(bar: *const Bar, buf: []u8) []const u8 {
    const class = bar.class[0..bar.class_len];
    const title = bar.title[0..bar.title_len];
    if (class.len == 0 and title.len == 0) return idle_title;
    if (windowIcon(class)) |icon| return std.fmt.bufPrint(buf, "{s} {s}", .{ icon, title }) catch title;
    return if (title.len > 0) title else class;
}

fn measure(bar: *Bar, text: []const u8, scale: f32) !f32 {
    return try bar.fonts.measure(bar.gpa, text) / scale;
}

fn primaryIp(buf: []u8) ?[]const u8 {
    var list: [*c]c.struct_ifaddrs = null;
    if (c.getifaddrs(&list) != 0) return null;
    defer c.freeifaddrs(list);
    var it = list;
    while (it != null) : (it = it.*.ifa_next) {
        const addr = it.*.ifa_addr;
        if (addr == null or addr.*.sa_family != linux.AF.INET) continue;
        var path: [128]u8 = undefined;
        const wireless = std.fmt.bufPrintSentinel(&path, "/sys/class/net/{s}/wireless", .{std.mem.span(it.*.ifa_name)}, 0) catch continue;
        if (c.access(wireless.ptr, c.F_OK) != 0) continue;
        if (c.getnameinfo(addr, 16, buf.ptr, @intCast(buf.len), null, 0, c.NI_NUMERICHOST) != 0) continue;
        return std.mem.sliceTo(buf, 0);
    }
    return null;
}

fn drawText(bar: *Bar, canvas: Canvas, x: f32, text: []const u8, color: Rgb) !void {
    try canvas.text(bar.gpa, &bar.fonts, x, 0, height, text, color);
}

const Pill = struct {
    module: Module,
    text: []const u8,
    color: ?Rgb,
    text_color: Rgb = dark,
    pad: f32 = 7,
};

fn render(bar: *Bar, width: u32, px_height: u32, logical_width: f32, scale: f32) !void {
    const pixels = try bar.gpa.alloc(u8, @as(usize, width) * px_height * 4);
    defer bar.gpa.free(pixels);
    const canvas: Canvas = .{ .width = width, .height = px_height, .scale = scale, .pixels = pixels };
    canvas.fillRect(0, 0, logical_width + 1, height, bg);
    bar.fonts.setSize(font_size * scale);
    bar.hits = @splat(.{ 0, 0 });
    bar.tray_count = 0;

    var temp_buf: [32]u8 = undefined;
    var cpu_buf: [32]u8 = undefined;
    var bat_buf: [48]u8 = undefined;
    var pills: [5]Pill = undefined;
    var count: usize = 0;
    const hot = bar.temperature >= 80;
    pills[count] = .{ .module = .temperature, .text = try std.fmt.bufPrint(&temp_buf, "{d}°C {s}", .{ bar.temperature, if (hot) "\u{f2c7}" else "\u{f2c8}" }), .color = if (hot) fuchsia else lavender };
    count += 1;
    pills[count] = .{ .module = .cpu, .text = try std.fmt.bufPrint(&cpu_buf, "{d}% \u{f2db}", .{bar.cpu_percent}), .color = lavender };
    count += 1;
    if (bar.battery) |b| {
        const icon: []const u8 = if (b.charging) "\u{f0e7}" else if (b.percent > 90) "\u{f240}" else if (b.percent > 60) "\u{f241}" else if (b.percent > 30) "\u{f242}" else if (b.percent > 10) "\u{f243}" else "\u{f244}";
        const text = if (!bar.show_time)
            try std.fmt.bufPrint(&bat_buf, "{d}% {s}", .{ b.percent, icon })
        else if (b.seconds == 0)
            try std.fmt.bufPrint(&bat_buf, "… {s}", .{icon})
        else
            try std.fmt.bufPrint(&bat_buf, "{d}h {d}m {s}", .{ b.seconds / 3600, b.seconds % 3600 / 60, icon });
        const critical = b.percent <= 15 and !b.charging;
        const color = if (b.charging) teal else if (!critical) pale_violet else if (bar.blink_on) fuchsia else light;
        pills[count] = .{ .module = .battery, .text = text, .color = color };
        count += 1;
    }
    pills[count] = .{ .module = .clock, .text = bar.clock[0..bar.clock_len], .color = lavender };
    count += 1;
    pills[count] = .{ .module = .power, .text = "\u{f011}", .color = null, .text_color = light, .pad = 3 };
    count += 1;

    var right = logical_width - margin;
    var i = count;
    while (i > 0) {
        i -= 1;
        const pill = pills[i];
        const text_w = try bar.measure(pill.text, scale);
        const w = @ceil(text_w) + pill.pad * 2;
        right -= w;
        if (pill.color) |color| canvas.fillRect(right, 0, w, height, color);
        try bar.drawText(canvas, right + (w - text_w) / 2, pill.text, pill.text_color);
        bar.hits[@intFromEnum(pill.module)] = .{ right, right + w };
        right -= spacing;
    }

    right = bar.renderTray(canvas, right) catch right;

    var left: f32 = margin;
    var net_buf: [128]u8 = undefined;
    var bt_buf: [128]u8 = undefined;
    var audio_buf: [64]u8 = undefined;
    var light_buf: [32]u8 = undefined;
    var stubs: [5]Pill = undefined;
    var left_count: usize = 0;
    stubs[left_count] = .{ .module = .keyboard, .text = "\u{f11c}", .color = null, .text_color = light, .pad = 3 };
    left_count += 1;

    const net = bar.network;
    var ip_buf: [64]u8 = undefined;
    const ip = if (bar.show_ip and net.connected) primaryIp(&ip_buf) else null;
    const net_text = if (!net.known)
        "\u{f05a9}"
    else if (!net.connected)
        "Disconnected \u{f05aa}"
    else if (ip) |address|
        try std.fmt.bufPrint(&net_buf, "{s} \u{f05a9}", .{address})
    else
        try std.fmt.bufPrint(&net_buf, "{s} ({d}%) \u{f05a9}", .{ net.name[0..net.name_len], net.signal });
    stubs[left_count] = .{ .module = .network, .text = net_text, .color = if (net.known and !net.connected) fuchsia else lavender };
    left_count += 1;

    const bt = bar.bluetooth;
    const bt_text = if (!bt.known or !bt.powered)
        "\u{f294} Off"
    else if (bt.device_count == 0)
        "\u{f294} On"
    else device: {
        const device = &bt.devices[bar.bt_index % bt.device_count];
        const name = device.name[0..device.name_len];
        break :device if (device.battery) |pct|
            try std.fmt.bufPrint(&bt_buf, "\u{f294} {s} {d}%", .{ name, pct })
        else
            try std.fmt.bufPrint(&bt_buf, "\u{f294} {s}", .{name});
    };
    stubs[left_count] = .{ .module = .bluetooth, .text = bt_text, .color = if (bt.powered) lavender else fuchsia };
    left_count += 1;

    if (bar.audio) |audio| if (audio.state.sink.present) {
        const sink = audio.state.sink;
        const source = audio.state.source;
        var w = std.Io.Writer.fixed(&audio_buf);
        if (sink.muted) try w.writeAll("\u{eee8}") else {
            const icon: []const u8 = if (sink.volume > 0.6) "\u{f028}" else if (sink.volume > 0) "\u{f027}" else "\u{f026}";
            try w.print("{d}% {s}", .{ @as(u32, @intFromFloat(@round(sink.volume * 100))), icon });
        }
        if (source.present) {
            if (source.muted) try w.writeAll("  \u{f131}") else try w.print("  \u{f130} {d}%", .{@as(u32, @intFromFloat(@round(source.volume * 100)))});
        }
        stubs[left_count] = .{ .module = .audio, .text = w.buffered(), .color = lavender };
        left_count += 1;
    };

    if (bar.backlight.percent) |pct| {
        const icons = [_][]const u8{ "\u{e38d}", "\u{e3c9}", "\u{e3cb}", "\u{e3cd}", "\u{e3ce}", "\u{e3cf}", "\u{e3d1}", "\u{e3d3}", "\u{e39b}" };
        const icon = icons[@min(icons.len - 1, pct * icons.len / 100)];
        stubs[left_count] = .{ .module = .backlight, .text = try std.fmt.bufPrint(&light_buf, "{d}% {s}", .{ pct, icon }), .color = pale_violet };
        left_count += 1;
    }

    for (stubs[0..left_count]) |pill| {
        const text_w = try bar.measure(pill.text, scale);
        const w = @ceil(text_w) + pill.pad * 2;
        if (pill.color) |color| canvas.fillRect(left, 0, w, height, color);
        try bar.drawText(canvas, left + (w - text_w) / 2, pill.text, pill.text_color);
        bar.hits[@intFromEnum(pill.module)] = .{ left, left + w };
        left += w + spacing;
    }

    const extent = @max(left - spacing, logical_width - (right + spacing));
    const max_width = logical_width - 2 * (extent + 4) - title_margin;
    var label_buf: [1200]u8 = undefined;
    var label = bar.windowLabel(&label_buf);
    var label_w = try bar.measure(label, scale);
    var elided_buf: [1204]u8 = undefined;
    if (label_w > max_width) {
        var keep = label.len;
        const full = label;
        while (keep > 0 and label_w > max_width) {
            const step = @max(1, keep / 32);
            keep = utf8Prefix(full, keep - step).len;
            label = try std.fmt.bufPrint(&elided_buf, "{s}…", .{full[0..keep]});
            label_w = try bar.measure(label, scale);
        }
    }
    if (max_width > 0 and label.len > 0) {
        const x = (logical_width - label_w) / 2;
        try bar.drawText(canvas, x, label, title_color);
        bar.hits[@intFromEnum(Module.title)] = .{ x - title_margin / 2, x + label_w + title_margin / 2 };
    }

    if (bar.expanded()) try View.draw(bar.gpa, canvas, &bar.key_fonts, bar.osk, height, logical_width);
    try bar.upload(&bar.texture, canvas);
}

fn upload(bar: *Bar, texture: *?Texture, canvas: Canvas) !void {
    try bar.gfx.device.deviceWaitIdle();
    if (texture.*) |*t| if (t.width != canvas.width or t.height != canvas.height) {
        t.destroy(bar.gfx);
        texture.* = null;
    };
    if (texture.* == null) texture.* = try Texture.create(bar.gfx, .{ .width = canvas.width, .height = canvas.height, .format = .r8g8b8a8_unorm });
    var shot = try Texture.OneShot.begin(bar.gfx);
    try texture.*.?.upload(&shot, &.{canvas.pixels});
    try shot.finish();
}

fn renderTray(bar: *Bar, canvas: Canvas, right: f32) !f32 {
    const tray = bar.tray orelse return right;
    var count: usize = 0;
    for (tray.items.items) |item| if (item.visible() and count < bar.tray_hits.len) {
        count += 1;
    };
    if (count == 0) return right;
    const n: f32 = @floatFromInt(count);
    const w = 7 * 2 + n * icon_size + (n - 1) * icon_gap;
    const start = right - w;
    canvas.fillRect(start, 0, w, height, lavender);
    var x = start + 7;
    for (tray.items.items) |item| {
        if (!item.visible() or bar.tray_count == count) continue;
        if (item.icon) |icon| canvas.image(x, (height - icon_size) / 2, icon_size, icon_size, icon) else try bar.drawText(canvas, x + 4, "\u{f128}", dark);
        bar.tray_hits[bar.tray_count] = .{ .serial = item.serial, .x0 = x - @as(f32, icon_gap) / 2, .x1 = x + icon_size + @as(f32, icon_gap) / 2 };
        bar.tray_count += 1;
        x += icon_size + icon_gap;
    }
    bar.hits[@intFromEnum(Module.tray)] = .{ start, right };
    return start - spacing;
}

fn renderPopup(bar: *Bar, popup: *Popup, width: u32, px_height: u32, scale: f32) !void {
    const pixels = try bar.gpa.alloc(u8, @as(usize, width) * px_height * 4);
    defer bar.gpa.free(pixels);
    @memset(pixels, 0);
    const canvas: Canvas = .{ .width = width, .height = px_height, .scale = scale, .pixels = pixels };
    try popup.render(bar.gpa, &bar.fonts, canvas);
    try bar.upload(&popup.texture, canvas);
}

fn toggleMenu(bar: *Bar) void {
    const open_already = if (bar.popup) |p| p.kind == .power else false;
    bar.closePopup();
    if (!open_already) bar.openPopup(.power);
}

fn onCloseTimer(timer: *Loop.Timer) void {
    const bar: *Bar = @fieldParentPtr("close_timer", timer);
    bar.closePopup();
}

fn hoverTarget(bar: *const Bar, pf: *const PointerFocus) ?Target {
    const s = bar.surface orelse return null;
    const pos = pf.pointerOn(s.wl_surface) orelse return null;
    const x = bar.barPoint(s.wl_surface, pos) orelse return null;
    return switch (bar.moduleAt(x) orelse return null) {
        .network => .network,
        .bluetooth => .bluetooth,
        .tray => if (bar.iconAt(x)) |hit| .{ .tray = hit.serial } else null,
        else => null,
    };
}

fn stopTooltip(bar: *Bar) void {
    bar.tip_timer.disarm();
    if (bar.popup) |p| if (p.kind == .tooltip) bar.closePopup();
}

fn onTipTimer(timer: *Loop.Timer) void {
    const bar: *Bar = @fieldParentPtr("tip_timer", timer);
    if (bar.popup == null and bar.tip_target != null) bar.openPopup(.tooltip);
}

fn onMoved(ctx: *anyopaque) void {
    const bar: *Bar = @ptrCast(@alignCast(ctx));
    const pf = bar.pointer_focus orelse return;
    const target = bar.hoverTarget(pf);
    if (!std.meta.eql(target, bar.tip_target)) {
        bar.stopTooltip();
        bar.tip_target = target;
        if (target != null) bar.tip_timer.arm(tip_delay_ms * std.time.ns_per_ms, 0);
    }
    const popup = if (bar.popup) |*p| p else return;
    if (popup.kind == .tooltip) return;
    const surface = popup.surface orelse return;
    const on_menu = pf.pointerOn(surface.wl_surface);
    const on_button = if (bar.surface) |s| if (pf.pointerOn(s.wl_surface)) |pos| if (bar.barPoint(s.wl_surface, pos)) |x| switch (popup.kind) {
        .power => bar.moduleAt(x) == .power,
        .tray => |serial| if (bar.iconAt(x)) |hit| hit.serial == serial else false,
        .tooltip => false,
    } else false else false else false;
    const hovered = if (on_menu) |pos| popup.rowAt(pos[1]) else null;
    if (hovered != popup.hover) {
        popup.hover = hovered;
        popup.dirty = true;
        surface.requestDraw();
    }
    if (on_menu != null or on_button) bar.close_timer.disarm() else bar.close_timer.arm(250 * std.time.ns_per_ms, 0);
}

fn run(bar: *Bar, action: Action) void {
    bar.closePopup();
    switch (action) {
        .suspend_ => {
            bar.actions.lock(bar.actions.ctx);
            bar.spawn("sleep 1; systemctl suspend");
        },
        .hibernate => bar.spawn("systemctl hibernate"),
        .shutdown => bar.spawn("systemctl poweroff"),
        .reboot => bar.spawn("systemctl reboot"),
        .logout => bar.dispatch("dispatch hl.dsp.exit()"),
        .lock => bar.actions.lock(bar.actions.ctx),
    }
}

fn draw(ctx: *anyopaque, surface: *Surface, info: Surface.DrawInfo) void {
    const bar: *Bar = @ptrCast(@alignCast(ctx));
    const extent = info.frame.extent;
    if (bar.slide.active()) bar.slide.update(info.now_ns);
    const popup: ?*Popup = if (bar.popup) |*p| (if (p.surface == surface) p else null) else null;
    const is_menu = popup != null;
    const texture = if (popup) |p| &p.texture else &bar.texture;
    const dirty = if (popup) |p| &p.dirty else &bar.dirty;
    const want: u32 = if (is_menu or bar.expanded()) extent.height else @intFromFloat(@round(height * info.scale));
    const stale = if (texture.*) |t| t.width != extent.width or t.height != want else true;
    if (dirty.* or stale) {
        const result = if (popup) |p|
            bar.renderPopup(p, extent.width, extent.height, info.scale)
        else
            bar.render(extent.width, want, @floatFromInt(info.logical_width), info.scale);
        if (result) {
            dirty.* = false;
        } else |err| std.log.err("bar render failed: {t}", .{err});
    }
    const top: f32 = if (is_menu) 0 else bar.offset();
    const lw: i32 = @intCast(info.logical_width);
    const lh: i32 = @intCast(info.logical_height);
    const solid: i32 = @intFromFloat(@ceil(top));
    const see_through = if (popup) |p| p.hasGaps() else false;
    surface.setOpaqueRect(if (see_through) null else .{ 0, solid, lw, lh - solid });
    if (popup) |p| {
        if (p.kind == .tooltip) surface.setInputRects(&.{});
    } else surface.setInputRects(&.{.{ 0, @intFromFloat(top), lw, lh - @as(i32, @intFromFloat(top)) }});

    Swapchain.beginRendering(info.frame, .{ 0, 0, 0, 0 });
    if (texture.*) |tex| {
        const w: f32 = @floatFromInt(extent.width);
        const h: f32 = @floatFromInt(extent.height);
        const y = if (is_menu) 0 else @round(top * info.scale);
        const push: Push = .{ .rect = .{ 0, y, w, @floatFromInt(tex.height) }, .target = .{ w, h }, .params = .{ info.color.outScale(), 1, 0, 0 } };
        bar.pass.bind(info.frame.cmd, extent.width, extent.height, &.{tex.view}, std.mem.asBytes(&push));
        info.frame.cmd.draw(6, 1, 0, 0);
    }
    info.frame.cmd.endRendering();
    surface.setAnimating(!is_menu and bar.slide.active());
}

fn moduleAt(bar: *const Bar, x: f64) ?Module {
    for (bar.hits, 0..) |hit, i| {
        if (x >= hit[0] and x < hit[1]) return @enumFromInt(i);
    }
    return null;
}

fn onPress(_: *anyopaque, _: *wl.Surface, _: [2]f64) void {}

fn onRelease(ctx: *anyopaque, surface: *wl.Surface, start: [2]f64, pos: [2]f64) void {
    const bar: *Bar = @ptrCast(@alignCast(ctx));
    if (bar.held) {
        bar.held = false;
        return;
    }
    if (bar.popup) |*p| if (p.surface) |menu| if (menu.wl_surface == surface) {
        if (p.kind == .tooltip) return;
        const i = p.rowAt(pos[1]) orelse return;
        if (p.rowAt(start[1]) != i or pos[0] < 0 or pos[0] >= @as(f64, @floatFromInt(p.width))) return;
        const row = p.rows[i];
        if (p.kind == .power) return bar.run(@enumFromInt(row.id));
        const tray = bar.tray orelse return;
        if (row.mark == .opened or row.mark == .closed) return tray.toggleSubmenu(row.id);
        tray.click(row.id);
        return bar.closePopup();
    };
    const s = bar.surface orelse return;
    const y = pos[1] - bar.offset();
    if (s.wl_surface != surface or y < 0 or y >= height) return;
    const module = bar.moduleAt(pos[0]) orelse return;
    if (bar.moduleAt(start[0]) != module) return;
    if (module != .power and module != .tray) bar.closePopup();
    switch (module) {
        .tray => {
            const tray = bar.tray orelse return;
            const hit = bar.iconAt(pos[0]) orelse return;
            const item = tray.find(hit.serial) orelse return;
            if (item.item_is_menu and item.menu_path.len > 0) return bar.trayMenu(hit.serial);
            bar.closePopup();
            tray.activate(item, @intFromFloat(pos[0]), 0);
        },
        .clock => {
            bar.show_date = !bar.show_date;
            _ = bar.readClock();
            bar.invalidate();
        },
        .battery => {
            bar.show_time = !bar.show_time;
            bar.invalidate();
        },
        .keyboard => bar.toggleKeyboard(),
        .network => bar.spawn("ghostty --command=impala"),
        .bluetooth => bar.spawn("ghostty --command=bluetuith"),
        .audio => bar.spawn("ghostty --command=pulsemixer"),
        .backlight => bar.spawn("ghostty --command=hyprmoncfg"),
        .cpu, .temperature => bar.spawn("ghostty --command=btop"),
        .title => bar.spawn("killall rofi || rofi -show drun"),
        .power => bar.toggleMenu(),
    }
}

fn spawn(bar: *Bar, comptime command: []const u8) void {
    bar.dispatch("dispatch hl.dsp.exec_cmd([[" ++ command ++ "]])");
}

fn dispatch(bar: *Bar, message: []const u8) void {
    const reply = hyprland.request(bar.gpa, bar.environ, message) catch |err| {
        std.log.warn("bar: could not run command: {t}", .{err});
        return;
    };
    defer bar.gpa.free(reply);
    if (!std.mem.startsWith(u8, reply, "ok")) std.log.warn("bar: hyprland: {s}", .{reply});
}
