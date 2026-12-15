const std = @import("std");
const c = @import("c");
const message = @import("../dbus/message.zig");
const Tray = @import("Tray.zig");

const Menu = @This();
const readString = message.readString;
const readBool = message.readBool;
const readInt = message.readInt;
const enter = message.enter;
const leave = message.leave;

const iface = "com.canonical.dbusmenu";
const max_entries = 200;

pub const Toggle = enum { none, off, on };

pub const Entry = struct {
    id: i32,
    depth: u8,
    label: []u8,
    enabled: bool = true,
    separator: bool = false,
    submenu: bool = false,
    expanded: bool = false,
    toggle: Toggle = .none,
};

serial: ?u32 = null,
match: ?*c.sd_bus_slot = null,
pending: ?*c.sd_bus_slot = null,
entries: std.ArrayList(Entry) = .empty,
expanded: std.ArrayList(i32) = .empty,

pub fn open(menu: *Menu, tray: *Tray, item: *Tray.Item) void {
    menu.close(tray);
    menu.serial = item.serial;
    _ = c.sd_bus_match_signal(tray.bus.bus, &menu.match, item.service.ptr, item.menu_path.ptr, iface, "LayoutUpdated", onLayoutUpdated, tray);
    aboutToShow(tray, item, 0);
    menu.fetchLayout(tray, item);
}

pub fn close(menu: *Menu, tray: *Tray) void {
    menu.serial = null;
    if (menu.match) |s| _ = c.sd_bus_slot_unref(s);
    if (menu.pending) |s| _ = c.sd_bus_slot_unref(s);
    menu.match = null;
    menu.pending = null;
    menu.clearEntries(tray.gpa);
    menu.expanded.clearRetainingCapacity();
}

pub fn deinit(menu: *Menu, tray: *Tray) void {
    menu.close(tray);
    menu.entries.deinit(tray.gpa);
    menu.expanded.deinit(tray.gpa);
}

fn clearEntries(menu: *Menu, gpa: std.mem.Allocator) void {
    for (menu.entries.items) |entry| gpa.free(entry.label);
    menu.entries.clearRetainingCapacity();
}

fn aboutToShow(tray: *Tray, item: *Tray.Item, id: i32) void {
    _ = c.sd_bus_call_method_async(tray.bus.bus, null, item.service.ptr, item.menu_path.ptr, iface, "AboutToShow", Tray.ignore, null, "i", id);
}

fn fetchLayout(menu: *Menu, tray: *Tray, item: *Tray.Item) void {
    if (menu.pending) |s| _ = c.sd_bus_slot_unref(s);
    menu.pending = null;
    _ = c.sd_bus_call_method_async(tray.bus.bus, &menu.pending, item.service.ptr, item.menu_path.ptr, iface, "GetLayout", onLayout, tray, "iias", @as(c_int, 0), @as(c_int, -1), @as(c_int, 0));
}

fn onLayoutUpdated(_: ?*c.sd_bus_message, userdata: ?*anyopaque, _: [*c]c.sd_bus_error) callconv(.c) c_int {
    const tray: *Tray = @ptrCast(@alignCast(userdata));
    const serial = tray.menu.serial orelse return 0;
    if (tray.find(serial)) |item| tray.menu.fetchLayout(tray, item);
    return 0;
}

pub fn toggleSubmenu(menu: *Menu, tray: *Tray, id: i32) void {
    const serial = menu.serial orelse return;
    const item = tray.find(serial) orelse return;
    const target = for (menu.entries.items) |e| {
        if (e.id == id) break e;
    } else return;
    var keep: usize = 0;
    for (menu.expanded.items) |parent| {
        for (menu.entries.items) |e| if (e.id == parent and e.depth < target.depth) {
            menu.expanded.items[keep] = parent;
            keep += 1;
        };
    }
    menu.expanded.shrinkRetainingCapacity(keep);
    if (!target.expanded) {
        menu.expanded.append(tray.gpa, id) catch return;
        aboutToShow(tray, item, id);
    }
    for (menu.entries.items) |*e| e.expanded = std.mem.indexOfScalar(i32, menu.expanded.items, e.id) != null;
    menu.fetchLayout(tray, item);
}

pub fn click(menu: *const Menu, tray: *Tray, id: i32) void {
    const serial = menu.serial orelse return;
    const item = tray.find(serial) orelse return;
    const now: u32 = @truncate(@as(u64, @intCast(c.time(null))));
    _ = c.sd_bus_call_method_async(tray.bus.bus, null, item.service.ptr, item.menu_path.ptr, iface, "Event", Tray.ignore, null, "isvu", id, "clicked", "i", @as(c_int, 0), now);
}

