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

const wl = wayland.client.wl;
const linux = std.os.linux;
const Bar = @This();

const height = 36;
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

const Rgb = [3]u8;
const bg: Rgb = .{ 0x24, 0x08, 0x44 };
const light: Rgb = .{ 0xE8, 0xE0, 0xFF };
const title_color: Rgb = .{ 0xF8, 0xF5, 0xFF };
const dark: Rgb = .{ 0x2A, 0x2A, 0x2E };
const lavender: Rgb = .{ 0xAC, 0x70, 0xFF };
const pale_violet: Rgb = .{ 0xC6, 0x8A, 0xFF };
const teal: Rgb = .{ 0x52, 0xFF, 0xBD };
const fuchsia: Rgb = .{ 0xFF, 0x4A, 0xD9 };

const Module = enum { network, bluetooth, temperature, cpu, battery, clock, power, title };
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
menu_texture: ?Texture = null,
menu_dirty: bool = true,
menu_hover: ?usize = null,
close_timer: Loop.Timer = undefined,
fonts: Fonts,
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

pub fn create(gpa: std.mem.Allocator, loop: *Loop, client: *Client, gfx: *const Context, environ: *const std.process.Environ.Map, pointer_focus: ?*PointerFocus, actions: Actions) !*Bar {
    const bar = try gpa.create(Bar);
    errdefer gpa.destroy(bar);

    var fonts = try Fonts.init("Symbols Nerd Font");
    errdefer fonts.deinit();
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
    });
    errdefer pass.deinit(gfx);

    bar.* = .{ .gpa = gpa, .loop = loop, .client = client, .gfx = gfx, .environ = environ, .actions = actions, .pointer_focus = pointer_focus, .fonts = fonts, .sampler = sampler, .pass = pass };
    try bar.timer.init(loop, onTick);
    try bar.blink_timer.init(loop, onBlink);
    try bar.close_timer.init(loop, onCloseTimer);
    bar.refresh();
    bar.timer.arm(std.time.ns_per_s, std.time.ns_per_s);
    bar.connectEvents() catch |err| std.log.warn("bar: no hyprland events: {t}", .{err});
    if (pointer_focus) |pf| pf.addTapListener(.{ .ctx = bar, .pressed = onPress, .released = onRelease, .moved = onMoved });
    if (client.outputs.items.len > 0) bar.open(client.outputs.items[0]);
    return bar;
}

