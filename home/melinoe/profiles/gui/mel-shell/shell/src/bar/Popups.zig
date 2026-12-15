const std = @import("std");
const wayland = @import("wayland");
const Loop = @import("../Loop.zig");
const PointerFocus = @import("../wl/PointerFocus.zig");
const Surface = @import("../Surface.zig");
const Bar = @import("Bar.zig");
const Popup = @import("Popup.zig");
const tooltip = @import("tooltip.zig");

const wl = wayland.client.wl;
const Popups = @This();

const menu_width = 100;
const tray_menu_width = 140;
const max_height = 700;
const tip_delay_ms = 500;
const close_delay_ms = 250;

const Target = union(enum) { network, bluetooth, tray: u32 };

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
    return .{ .label = label, .id = @backingInt(action) };
}

current: ?Popup = null,
pending_menu: ?u32 = null,
tip_target: ?Target = null,
tip_timer: Loop.Timer = undefined,
close_timer: Loop.Timer = undefined,

fn host(popups: *Popups) *Bar {
    return @alignCast(@fieldParentPtr("popups", popups));
}

pub fn init(popups: *Popups, loop: *Loop) !void {
    try popups.close_timer.init(loop, onCloseTimer);
    try popups.tip_timer.init(loop, onTipTimer);
}

pub fn deinit(popups: *Popups, loop: *Loop) void {
    popups.close();
    popups.tip_timer.deinit(loop);
    popups.close_timer.deinit(loop);
}

pub fn forSurface(popups: *Popups, surface: *const Surface) ?*Popup {
    if (popups.current) |*popup| if (popup.surface == surface) return popup;
    return null;
}

pub fn surfaceClosed(popups: *Popups, surface: *Surface) void {
    const popup = popups.forSurface(surface) orelse return;
    popup.surface = null;
    popups.close();
}

pub fn close(popups: *Popups) void {
    const bar = popups.host();
    popups.close_timer.disarm();
    popups.pending_menu = null;
    var popup = popups.current orelse return;
    popups.current = null;
    bar.gfx.device.deviceWaitIdle() catch {};
    if (popup.surface) |s| s.destroy();
    if (popup.texture) |*t| t.destroy(bar.gfx);
    popup.arena.deinit();
    if (popup.kind == .tray) if (bar.tray) |t| t.menu.close(t);
}

pub fn closeMenus(popups: *Popups) void {
    if (popups.current) |p| if (p.kind != .tooltip) popups.close();
}

pub fn toggleMenu(popups: *Popups) void {
    const open_already = if (popups.current) |p| p.kind == .power else false;
    popups.close();
    if (!open_already) popups.open(.power);
}

pub fn trayMenu(popups: *Popups, serial: u32) void {
    const bar = popups.host();
    const tray = bar.tray orelse return;
    const item = tray.find(serial) orelse return;
    const same = if (popups.current) |p| p.kind == .tray and p.kind.tray == serial else false;
    popups.close();
    if (same) return;
    if (item.menu_path.len == 0) {
        const icon = bar.layout.iconFor(serial) orelse return;
        return tray.contextMenu(item, @intFromFloat(icon.x0), 0);
    }
    popups.pending_menu = serial;
    tray.menu.open(tray, item);
}

pub fn trayMenuReady(popups: *Popups, serial: u32) void {
    if (popups.current) |p| if (p.kind == .tray and p.kind.tray == serial) return popups.update();
    if (popups.pending_menu != serial) return;
    popups.pending_menu = null;
    popups.open(.{ .tray = serial });
}

pub fn trayChanged(popups: *Popups) void {
    if (popups.current) |p| switch (p.kind) {
        .tray => |serial| if (popups.host().tray.?.find(serial) == null) popups.close(),
        else => {},
    };
}

