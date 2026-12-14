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
const Bus = @import("../dbus/Bus.zig");

const wl = wayland.client.wl;
const linux = std.os.linux;
const Bar = @This();

const height = 36;
const full_height = height + Osk.height;
const slide_ms = 220;
const scroll_per_step = 7.5;
const backlight_step = 2;

const font_size = 13;
const margin = 3;
const spacing = 4;
const title_margin = 27;
const idle_title = "Trans Lives Matter <3";
const menu_width = 100;
const item_height = 20;

const Action = enum { suspend_, hibernate, shutdown, reboot, logout, lock };
const Row = union(enum) { item: struct { label: []const u8, action: Action }, separator };
const rows = [_]Row{
    .{ .item = .{ .label = "Suspend", .action = .suspend_ } },
    .{ .item = .{ .label = "Hibernate", .action = .hibernate } },
    .{ .item = .{ .label = "Shutdown", .action = .shutdown } },
    .separator,
    .{ .item = .{ .label = "Reboot", .action = .reboot } },
    .separator,
    .{ .item = .{ .label = "Log Out", .action = .logout } },
    .separator,
    .{ .item = .{ .label = "Lock", .action = .lock } },
};
const menu_height = height: {
    var total: u32 = 0;
    for (rows) |row| total += rowHeight(row);
    break :height total;
};

fn rowHeight(row: Row) u32 {
    return if (row == .separator) 1 else item_height;
}

