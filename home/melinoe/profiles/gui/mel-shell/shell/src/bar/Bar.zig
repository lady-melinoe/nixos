const std = @import("std");
const wayland = @import("wayland");
const Loop = @import("../Loop.zig");
const Client = @import("../wl/Client.zig");
const PointerFocus = @import("../wl/PointerFocus.zig");
const Surface = @import("../Surface.zig");
const Context = @import("../gfx/Context.zig");
const Swapchain = @import("../gfx/Swapchain.zig");
const Texture = @import("../gfx/Texture.zig");
const Canvas = @import("../gfx/Canvas.zig");
const CanvasQuad = @import("../gfx/CanvasQuad.zig");
const Fonts = @import("../text/Fonts.zig");
const hyprland = @import("../compositor/hyprland.zig");
const anim = @import("../anim.zig");
const sys = @import("../sys.zig");
const Bus = @import("../dbus/Bus.zig");
const Osk = @import("../osk/Osk.zig");
const View = @import("../osk/View.zig");
const Audio = @import("Audio.zig");
const Backlight = @import("Backlight.zig");
const Tray = @import("Tray.zig");
const Popup = @import("Popup.zig");
const Popups = @import("Popups.zig");
const Stats = @import("Stats.zig");
const ActiveWindow = @import("ActiveWindow.zig");
const Layout = @import("Layout.zig");
const panel = @import("panel.zig");

const wl = wayland.client.wl;
const Bar = @This();

const height = Layout.height;
const full_height = height + Osk.height;
const slide_ms = 220;
const scroll_per_step = 7.5;
const scroll_notch = 15;
const backlight_step = 2;
const hold_ms = 500;
const blink_ms = 500;
const caps_poll_ms = 250;
const right_button = 0x111;

pub const Actions = struct {
    ctx: *anyopaque,
    lock: *const fn (ctx: *anyopaque) void,
};

pub const Options = struct {
    gpa: std.mem.Allocator,
    loop: *Loop,
    client: *Client,
    gfx: *const Context,
    environ: *const std.process.Environ.Map,
    pointer_focus: ?*PointerFocus,
    osk: *Osk,
    actions: Actions,
    system_bus: ?*Bus,
    tray: ?*Tray,
};

gpa: std.mem.Allocator,
loop: *Loop,
client: *Client,
gfx: *const Context,
environ: *const std.process.Environ.Map,
actions: Actions,
pointer_focus: ?*PointerFocus,
tray: ?*Tray,
osk: *Osk,

fonts: Fonts,
key_fonts: Fonts,
quad: CanvasQuad,
surface: ?*Surface = null,
texture: ?Texture = null,
dirty: bool = true,
layout: Layout = .{},
slide: anim.Anim = .{},

stats: Stats,
window: ActiveWindow,
popups: Popups = .{},
audio: ?*Audio = null,
backlight: Backlight = .{},

show_time: bool = false,
show_ip: bool = false,
bt_index: usize = 0,
scroll: f64 = 0,
holding: ?u32 = null,
held: bool = false,
blinking: bool = false,
blink_on: bool = true,

tick_timer: Loop.Timer = undefined,
blink_timer: Loop.Timer = undefined,
hold_timer: Loop.Timer = undefined,
caps_timer: Loop.Timer = undefined,