pub fn destroy(bar: *Bar) void {
    bar.closeMenu();
    bar.close_timer.deinit(bar.loop);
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
        .height = height,
        .exclusive_zone = height,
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

const Canvas = struct {
    width: u32,
    height: u32,
    scale: f32,
    pixels: []u8,

    fn fill(canvas: Canvas, x0: f32, w: f32, color: Rgb) void {
        canvas.fillRect(x0, 0, w, @as(f32, @floatFromInt(canvas.height)) / canvas.scale + 1, color);
    }

    fn edge(canvas: Canvas, v: f32, limit: u32) u32 {
        return @intFromFloat(std.math.clamp(@round(v * canvas.scale), 0, @as(f32, @floatFromInt(limit))));
    }

    fn fillRect(canvas: Canvas, x0: f32, y0: f32, w: f32, h: f32, color: Rgb) void {
        const a = canvas.edge(x0, canvas.width);
        const b = canvas.edge(x0 + w, canvas.width);
        for (canvas.edge(y0, canvas.height)..canvas.edge(y0 + h, canvas.height)) |y| {
            var x = a;
            while (x < b) : (x += 1) canvas.pixels[(y * canvas.width + x) * 4 ..][0..4].* = .{ color[0], color[1], color[2], 255 };
        }
    }
};

fn measure(bar: *Bar, text: []const u8, scale: f32) !f32 {
    return try bar.fonts.measure(bar.gpa, text) / scale;
}

fn drawText(bar: *Bar, canvas: Canvas, x: f32, text: []const u8, color: Rgb) !void {
    try bar.drawTextRow(canvas, x, 0, @as(f32, @floatFromInt(canvas.height)) / canvas.scale, text, color);
}

fn drawTextRow(bar: *Bar, canvas: Canvas, x: f32, top: f32, row: f32, text: []const u8, color: Rgb) !void {
    const row_px: u32 = @intFromFloat(@round(row * canvas.scale));
    const top_px: u32 = @intFromFloat(@round(top * canvas.scale));
    const px_width = try bar.fonts.measure(bar.gpa, text);
    const w: u32 = @as(u32, @intFromFloat(@ceil(px_width))) + 8;
    const mask = try bar.gpa.alloc(u8, w * row_px);
    defer bar.gpa.free(mask);
    @memset(mask, 0);
    const baseline = @round((@as(f32, @floatFromInt(row_px)) - bar.fonts.lineHeight()) / 2 + bar.fonts.ascender());
    try bar.fonts.draw(bar.gpa, .{ .width = w, .height = row_px, .pixels = mask }, 4, baseline, text);
    const origin: i64 = @as(i64, @intFromFloat(@round(x * canvas.scale))) - 4;
    for (0..row_px) |y| for (0..w) |col| {
        const a: u32 = mask[y * w + col];
        const dx = origin + @as(i64, @intCast(col));
        if (a == 0 or dx < 0 or dx >= canvas.width or top_px + y >= canvas.height) continue;
        const dst = canvas.pixels[((top_px + y) * canvas.width + @as(usize, @intCast(dx))) * 4 ..][0..3];
        for (dst, color) |*d, s| d.* = @intCast((@as(u32, s) * a + @as(u32, d.*) * (255 - a) + 127) / 255);
    };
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
    canvas.fill(0, logical_width + 1, bg);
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
        if (pill.color) |color| canvas.fill(right, w, color);
        try bar.drawText(canvas, right + (w - text_w) / 2, pill.text, pill.text_color);
        bar.hits[@intFromEnum(pill.module)] = .{ right, right + w };
        right -= spacing;
    }

    var left: f32 = margin;
    const stubs = [_]Pill{
        .{ .module = .network, .text = "\u{f05a9}", .color = lavender },
        .{ .module = .bluetooth, .text = "\u{f294}", .color = lavender },
    };
    for (stubs) |pill| {
        const text_w = try bar.measure(pill.text, scale);
        const w = @ceil(text_w) + pill.pad * 2;
        if (pill.color) |color| canvas.fill(left, w, color);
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
                try bar.drawTextRow(canvas, 7, top, h, item.label, if (hovered) dark else light);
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
    const on_button = if (bar.surface) |s| if (pf.pointerOn(s.wl_surface)) |pos| bar.moduleAt(pos[0]) == .power else false else false;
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
    const is_menu = bar.menu == surface;
    const texture = if (is_menu) &bar.menu_texture else &bar.texture;
    const dirty = if (is_menu) &bar.menu_dirty else &bar.dirty;
    const stale = if (texture.*) |t| t.width != extent.width or t.height != extent.height else true;
    if (dirty.* or stale) {
        const result = if (is_menu)
            bar.renderMenu(extent.width, extent.height, info.scale)
        else
            bar.render(extent.width, extent.height, @floatFromInt(info.logical_width), info.scale);
        if (result) {
            dirty.* = false;
        } else |err| std.log.err("bar render failed: {t}", .{err});
    }
    surface.setOpaqueRect(.{ 0, 0, @intCast(info.logical_width), @intCast(info.logical_height) });

    Swapchain.beginRendering(info.frame, .{ 0, 0, 0, 1 });
    if (texture.*) |tex| {
        const w: f32 = @floatFromInt(extent.width);
        const h: f32 = @floatFromInt(extent.height);
        const push: Push = .{ .rect = .{ 0, 0, w, h }, .target = .{ w, h }, .params = .{ info.color.outScale(), 1, 0, 0 } };
        bar.pass.bind(info.frame.cmd, extent.width, extent.height, &.{tex.view}, std.mem.asBytes(&push));
        info.frame.cmd.draw(6, 1, 0, 0);
    }
    info.frame.cmd.endRendering();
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
    if (s.wl_surface != surface or pos[1] < 0 or pos[1] >= height) return;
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
        .network => bar.spawn("ghostty --command=impala"),
        .bluetooth => bar.spawn("ghostty --command=bluetuith"),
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