fn anchor(popups: *Popups, kind: Popup.Kind) ?f32 {
    const layout = &popups.host().layout;
    switch (kind) {
        .power => return null,
        .tray => |serial| if (layout.iconFor(serial)) |icon| return icon.centre(),
        .tooltip => if (popups.tip_target) |target| switch (target) {
            .tray => |serial| return popups.anchor(.{ .tray = serial }),
            .network => return layout.centre(.network),
            .bluetooth => return layout.centre(.bluetooth),
        },
    }
    return null;
}

fn buildRows(popups: *Popups, popup: *Popup) !void {
    const bar = popups.host();
    _ = popup.arena.reset(.retain_capacity);
    popup.rows = &.{};
    popup.hover = null;
    const arena = popup.arena.allocator();
    var rows: std.ArrayList(Popup.Row) = .empty;
    switch (popup.kind) {
        .power => return {
            popup.rows = &power_rows;
        },
        .tray => try menuRows(arena, &rows, bar),
        .tooltip => switch (popups.tip_target orelse return) {
            .network => try tooltip.network(arena, &rows, &bar.stats.network),
            .bluetooth => try tooltip.bluetooth(arena, &rows, &bar.stats.bluetooth),
            .tray => |serial| if (bar.tray.?.find(serial)) |item| {
                const title = if (item.tip_title.len > 0) item.tip_title else item.title;
                try tooltip.text(arena, &rows, title);
                try tooltip.text(arena, &rows, item.tip_body);
            },
        },
    }
    popup.rows = rows.items;
}

fn menuRows(arena: std.mem.Allocator, rows: *std.ArrayList(Popup.Row), bar: *Bar) !void {
    const entries = bar.tray.?.menu.entries.items;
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
}

fn place(popups: *Popups, popup: *Popup) void {
    const bar = popups.host();
    const s = bar.surface orelse return;
    const scale = @as(f32, @floatFromInt(s.scale120)) / 120;
    popup.layout(bar.gpa, &bar.fonts, scale, switch (popup.kind) {
        .power => menu_width,
        .tray => tray_menu_width,
        .tooltip => 0,
    });
    popup.height = @min(popup.height, max_height);
    const room: f32 = @floatFromInt(s.logical_width -| popup.width);
    const left = if (popups.anchor(popup.kind)) |centre| centre - @as(f32, @floatFromInt(popup.width)) / 2 else room;
    popup.left = @intFromFloat(@round(std.math.clamp(left, 0, room)));
}

fn open(popups: *Popups, kind: Popup.Kind) void {
    const bar = popups.host();
    popups.close();
    const s = bar.surface orelse return;
    popups.current = .{ .kind = kind, .arena = .init(bar.gpa) };
    const popup = &popups.current.?;
    popups.buildRows(popup) catch {};
    if (popup.rows.len == 0) return popups.close();
    popups.place(popup);
    popup.surface = Surface.createLayer(bar.gpa, bar.client, bar.gfx, bar.loop, s.output, .{
        .layer = if (kind == .tooltip) .overlay else .top,
        .anchor = .{ .left = true, .bottom = true },
        .width = popup.width,
        .height = popup.height,
        .margin = .{ 0, 0, 0, popup.left },
        .namespace = if (kind == .tooltip) "bar-tooltip" else "bar-menu",
    }, bar.delegate()) catch |err| {
        std.log.err("popup failed: {t}", .{err});
        return popups.close();
    };
}

fn update(popups: *Popups) void {
    const popup = if (popups.current) |*p| p else return;
    const before = .{ popup.width, popup.height, popup.left };
    popups.buildRows(popup) catch {};
    if (popup.rows.len == 0) return popups.close();
    popups.place(popup);
    popup.dirty = true;
    const surface = popup.surface orelse return;
    if (std.meta.eql(before, .{ popup.width, popup.height, popup.left })) return surface.requestDraw();
    const ls = surface.layer_surface orelse return;
    ls.setSize(popup.width, popup.height);
    ls.setMargin(0, 0, 0, popup.left);
    surface.wl_surface.commit();
    surface.requestDraw();
}