pub fn create(options: Options) !*Bar {
    const gpa = options.gpa;
    const loop = options.loop;
    const gfx = options.gfx;
    const bar = try gpa.create(Bar);
    errdefer gpa.destroy(bar);

    var fonts = try Fonts.init("Symbols Nerd Font");
    errdefer fonts.deinit();
    var key_fonts = try Fonts.init("Sans");
    errdefer key_fonts.deinit();
    var quad = try CanvasQuad.init(gfx, Surface.format);
    errdefer quad.deinit(gfx);

    bar.* = .{
        .gpa = gpa,
        .loop = loop,
        .client = options.client,
        .gfx = gfx,
        .environ = options.environ,
        .actions = options.actions,
        .pointer_focus = options.pointer_focus,
        .tray = options.tray,
        .osk = options.osk,
        .fonts = fonts,
        .key_fonts = key_fonts,
        .quad = quad,
        .stats = .{ .bus = options.system_bus },
        .window = .{ .gpa = gpa, .loop = loop, .environ = options.environ, .listener = .{ .ctx = bar, .changed = onChanged, .focus_moved = onFocusMoved } },
    };
    try bar.tick_timer.init(loop, onTick);
    try bar.blink_timer.init(loop, onBlink);
    try bar.hold_timer.init(loop, onHoldTimer);
    try bar.caps_timer.init(loop, onCapsTimer);
    try bar.popups.init(loop);
    if (bar.tray) |t| t.listener = .{ .ctx = bar, .changed = onTrayChanged, .menu_ready = onTrayMenu };
    bar.backlight.init(loop, .{ .ctx = bar, .changed = onChanged });
    bar.audio = Audio.create(gpa, loop, .{ .ctx = bar, .changed = onChanged }) catch |err| blk: {
        std.log.warn("bar: no audio: {t}", .{err});
        break :blk null;
    };
    bar.refresh(bar.stats.refresh());
    bar.tick_timer.arm(std.time.ns_per_s, std.time.ns_per_s);
    bar.window.connect() catch |err| std.log.warn("bar: no hyprland events: {t}", .{err});
    if (bar.pointer_focus) |pf| pf.addTapListener(.{ .ctx = bar, .released = onRelease, .moved = onMoved, .down = onDown, .up = onUp, .alt = onAlt, .scroll = onScroll });
    if (bar.client.outputs.items.len > 0) bar.open(bar.client.outputs.items[0]);
    return bar;
}

pub fn destroy(bar: *Bar) void {
    bar.popups.deinit(bar.loop);
    if (bar.tray) |t| t.listener = null;
    bar.hold_timer.deinit(bar.loop);
    bar.caps_timer.deinit(bar.loop);
    bar.key_fonts.clearCache(bar.gpa);
    if (bar.audio) |a| a.destroy();
    bar.backlight.deinit();
    bar.key_fonts.deinit();
    if (bar.surface) |s| s.destroy();
    bar.window.disconnect();
    bar.tick_timer.deinit(bar.loop);
    bar.blink_timer.deinit(bar.loop);
    bar.gfx.device.deviceWaitIdle() catch {};
    if (bar.texture) |*t| t.destroy(bar.gfx);
    bar.quad.deinit(bar.gfx);
    bar.fonts.deinit();
    bar.gpa.destroy(bar);
}

pub fn delegate(bar: *Bar) Surface.Delegate {
    return .{ .ctx = bar, .draw = draw, .closed = closed };
}