fn rowAt(y: f64) ?usize {
    var top: f64 = 0;
    for (rows, 0..) |row, i| {
        const bottom = top + @as(f64, @floatFromInt(rowHeight(row)));
        if (y >= top and y < bottom) return if (row == .item) i else null;
        top = bottom;
    }
    return null;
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

const Module = enum { keyboard, network, bluetooth, audio, backlight, temperature, cpu, battery, clock, power, title };
const module_count = @typeInfo(Module).@"enum".field_names.len;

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
menu: ?*Surface = null,
audio: ?*Audio = null,
backlight: Backlight = .{},
system_bus: ?*Bus = null,
network: Radio.Network = .{},
bluetooth: Radio.Bluetooth = .{},
scroll: f64 = 0,
menu_texture: ?Texture = null,
menu_dirty: bool = true,
menu_hover: ?usize = null,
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

pub fn create(gpa: std.mem.Allocator, loop: *Loop, client: *Client, gfx: *const Context, environ: *const std.process.Environ.Map, pointer_focus: ?*PointerFocus, osk: *Osk, actions: Actions, system_bus: ?*Bus) !*Bar {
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
    bar.system_bus = system_bus;
    bar.backlight.init(loop, .{ .ctx = bar, .changed = onSensor });
    bar.audio = Audio.create(gpa, loop, .{ .ctx = bar, .changed = onSensor }) catch |err| blk: {
        std.log.warn("bar: no audio: {t}", .{err});
        break :blk null;
    };
    bar.refresh();
    bar.timer.arm(std.time.ns_per_s, std.time.ns_per_s);
    bar.connectEvents() catch |err| std.log.warn("bar: no hyprland events: {t}", .{err});
    if (pointer_focus) |pf| pf.addTapListener(.{ .ctx = bar, .pressed = onPress, .released = onRelease, .moved = onMoved, .down = onDown, .up = onUp, .scroll = onScroll });
    if (client.outputs.items.len > 0) bar.open(client.outputs.items[0]);
    return bar;
}

pub fn destroy(bar: *Bar) void {
    bar.closeMenu();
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
    bar.closeMenu();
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
    bar.slide.to(Surface.monotonicNs(), if (bar.osk.open) 1 else 0, slide_ms, .out_cubic);
    if (bar.surface) |s| if (s.layer_surface) |ls| ls.setExclusiveZone(bar.zone());
    bar.invalidate();
}

pub fn syncKeyboard(bar: *Bar) void {
    bar.slide.set(if (bar.osk.open) 1 else 0);
    if (bar.surface) |s| if (s.layer_surface) |ls| ls.setExclusiveZone(bar.zone());
    bar.invalidate();
}

fn offset(bar: *const Bar) f32 {
    return Osk.height * (1 - bar.slide.value);
}

fn expanded(bar: *const Bar) bool {
    return bar.osk.open or bar.slide.value > 0;
}

fn onDown(ctx: *anyopaque, id: i32, surface: *wl.Surface, pos: [2]f64) void {
    const bar: *Bar = @ptrCast(@alignCast(ctx));
    const s = bar.surface orelse return;
    if (s.wl_surface != surface or !bar.osk.open) return;
    const key = bar.osk.keyAt(pos[0], pos[1] - bar.offset() - height, @floatFromInt(s.logical_width)) orelse return;
    bar.osk.press(id, key);
    bar.invalidate();
}

fn onUp(ctx: *anyopaque, id: i32) void {
    const bar: *Bar = @ptrCast(@alignCast(ctx));
    if (bar.osk.release(id)) bar.invalidate();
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
    bar.scroll += amount;
    const steps: i32 = @intFromFloat(std.math.clamp(@trunc(-bar.scroll / scroll_per_step), -20, 20));
    if (steps == 0) return;
    bar.scroll += @as(f64, @floatFromInt(steps)) * scroll_per_step;
    switch (module) {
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
    if (bar.menu == surface) bar.menu = null;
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
    const net_text = if (!net.known)
        "\u{f05a9}"
    else if (!net.connected)
        "Disconnected \u{f05aa}"
    else
        try std.fmt.bufPrint(&net_buf, "{s} ({d}%) \u{f05a9}", .{ net.name[0..net.name_len], net.signal });
    stubs[left_count] = .{ .module = .network, .text = net_text, .color = if (net.known and !net.connected) fuchsia else lavender };
    left_count += 1;

    const bt = bar.bluetooth;
    const bt_text = if (!bt.known or !bt.powered)
        "\u{f294} Off"
    else if (bt.name_len == 0)
        "\u{f294} On"
    else if (bt.battery) |pct|
        try std.fmt.bufPrint(&bt_buf, "\u{f294} {s} {d}%", .{ bt.name[0..bt.name_len], pct })
    else
        try std.fmt.bufPrint(&bt_buf, "\u{f294} {s}", .{bt.name[0..bt.name_len]});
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

fn renderMenu(bar: *Bar, width: u32, px_height: u32, scale: f32) !void {
    const pixels = try bar.gpa.alloc(u8, @as(usize, width) * px_height * 4);
    defer bar.gpa.free(pixels);
    const canvas: Canvas = .{ .width = width, .height = px_height, .scale = scale, .pixels = pixels };
    canvas.fillRect(0, 0, menu_width + 1, menu_height + 1, bg);
    bar.fonts.setSize(font_size * scale);
    var top: f32 = 0;
    for (rows, 0..) |row, i| {
        const h: f32 = @floatFromInt(rowHeight(row));
        switch (row) {
            .separator => canvas.fillRect(0, top, menu_width + 1, h, lavender),
            .item => |item| {
                const hovered = bar.menu_hover == i;
                if (hovered) canvas.fillRect(0, top, menu_width + 1, h, lavender);
                try canvas.text(bar.gpa, &bar.fonts, 7, top, h, item.label, if (hovered) dark else light);
            },
        }
        top += h;
    }
    canvas.fillRect(0, 0, menu_width + 1, 1, lavender);
    canvas.fillRect(0, menu_height - 1, menu_width + 1, 1, lavender);
    canvas.fillRect(0, 0, 1, menu_height + 1, lavender);
    canvas.fillRect(menu_width - 1, 0, 1, menu_height + 1, lavender);
    try bar.upload(&bar.menu_texture, canvas);
}

fn toggleMenu(bar: *Bar) void {
    if (bar.menu != null) return bar.closeMenu();
    const s = bar.surface orelse return;
    bar.menu_hover = null;
    bar.menu_dirty = true;
    bar.menu = Surface.createLayer(bar.gpa, bar.client, bar.gfx, bar.loop, s.output, .{
        .layer = .top,
        .anchor = .{ .right = true, .bottom = true },
        .width = menu_width,
        .height = menu_height,
        .namespace = "bar-menu",
    }, .{ .ctx = bar, .draw = draw, .closed = closed }) catch |err| {
        std.log.err("power menu failed: {t}", .{err});
        return;
    };
}

fn closeMenu(bar: *Bar) void {
    bar.close_timer.disarm();
    const menu = bar.menu orelse return;
    bar.menu = null;
    bar.gfx.device.deviceWaitIdle() catch {};
    menu.destroy();
    if (bar.menu_texture) |*t| t.destroy(bar.gfx);
    bar.menu_texture = null;
}

fn onCloseTimer(timer: *Loop.Timer) void {
    const bar: *Bar = @fieldParentPtr("close_timer", timer);
    bar.closeMenu();
}

fn onMoved(ctx: *anyopaque) void {
    const bar: *Bar = @ptrCast(@alignCast(ctx));
    const menu = bar.menu orelse return;
    const pf = bar.pointer_focus orelse return;
    const on_menu = pf.pointerOn(menu.wl_surface);
    const on_button = if (bar.surface) |s| if (pf.pointerOn(s.wl_surface)) |pos| pos[1] - bar.offset() < height and bar.moduleAt(pos[0]) == .power else false else false;
    const hovered = if (on_menu) |pos| rowAt(pos[1]) else null;
    if (hovered != bar.menu_hover) {
        bar.menu_hover = hovered;
        bar.menu_dirty = true;
        menu.requestDraw();
    }
    if (on_menu != null or on_button) bar.close_timer.disarm() else bar.close_timer.arm(250 * std.time.ns_per_ms, 0);
}

fn run(bar: *Bar, action: Action) void {
    bar.closeMenu();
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
    const is_menu = bar.menu == surface;
    const texture = if (is_menu) &bar.menu_texture else &bar.texture;
    const dirty = if (is_menu) &bar.menu_dirty else &bar.dirty;
    const want: u32 = if (is_menu or bar.expanded()) extent.height else @intFromFloat(@round(height * info.scale));
    const stale = if (texture.*) |t| t.width != extent.width or t.height != want else true;
    if (dirty.* or stale) {
        const result = if (is_menu)
            bar.renderMenu(extent.width, extent.height, info.scale)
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
    surface.setOpaqueRect(.{ 0, solid, lw, lh - solid });
    if (!is_menu) surface.setInputRects(&.{.{ 0, @intFromFloat(top), lw, lh - @as(i32, @intFromFloat(top)) }});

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
    if (bar.menu) |menu| if (menu.wl_surface == surface) {
        const i = rowAt(pos[1]) orelse return;
        if (rowAt(start[1]) != i or pos[0] < 0 or pos[0] >= menu_width) return;
        return bar.run(rows[i].item.action);
    };
    const s = bar.surface orelse return;
    const y = pos[1] - bar.offset();
    if (s.wl_surface != surface or y < 0 or y >= height) return;
    const module = bar.moduleAt(pos[0]) orelse return;
    if (bar.moduleAt(start[0]) != module) return;
    if (module != .power) bar.closeMenu();
    switch (module) {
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
        .backlight => {},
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