fn mnemonics(gpa: std.mem.Allocator, raw: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var i: usize = 0;
    while (i < raw.len) : (i += 1) {
        if (raw[i] == '_') {
            if (i + 1 < raw.len and raw[i + 1] == '_') i += 1 else continue;
        }
        try out.append(gpa, if (raw[i] == '\n') ' ' else raw[i]);
    }
    return out.toOwnedSlice(gpa);
}

const Node = struct {
    label: []const u8 = "",
    kind: []const u8 = "",
    toggle_type: []const u8 = "",
    children: []const u8 = "",
    toggle_state: i32 = 0,
    enabled: bool = true,
    visible: bool = true,
};

fn readEntryProperty(m: *c.sd_bus_message, key: []const u8, node: *Node) void {
    var kind: u8 = 0;
    var contents: [*c]const u8 = null;
    if (c.sd_bus_message_peek_type(m, &kind, &contents) <= 0) return;
    const signature = std.mem.span(contents);
    if (!enter(m, 'v', contents)) return;
    defer leave(m);
    const eql = std.mem.eql;
    if (eql(u8, signature, "s")) {
        const v = readString(m, 's');
        if (eql(u8, key, "label")) node.label = v;
        if (eql(u8, key, "type")) node.kind = v;
        if (eql(u8, key, "toggle-type")) node.toggle_type = v;
        if (eql(u8, key, "children-display")) node.children = v;
    } else if (eql(u8, signature, "b")) {
        const v = readBool(m);
        if (eql(u8, key, "enabled")) node.enabled = v;
        if (eql(u8, key, "visible")) node.visible = v;
    } else if (eql(u8, signature, "i")) {
        const v = readInt(m);
        if (eql(u8, key, "toggle-state")) node.toggle_state = v;
    } else _ = c.sd_bus_message_skip(m, contents);
}

fn readNode(menu: *Menu, gpa: std.mem.Allocator, m: *c.sd_bus_message, depth: u8, shown: bool) void {
    if (!enter(m, 'r', "ia{sv}av")) return;
    defer leave(m);
    const id = readInt(m);
    var node: Node = .{};
    if (enter(m, 'a', "{sv}")) {
        while (enter(m, 'e', "sv")) {
            const key = readString(m, 's');
            readEntryProperty(m, key, &node);
            leave(m);
        }
        leave(m);
    }
    const root = depth == 0;
    const submenu = std.mem.eql(u8, node.children, "submenu");
    const expanded = std.mem.indexOfScalar(i32, menu.expanded.items, id) != null;
    if (!root and shown and node.visible and menu.entries.items.len < max_entries) {
        const label = mnemonics(gpa, node.label) catch return;
        menu.entries.append(gpa, .{
            .id = id,
            .depth = depth - 1,
            .label = label,
            .enabled = node.enabled,
            .separator = std.mem.eql(u8, node.kind, "separator"),
            .submenu = submenu,
            .expanded = expanded,
            .toggle = if (node.toggle_type.len == 0) .none else if (node.toggle_state == 1) .on else .off,
        }) catch return gpa.free(label);
    }
    const descend = root or (shown and node.visible and submenu and expanded);
    if (!enter(m, 'a', "v")) return;
    defer leave(m);
    while (enter(m, 'v', "(ia{sv}av)")) {
        if (depth < 6) menu.readNode(gpa, m, depth + 1, descend) else _ = c.sd_bus_message_skip(m, "(ia{sv}av)");
        leave(m);
    }
}

fn onLayout(raw: ?*c.sd_bus_message, userdata: ?*anyopaque, _: [*c]c.sd_bus_error) callconv(.c) c_int {
    const tray: *Tray = @ptrCast(@alignCast(userdata));
    const m = raw orelse return 0;
    const menu = &tray.menu;
    const serial = menu.serial orelse return 0;
    if (c.sd_bus_message_is_method_error(m, null) > 0) {
        std.log.warn("tray: menu could not be read", .{});
        return 0;
    }
    var revision: u32 = 0;
    if (c.sd_bus_message_read_basic(m, 'u', &revision) <= 0) return 0;
    menu.clearEntries(tray.gpa);
    menu.readNode(tray.gpa, m, 0, true);
    if (tray.listener) |l| l.menu_ready(l.ctx, serial);
    return 0;
}