fn open(bar: *Bar, output: *Client.Output) void {
    bar.surface = Surface.createLayer(bar.gpa, bar.client, bar.gfx, bar.loop, output, .{
        .layer = .top,
        .anchor = .{ .left = true, .right = true, .bottom = true },
        .height = full_height,
        .exclusive_zone = bar.zone(),
        .namespace = "bar",
    }, bar.delegate()) catch |err| {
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
    bar.popups.close();
    s.destroy();
    bar.surface = null;
    for (bar.client.outputs.items) |other| if (other != output) return bar.open(other);
}

fn closed(ctx: *anyopaque, surface: *Surface) void {
    const bar: *Bar = @ptrCast(@alignCast(ctx));
    if (bar.surface == surface) bar.surface = null;
    bar.popups.surfaceClosed(surface);
    surface.destroy();
}

fn zone(bar: *const Bar) i32 {
    return if (bar.osk.open) full_height else height;
}

fn applyZone(bar: *Bar) void {
    if (bar.surface) |s| if (s.layer_surface) |ls| ls.setExclusiveZone(bar.zone());
    bar.invalidate();
}

pub fn toggleKeyboard(bar: *Bar) void {
    bar.osk.open = !bar.osk.open;
    if (!bar.osk.open) bar.osk.reset();
    bar.watchCaps();
    bar.slide.to(sys.monotonicNs(), if (bar.osk.open) 1 else 0, slide_ms, .out_cubic);
    bar.applyZone();
}

pub fn syncKeyboard(bar: *Bar) void {
    bar.slide.set(if (bar.osk.open) 1 else 0);
    bar.watchCaps();
    bar.applyZone();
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

pub fn barX(bar: *const Bar, surface: *wl.Surface, pos: [2]f64) ?f64 {
    const s = bar.surface orelse return null;
    const y = pos[1] - bar.offset();
    if (s.wl_surface != surface or y < 0 or y >= height) return null;
    return pos[0];
}

fn invalidate(bar: *Bar) void {
    bar.dirty = true;
    if (bar.surface) |s| s.requestDraw();
}

fn onChanged(ctx: *anyopaque) void {
    const bar: *Bar = @ptrCast(@alignCast(ctx));
    bar.invalidate();
}

fn onFocusMoved(ctx: *anyopaque) void {
    const bar: *Bar = @ptrCast(@alignCast(ctx));
    bar.popups.closeMenus();
}

fn onTick(timer: *Loop.Timer) void {
    const bar: *Bar = @fieldParentPtr("tick_timer", timer);
    bar.refresh(bar.stats.tick());
}

fn refresh(bar: *Bar, changed: bool) void {
    bar.updateBlink();
    if (changed) bar.invalidate();
}

fn updateBlink(bar: *Bar) void {
    const critical = bar.stats.batteryCritical();
    if (critical == bar.blinking) return;
    bar.blinking = critical;
    bar.blink_on = true;
    if (critical) bar.blink_timer.arm(blink_ms * std.time.ns_per_ms, blink_ms * std.time.ns_per_ms) else bar.blink_timer.disarm();
}

fn onBlink(timer: *Loop.Timer) void {
    const bar: *Bar = @fieldParentPtr("blink_timer", timer);
    bar.blink_on = !bar.blink_on;
    bar.invalidate();
}

fn onTrayChanged(ctx: *anyopaque) void {
    const bar: *Bar = @ptrCast(@alignCast(ctx));
    bar.popups.trayChanged();
    bar.invalidate();
}

fn onTrayMenu(ctx: *anyopaque, serial: u32) void {
    const bar: *Bar = @ptrCast(@alignCast(ctx));
    bar.popups.trayMenuReady(serial);
}

fn onDown(ctx: *anyopaque, id: i32, surface: *wl.Surface, pos: [2]f64) void {
    const bar: *Bar = @ptrCast(@alignCast(ctx));
    bar.held = false;
    bar.popups.stopTooltip();
    if (bar.barX(surface, pos)) |x| {
        if (bar.layout.iconAt(x)) |icon| {
            bar.holding = icon.serial;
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
    const x = bar.barX(press.surface, press.now) orelse return;
    const icon = bar.layout.iconAt(x) orelse return;
    if (icon.serial != serial) return;
    bar.held = true;
    bar.popups.trayMenu(serial);
}

fn onMoved(ctx: *anyopaque) void {
    const bar: *Bar = @ptrCast(@alignCast(ctx));
    const pf = bar.pointer_focus orelse return;
    bar.popups.moved(pf);
}

fn onAlt(ctx: *anyopaque, surface: *wl.Surface, pos: [2]f64, button: u32) void {
    const bar: *Bar = @ptrCast(@alignCast(ctx));
    const x = bar.barX(surface, pos) orelse return;
    const icon = bar.layout.iconAt(x) orelse return;
    bar.popups.stopTooltip();
    if (button == right_button) return bar.popups.trayMenu(icon.serial);
    const tray = bar.tray orelse return;
    const item = tray.find(icon.serial) orelse return;
    tray.secondaryActivate(item, @intFromFloat(x), 0);
}

fn onScroll(ctx: *anyopaque, surface: *wl.Surface, pos: [2]f64, amount: f64) void {
    const bar: *Bar = @ptrCast(@alignCast(ctx));
    const x = bar.barX(surface, pos) orelse return;
    const module = bar.layout.moduleAt(x) orelse return;
    bar.popups.stopTooltip();
    bar.scroll += amount;
    switch (module) {
        .network, .bluetooth => bar.scrollNotch(module),
        else => bar.scrollSteps(module, x),
    }
}

fn scrollNotch(bar: *Bar, module: Layout.Module) void {
    if (@abs(bar.scroll) < scroll_notch) return;
    const forward = bar.scroll > 0;
    bar.scroll = 0;
    if (module == .network) {
        bar.show_ip = !bar.show_ip;
    } else {
        const count = bar.stats.bluetooth.device_count;
        if (count < 2) return;
        bar.bt_index = (bar.bt_index % count + (if (forward) 1 else count - 1)) % count;
    }
    bar.invalidate();
}

fn scrollSteps(bar: *Bar, module: Layout.Module, x: f64) void {
    const steps: i32 = @intFromFloat(std.math.clamp(@trunc(-bar.scroll / scroll_per_step), -20, 20));
    if (steps == 0) return;
    bar.scroll += @as(f64, @floatFromInt(steps)) * scroll_per_step;
    switch (module) {
        .tray => if (bar.tray) |tray| if (bar.layout.iconAt(x)) |icon| {
            if (tray.find(icon.serial)) |item| tray.scroll(item, steps * 120);
        },
        .audio => if (bar.audio) |a| {
            a.step(steps);
            bar.invalidate();
        },
        .backlight => bar.stepBacklight(steps),
        else => {},
    }
}

fn stepBacklight(bar: *Bar, steps: i32) void {
    const current = bar.backlight.percent orelse return;
    const next = std.math.clamp(@as(i32, @intCast(current)) + steps * backlight_step, 1, 100);
    var buf: [96]u8 = undefined;
    const command = std.fmt.bufPrint(&buf, "dispatch hl.dsp.exec_cmd([[brightnessctl set {d}%]])", .{next}) catch return;
    bar.dispatch(command);
    bar.backlight.percent = @intCast(next);
    bar.invalidate();
}

fn onRelease(ctx: *anyopaque, surface: *wl.Surface, start: [2]f64, pos: [2]f64) void {
    const bar: *Bar = @ptrCast(@alignCast(ctx));
    if (bar.held) {
        bar.held = false;
        return;
    }
    if (bar.popups.release(surface, start, pos)) return;
    const x = bar.barX(surface, pos) orelse return;
    const module = bar.layout.moduleAt(x) orelse return;
    if (bar.layout.moduleAt(start[0]) != module) return;
    if (module != .power and module != .tray) bar.popups.close();
    bar.clicked(module, x);
}

fn clicked(bar: *Bar, module: Layout.Module, x: f64) void {
    switch (module) {
        .tray => bar.clickTray(x),
        .clock => {
            bar.stats.show_date = !bar.stats.show_date;
            _ = bar.stats.readClock();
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
        .power => bar.popups.toggleMenu(),
    }
}

fn clickTray(bar: *Bar, x: f64) void {
    const tray = bar.tray orelse return;
    const icon = bar.layout.iconAt(x) orelse return;
    const item = tray.find(icon.serial) orelse return;
    if (item.item_is_menu and item.menu_path.len > 0) return bar.popups.trayMenu(icon.serial);
    bar.popups.close();
    tray.activate(item, @intFromFloat(x), 0);
}

pub fn spawn(bar: *Bar, comptime command: []const u8) void {
    bar.dispatch("dispatch hl.dsp.exec_cmd([[" ++ command ++ "]])");
}

pub fn dispatch(bar: *Bar, message: []const u8) void {
    const reply = hyprland.request(bar.gpa, bar.environ, message) catch |err| {
        std.log.warn("bar: could not run command: {t}", .{err});
        return;
    };
    defer bar.gpa.free(reply);
    if (!std.mem.startsWith(u8, reply, "ok")) std.log.warn("bar: hyprland: {s}", .{reply});
}

fn draw(ctx: *anyopaque, surface: *Surface, info: Surface.DrawInfo) void {
    const bar: *Bar = @ptrCast(@alignCast(ctx));
    const extent = info.frame.extent;
    if (bar.slide.active()) bar.slide.update(info.now_ns);
    const popup = bar.popups.forSurface(surface);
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
        const y = if (is_menu) 0 else @round(top * info.scale);
        bar.quad.draw(info.frame.cmd, tex, .{ extent.width, extent.height }, y, info.color.outScale());
    }
    info.frame.cmd.endRendering();
    surface.setAnimating(!is_menu and bar.slide.active());
}

fn render(bar: *Bar, width: u32, px_height: u32, logical_width: f32, scale: f32) !void {
    const pixels = try bar.gpa.alloc(u8, @as(usize, width) * px_height * 4);
    defer bar.gpa.free(pixels);
    const canvas: Canvas = .{ .width = width, .height = px_height, .scale = scale, .pixels = pixels };
    try panel.draw(bar, canvas, logical_width, scale);
    if (bar.expanded()) try View.draw(bar.gpa, canvas, &bar.key_fonts, bar.osk, height, logical_width);
    try CanvasQuad.upload(bar.gfx, &bar.texture, canvas);
}

fn renderPopup(bar: *Bar, popup: *Popup, width: u32, px_height: u32, scale: f32) !void {
    const pixels = try bar.gpa.alloc(u8, @as(usize, width) * px_height * 4);
    defer bar.gpa.free(pixels);
    @memset(pixels, 0);
    const canvas: Canvas = .{ .width = width, .height = px_height, .scale = scale, .pixels = pixels };
    try popup.render(bar.gpa, &bar.fonts, canvas);
    try CanvasQuad.upload(bar.gfx, &popup.texture, canvas);
}