pub fn release(popups: *Popups, surface: *wl.Surface, start: [2]f64, pos: [2]f64) bool {
    const popup = if (popups.current) |*p| p else return false;
    const menu = popup.surface orelse return false;
    if (menu.wl_surface != surface) return false;
    popups.activate(popup, start, pos);
    return true;
}

fn activate(popups: *Popups, popup: *const Popup, start: [2]f64, pos: [2]f64) void {
    if (popup.kind == .tooltip) return;
    const i = popup.rowAt(pos[1]) orelse return;
    if (popup.rowAt(start[1]) != i or pos[0] < 0 or pos[0] >= @as(f64, @floatFromInt(popup.width))) return;
    const row = popup.rows[i];
    if (popup.kind == .power) return popups.run(@fromBackingInt(@intCast(row.id)));
    const tray = popups.host().tray orelse return;
    if (row.mark == .opened or row.mark == .closed) return tray.menu.toggleSubmenu(tray, row.id);
    tray.menu.click(tray, row.id);
    popups.close();
}

fn run(popups: *Popups, action: Action) void {
    const bar = popups.host();
    popups.close();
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

fn onCloseTimer(timer: *Loop.Timer) void {
    const popups: *Popups = @fieldParentPtr("close_timer", timer);
    popups.close();
}

fn onTipTimer(timer: *Loop.Timer) void {
    const popups: *Popups = @fieldParentPtr("tip_timer", timer);
    if (popups.current == null and popups.tip_target != null) popups.open(.tooltip);
}

pub fn stopTooltip(popups: *Popups) void {
    popups.tip_timer.disarm();
    if (popups.current) |p| if (p.kind == .tooltip) popups.close();
}

fn hoverTarget(popups: *Popups, pf: *const PointerFocus) ?Target {
    const bar = popups.host();
    const s = bar.surface orelse return null;
    const pos = pf.pointerOn(s.wl_surface) orelse return null;
    const x = bar.barX(s.wl_surface, pos) orelse return null;
    return switch (bar.layout.moduleAt(x) orelse return null) {
        .network => .network,
        .bluetooth => .bluetooth,
        .tray => if (bar.layout.iconAt(x)) |icon| .{ .tray = icon.serial } else null,
        else => null,
    };
}

fn overButton(popups: *Popups, pf: *const PointerFocus, kind: Popup.Kind) bool {
    const bar = popups.host();
    const s = bar.surface orelse return false;
    const pos = pf.pointerOn(s.wl_surface) orelse return false;
    const x = bar.barX(s.wl_surface, pos) orelse return false;
    return switch (kind) {
        .power => bar.layout.moduleAt(x) == .power,
        .tray => |serial| if (bar.layout.iconAt(x)) |icon| icon.serial == serial else false,
        .tooltip => false,
    };
}

pub fn moved(popups: *Popups, pf: *const PointerFocus) void {
    const target = popups.hoverTarget(pf);
    if (!std.meta.eql(target, popups.tip_target)) {
        popups.stopTooltip();
        popups.tip_target = target;
        if (target != null) popups.tip_timer.arm(tip_delay_ms * std.time.ns_per_ms, 0);
    }
    const popup = if (popups.current) |*p| p else return;
    if (popup.kind == .tooltip) return;
    const surface = popup.surface orelse return;
    const on_menu = pf.pointerOn(surface.wl_surface);
    const on_button = popups.overButton(pf, popup.kind);
    const hovered = if (on_menu) |pos| popup.rowAt(pos[1]) else null;
    if (hovered != popup.hover) {
        popup.hover = hovered;
        popup.dirty = true;
        surface.requestDraw();
    }
    if (on_menu != null or on_button) popups.close_timer.disarm() else popups.close_timer.arm(close_delay_ms * std.time.ns_per_ms, 0);
}
