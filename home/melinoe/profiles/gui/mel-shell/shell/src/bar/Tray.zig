const std = @import("std");
const c = @import("c");
const Bus = @import("../dbus/Bus.zig");
const Icons = @import("Icons.zig");

const Tray = @This();

const watcher_name = "org.kde.StatusNotifierWatcher";
const watcher_path = "/StatusNotifierWatcher";
const item_iface = "org.kde.StatusNotifierItem";
const menu_iface = "com.canonical.dbusmenu";
const default_path = "/StatusNotifierItem";
const max_items = 24;
const max_entries = 200;
const pixmap_target = 36;

const introspection =
    \\<!DOCTYPE node PUBLIC "-//freedesktop//DTD D-BUS Object Introspection 1.0//EN"
    \\ "http://www.freedesktop.org/standards/dbus/1.0/introspect.dtd">
    \\<node>
    \\  <interface name="org.kde.StatusNotifierWatcher">
    \\    <method name="RegisterStatusNotifierItem"><arg type="s" direction="in"/></method>
    \\    <method name="RegisterStatusNotifierHost"><arg type="s" direction="in"/></method>
    \\    <property name="RegisteredStatusNotifierItems" type="as" access="read"/>
    \\    <property name="IsStatusNotifierHostRegistered" type="b" access="read"/>
    \\    <property name="ProtocolVersion" type="i" access="read"/>
    \\    <signal name="StatusNotifierItemRegistered"><arg type="s"/></signal>
    \\    <signal name="StatusNotifierItemUnregistered"><arg type="s"/></signal>
    \\    <signal name="StatusNotifierHostRegistered"/>
    \\  </interface>
    \\  <interface name="org.freedesktop.DBus.Introspectable">
    \\    <method name="Introspect"><arg type="s" direction="out"/></method>
    \\  </interface>
    \\  <interface name="org.freedesktop.DBus.Properties">
    \\    <method name="Get"><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="v" direction="out"/></method>
    \\    <method name="GetAll"><arg type="s" direction="in"/><arg type="a{sv}" direction="out"/></method>
    \\  </interface>
    \\</node>
    \\
;

pub const Listener = struct {
    ctx: *anyopaque,
    changed: *const fn (ctx: *anyopaque) void,
    menu: *const fn (ctx: *anyopaque, serial: u32) void,
};

pub const Item = struct {
    tray: *Tray,
    serial: u32,
    service: [:0]u8,
    path: [:0]u8,
    match: ?*c.sd_bus_slot = null,
    pending: ?*c.sd_bus_slot = null,
    loaded: bool = false,
    attention: bool = false,
    item_is_menu: bool = false,
    menu_path: [:0]u8,
    title: []u8,
    tip_title: []u8,
    tip_body: []u8,
    icon_key: []u8,
    icon: ?Icons.Image = null,

    pub fn visible(item: *const Item) bool {
        return item.loaded;
    }

    fn destroy(item: *Item) void {
        const gpa = item.tray.gpa;
        if (item.match) |s| _ = c.sd_bus_slot_unref(s);
        if (item.pending) |s| _ = c.sd_bus_slot_unref(s);
        if (item.icon) |i| i.deinit(gpa);
        inline for (.{ "service", "path", "menu_path", "title", "tip_title", "tip_body", "icon_key" }) |name| gpa.free(@field(item, name));
        gpa.destroy(item);
    }
};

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

gpa: std.mem.Allocator,
bus: *Bus,
environ: *const std.process.Environ.Map,
listener: ?Listener = null,
object: ?*c.sd_bus_slot = null,
owners: ?*c.sd_bus_slot = null,
items: std.ArrayList(*Item) = .empty,
serial: u32 = 0,

menu_serial: ?u32 = null,
menu_match: ?*c.sd_bus_slot = null,
menu_pending: ?*c.sd_bus_slot = null,
entries: std.ArrayList(Entry) = .empty,
expanded: std.ArrayList(i32) = .empty,

pub fn create(gpa: std.mem.Allocator, bus: *Bus, environ: *const std.process.Environ.Map) !*Tray {
    const tray = try gpa.create(Tray);
    errdefer gpa.destroy(tray);
    tray.* = .{ .gpa = gpa, .bus = bus, .environ = environ };
    if (c.sd_bus_add_object(bus.bus, &tray.object, watcher_path, onWatcher, tray) < 0) return error.TrayFailed;
    errdefer _ = c.sd_bus_slot_unref(tray.object);
    if (c.sd_bus_match_signal(bus.bus, &tray.owners, "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "NameOwnerChanged", onOwnerChanged, tray) < 0) return error.TrayFailed;
    errdefer _ = c.sd_bus_slot_unref(tray.owners);
    if (c.sd_bus_request_name(bus.bus, watcher_name, 0) < 0) return error.WatcherTaken;
    _ = c.sd_bus_emit_signal(bus.bus, watcher_path, watcher_name, "StatusNotifierHostRegistered", null);
    return tray;
}

pub fn destroy(tray: *Tray) void {
    tray.closeMenu();
    for (tray.items.items) |item| item.destroy();
    tray.items.deinit(tray.gpa);
    tray.entries.deinit(tray.gpa);
    tray.expanded.deinit(tray.gpa);
    _ = c.sd_bus_release_name(tray.bus.bus, watcher_name);
    if (tray.owners) |s| _ = c.sd_bus_slot_unref(s);
    if (tray.object) |s| _ = c.sd_bus_slot_unref(s);
    tray.gpa.destroy(tray);
}

pub fn find(tray: *Tray, serial: u32) ?*Item {
    for (tray.items.items) |item| if (item.serial == serial) return item;
    return null;
}

fn notify(tray: *Tray) void {
    if (tray.listener) |l| l.changed(l.ctx);
}

fn register(tray: *Tray, sender: []const u8, argument: []const u8) !void {
    const path = if (argument.len > 0 and argument[0] == '/') argument else default_path;
    for (tray.items.items) |item| {
        if (std.mem.eql(u8, item.service, sender) and std.mem.eql(u8, item.path, path)) return tray.refresh(item);
    }
    if (tray.items.items.len >= max_items) return error.TooManyItems;
    const gpa = tray.gpa;
    const item = try gpa.create(Item);
    tray.serial += 1;
    item.* = .{
        .tray = tray,
        .serial = tray.serial,
        .service = try gpa.dupeSentinel(u8, sender, 0),
        .path = try gpa.dupeSentinel(u8, path, 0),
        .menu_path = try gpa.dupeSentinel(u8, "", 0),
        .title = try gpa.dupe(u8, ""),
        .tip_title = try gpa.dupe(u8, ""),
        .tip_body = try gpa.dupe(u8, ""),
        .icon_key = try gpa.dupe(u8, ""),
    };
    errdefer item.destroy();
    try tray.items.append(gpa, item);
    _ = c.sd_bus_match_signal(tray.bus.bus, &item.match, item.service.ptr, item.path.ptr, item_iface, null, onItemSignal, item);
    tray.refresh(item);

    var buf: [512]u8 = undefined;
    const id = std.fmt.bufPrintSentinel(&buf, "{s}{s}", .{ item.service, item.path }, 0) catch return;
    _ = c.sd_bus_emit_signal(tray.bus.bus, watcher_path, watcher_name, "StatusNotifierItemRegistered", "s", id.ptr);
}

fn remove(tray: *Tray, index: usize) void {
    const item = tray.items.orderedRemove(index);
    var buf: [512]u8 = undefined;
    if (std.fmt.bufPrintSentinel(&buf, "{s}{s}", .{ item.service, item.path }, 0)) |id| {
        _ = c.sd_bus_emit_signal(tray.bus.bus, watcher_path, watcher_name, "StatusNotifierItemUnregistered", "s", id.ptr);
    } else |_| {}
    if (tray.menu_serial == item.serial) tray.closeMenu();
    item.destroy();
}

fn refresh(tray: *Tray, item: *Item) void {
    if (item.pending) |s| _ = c.sd_bus_slot_unref(s);
    item.pending = null;
    _ = c.sd_bus_call_method_async(tray.bus.bus, &item.pending, item.service.ptr, item.path.ptr, "org.freedesktop.DBus.Properties", "GetAll", onProperties, item, "s", item_iface);
}

fn readString(m: *c.sd_bus_message, kind: u8) []const u8 {
    var s: [*c]const u8 = null;
    if (c.sd_bus_message_read_basic(m, kind, @ptrCast(&s)) <= 0) return "";
    return std.mem.span(s);
}

fn enter(m: *c.sd_bus_message, kind: u8, contents: [*c]const u8) bool {
    return c.sd_bus_message_enter_container(m, kind, contents) > 0;
}

fn leave(m: *c.sd_bus_message) void {
    _ = c.sd_bus_message_exit_container(m);
}

fn readBool(m: *c.sd_bus_message) bool {
    var v: c_int = 0;
    _ = c.sd_bus_message_read_basic(m, 'b', &v);
    return v != 0;
}

fn readInt(m: *c.sd_bus_message) i32 {
    var v: i32 = 0;
    _ = c.sd_bus_message_read_basic(m, 'i', &v);
    return v;
}

const Pixmap = struct { width: u32 = 0, height: u32 = 0, data: []const u8 = "" };

fn better(next: u32, best: u32) bool {
    if (best == 0) return true;
    if (next >= pixmap_target) return best < pixmap_target or next < best;
    return next > best;
}

fn readPixmaps(m: *c.sd_bus_message) Pixmap {
    var best: Pixmap = .{};
    if (!enter(m, 'a', "(iiay)")) return best;
    while (enter(m, 'r', "iiay")) {
        const width = readInt(m);
        const height = readInt(m);
        var data: ?*const anyopaque = null;
        var len: usize = 0;
        if (c.sd_bus_message_read_array(m, 'y', &data, &len) >= 0 and width > 0 and height > 0 and data != null) {
            if (better(@intCast(width), best.width)) best = .{ .width = @intCast(width), .height = @intCast(height), .data = @as([*]const u8, @ptrCast(data.?))[0..len] };
        }
        leave(m);
    }
    leave(m);
    return best;
}

const Properties = struct {
    title: []const u8 = "",
    status: []const u8 = "",
    icon_name: []const u8 = "",
    attention_name: []const u8 = "",
    theme_path: []const u8 = "",
    menu: []const u8 = "",
    tip_title: []const u8 = "",
    tip_body: []const u8 = "",
    item_is_menu: bool = false,
    pixmap: Pixmap = .{},
    attention_pixmap: Pixmap = .{},
};

fn readItemProperty(m: *c.sd_bus_message, key: []const u8, p: *Properties) void {
    var kind: u8 = 0;
    var contents: [*c]const u8 = null;
    if (c.sd_bus_message_peek_type(m, &kind, &contents) <= 0) return;
    const signature = std.mem.span(contents);
    if (!enter(m, 'v', contents)) return;
    defer leave(m);
    const eql = std.mem.eql;
    if (eql(u8, signature, "s") or eql(u8, signature, "o")) {
        const v = readString(m, signature[0]);
        if (eql(u8, key, "Title")) p.title = v;
        if (eql(u8, key, "Status")) p.status = v;
        if (eql(u8, key, "IconName")) p.icon_name = v;
        if (eql(u8, key, "AttentionIconName")) p.attention_name = v;
        if (eql(u8, key, "IconThemePath")) p.theme_path = v;
        if (eql(u8, key, "Menu")) p.menu = v;
    } else if (eql(u8, signature, "b")) {
        const v = readBool(m);
        if (eql(u8, key, "ItemIsMenu")) p.item_is_menu = v;
    } else if (eql(u8, signature, "a(iiay)") and eql(u8, key, "IconPixmap")) {
        p.pixmap = readPixmaps(m);
    } else if (eql(u8, signature, "a(iiay)") and eql(u8, key, "AttentionIconPixmap")) {
        p.attention_pixmap = readPixmaps(m);
    } else if (eql(u8, signature, "(sa(iiay)ss)") and eql(u8, key, "ToolTip")) {
        if (!enter(m, 'r', "sa(iiay)ss")) return;
        defer leave(m);
        _ = readString(m, 's');
        _ = readPixmaps(m);
        p.tip_title = readString(m, 's');
        p.tip_body = readString(m, 's');
    } else _ = c.sd_bus_message_skip(m, contents);
}

fn replace(gpa: std.mem.Allocator, slot: *[]u8, value: []const u8) void {
    const next = gpa.dupe(u8, value) catch return;
    gpa.free(slot.*);
    slot.* = next;
}

fn onProperties(message: ?*c.sd_bus_message, userdata: ?*anyopaque, _: [*c]c.sd_bus_error) callconv(.c) c_int {
    const item: *Item = @ptrCast(@alignCast(userdata));
    const tray = item.tray;
    const m = message orelse return 0;
    if (c.sd_bus_message_is_method_error(m, null) > 0) {
        std.log.warn("tray: {s} did not return its properties", .{item.service});
        return 0;
    }
    var p: Properties = .{};
    if (!enter(m, 'a', "{sv}")) return 0;
    while (enter(m, 'e', "sv")) {
        const key = readString(m, 's');
        readItemProperty(m, key, &p);
        leave(m);
    }
    leave(m);

    const gpa = tray.gpa;
    item.loaded = true;
    item.attention = std.mem.eql(u8, p.status, "NeedsAttention");
    item.item_is_menu = p.item_is_menu;
    replace(gpa, &item.title, p.title);
    replace(gpa, &item.tip_title, p.tip_title);
    replace(gpa, &item.tip_body, p.tip_body);
    if (gpa.dupeSentinel(u8, p.menu, 0)) |next| {
        gpa.free(item.menu_path);
        item.menu_path = next;
    } else |_| {}
    tray.loadIcon(item, &p);
    tray.notify();
    return 0;
}

fn loadIcon(tray: *Tray, item: *Item, p: *const Properties) void {
    const name = if (item.attention and p.attention_name.len > 0) p.attention_name else p.icon_name;
    const pixmap = if (item.attention and p.attention_pixmap.width > 0) p.attention_pixmap else p.pixmap;
    var key_buf: [1100]u8 = undefined;
    const key = std.fmt.bufPrint(&key_buf, "{s}\n{s}", .{ p.theme_path, name }) catch "";
    if (name.len > 0) {
        if (item.icon != null and std.mem.eql(u8, key, item.icon_key)) return;
        if (Icons.load(tray.gpa, tray.environ, name, p.theme_path)) |image| {
            if (item.icon) |old| old.deinit(tray.gpa);
            item.icon = image;
            replace(tray.gpa, &item.icon_key, key);
            return;
        }
    }
    if (item.icon) |old| old.deinit(tray.gpa);
    item.icon = Icons.fromPixmap(tray.gpa, pixmap.width, pixmap.height, pixmap.data) catch null;
    replace(tray.gpa, &item.icon_key, "");
    if (item.icon == null) std.log.warn("tray: no icon for {s} ({s})", .{ item.title, name });
}

fn onItemSignal(_: ?*c.sd_bus_message, userdata: ?*anyopaque, _: [*c]c.sd_bus_error) callconv(.c) c_int {
    const item: *Item = @ptrCast(@alignCast(userdata));
    item.tray.refresh(item);
    return 0;
}

fn onOwnerChanged(message: ?*c.sd_bus_message, userdata: ?*anyopaque, _: [*c]c.sd_bus_error) callconv(.c) c_int {
    const tray: *Tray = @ptrCast(@alignCast(userdata));
    var name: [*c]const u8 = null;
    var old: [*c]const u8 = null;
    var new: [*c]const u8 = null;
    if (c.sd_bus_message_read(message, "sss", &name, &old, &new) < 0 or new[0] != 0) return 0;
    var i: usize = tray.items.items.len;
    var changed = false;
    while (i > 0) {
        i -= 1;
        if (!std.mem.eql(u8, tray.items.items[i].service, std.mem.span(name))) continue;
        tray.remove(i);
        changed = true;
    }
    if (changed) tray.notify();
    return 0;
}

fn appendIds(tray: *Tray, reply: *c.sd_bus_message) c_int {
    var rc = c.sd_bus_message_open_container(reply, 'a', "s");
    if (rc < 0) return rc;
    for (tray.items.items) |item| {
        var buf: [512]u8 = undefined;
        const id = std.fmt.bufPrintSentinel(&buf, "{s}{s}", .{ item.service, item.path }, 0) catch continue;
        rc = c.sd_bus_message_append(reply, "s", id.ptr);
        if (rc < 0) return rc;
    }
    return c.sd_bus_message_close_container(reply);
}

fn appendProperty(tray: *Tray, reply: *c.sd_bus_message, property: []const u8) bool {
    if (std.mem.eql(u8, property, "RegisteredStatusNotifierItems")) {
        _ = c.sd_bus_message_open_container(reply, 'v', "as");
        _ = tray.appendIds(reply);
        _ = c.sd_bus_message_close_container(reply);
    } else if (std.mem.eql(u8, property, "IsStatusNotifierHostRegistered")) {
        _ = c.sd_bus_message_append(reply, "v", "b", @as(c_int, 1));
    } else if (std.mem.eql(u8, property, "ProtocolVersion")) {
        _ = c.sd_bus_message_append(reply, "v", "i", @as(c_int, 0));
    } else return false;
    return true;
}

fn onWatcher(message: ?*c.sd_bus_message, userdata: ?*anyopaque, _: [*c]c.sd_bus_error) callconv(.c) c_int {
    const tray: *Tray = @ptrCast(@alignCast(userdata));
    const m = message orelse return 0;
    if (c.sd_bus_message_is_method_call(m, watcher_name, "RegisterStatusNotifierItem") > 0) {
        const argument = readString(m, 's');
        const sender = c.sd_bus_message_get_sender(m) orelse return 0;
        const rc = c.sd_bus_reply_method_return(m, null);
        tray.register(std.mem.span(sender), argument) catch |err| std.log.warn("tray: could not add item: {t}", .{err});
        return rc;
    }
    if (c.sd_bus_message_is_method_call(m, watcher_name, "RegisterStatusNotifierHost") > 0) {
        return c.sd_bus_reply_method_return(m, null);
    }
    if (c.sd_bus_message_is_method_call(m, "org.freedesktop.DBus.Introspectable", "Introspect") > 0) {
        return c.sd_bus_reply_method_return(m, "s", introspection.ptr);
    }
    const get = c.sd_bus_message_is_method_call(m, "org.freedesktop.DBus.Properties", "Get") > 0;
    const all = c.sd_bus_message_is_method_call(m, "org.freedesktop.DBus.Properties", "GetAll") > 0;
    if (!get and !all) return 0;
    _ = readString(m, 's');
    const property = if (get) readString(m, 's') else "";
    var reply: ?*c.sd_bus_message = null;
    if (c.sd_bus_message_new_method_return(m, &reply) < 0) return 0;
    const out = reply.?;
    defer _ = c.sd_bus_message_unref(out);
    if (get) {
        if (!tray.appendProperty(out, property)) return c.sd_bus_reply_method_errorf(m, "org.freedesktop.DBus.Error.UnknownProperty", "no such property");
    } else {
        _ = c.sd_bus_message_open_container(out, 'a', "{sv}");
        for ([_][:0]const u8{ "RegisteredStatusNotifierItems", "IsStatusNotifierHostRegistered", "ProtocolVersion" }) |name| {
            _ = c.sd_bus_message_open_container(out, 'e', "sv");
            _ = c.sd_bus_message_append(out, "s", name.ptr);
            _ = tray.appendProperty(out, name);
            _ = c.sd_bus_message_close_container(out);
        }
        _ = c.sd_bus_message_close_container(out);
    }
    return c.sd_bus_send(null, out, null);
}

fn call(tray: *Tray, item: *Item, method: [*:0]const u8, x: i32, y: i32) void {
    _ = c.sd_bus_call_method_async(tray.bus.bus, null, item.service.ptr, item.path.ptr, item_iface, method, ignore, null, "ii", x, y);
}

fn ignore(_: ?*c.sd_bus_message, _: ?*anyopaque, _: [*c]c.sd_bus_error) callconv(.c) c_int {
    return 0;
}

pub fn activate(tray: *Tray, item: *Item, x: i32, y: i32) void {
    tray.call(item, "Activate", x, y);
}

pub fn secondaryActivate(tray: *Tray, item: *Item, x: i32, y: i32) void {
    tray.call(item, "SecondaryActivate", x, y);
}

pub fn contextMenu(tray: *Tray, item: *Item, x: i32, y: i32) void {
    tray.call(item, "ContextMenu", x, y);
}

pub fn scroll(tray: *Tray, item: *Item, delta: i32) void {
    _ = c.sd_bus_call_method_async(tray.bus.bus, null, item.service.ptr, item.path.ptr, item_iface, "Scroll", ignore, null, "is", delta, "vertical");
}

pub fn openMenu(tray: *Tray, item: *Item) void {
    tray.closeMenu();
    tray.menu_serial = item.serial;
    _ = c.sd_bus_match_signal(tray.bus.bus, &tray.menu_match, item.service.ptr, item.menu_path.ptr, menu_iface, "LayoutUpdated", onLayoutUpdated, tray);
    tray.aboutToShow(item, 0);
    tray.fetchLayout(item);
}

pub fn closeMenu(tray: *Tray) void {
    tray.menu_serial = null;
    if (tray.menu_match) |s| _ = c.sd_bus_slot_unref(s);
    if (tray.menu_pending) |s| _ = c.sd_bus_slot_unref(s);
    tray.menu_match = null;
    tray.menu_pending = null;
    tray.clearEntries();
    tray.expanded.clearRetainingCapacity();
}

fn clearEntries(tray: *Tray) void {
    for (tray.entries.items) |entry| tray.gpa.free(entry.label);
    tray.entries.clearRetainingCapacity();
}

fn aboutToShow(tray: *Tray, item: *Item, id: i32) void {
    _ = c.sd_bus_call_method_async(tray.bus.bus, null, item.service.ptr, item.menu_path.ptr, menu_iface, "AboutToShow", ignore, null, "i", id);
}

fn fetchLayout(tray: *Tray, item: *Item) void {
    if (tray.menu_pending) |s| _ = c.sd_bus_slot_unref(s);
    tray.menu_pending = null;
    _ = c.sd_bus_call_method_async(tray.bus.bus, &tray.menu_pending, item.service.ptr, item.menu_path.ptr, menu_iface, "GetLayout", onLayout, tray, "iias", @as(c_int, 0), @as(c_int, -1), @as(c_int, 0));
}

fn onLayoutUpdated(_: ?*c.sd_bus_message, userdata: ?*anyopaque, _: [*c]c.sd_bus_error) callconv(.c) c_int {
    const tray: *Tray = @ptrCast(@alignCast(userdata));
    const serial = tray.menu_serial orelse return 0;
    if (tray.find(serial)) |item| tray.fetchLayout(item);
    return 0;
}

pub fn toggleSubmenu(tray: *Tray, id: i32) void {
    const serial = tray.menu_serial orelse return;
    const item = tray.find(serial) orelse return;
    const target = for (tray.entries.items) |e| {
        if (e.id == id) break e;
    } else return;
    var keep: usize = 0;
    for (tray.expanded.items) |open| {
        for (tray.entries.items) |e| if (e.id == open and e.depth < target.depth) {
            tray.expanded.items[keep] = open;
            keep += 1;
        };
    }
    tray.expanded.shrinkRetainingCapacity(keep);
    if (!target.expanded) {
        tray.expanded.append(tray.gpa, id) catch return;
        tray.aboutToShow(item, id);
    }
    for (tray.entries.items) |*e| e.expanded = std.mem.indexOfScalar(i32, tray.expanded.items, e.id) != null;
    tray.fetchLayout(item);
}

pub fn click(tray: *Tray, id: i32) void {
    const serial = tray.menu_serial orelse return;
    const item = tray.find(serial) orelse return;
    const now: u32 = @truncate(@as(u64, @intCast(c.time(null))));
    _ = c.sd_bus_call_method_async(tray.bus.bus, null, item.service.ptr, item.menu_path.ptr, menu_iface, "Event", ignore, null, "isvu", id, "clicked", "i", @as(c_int, 0), now);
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

fn readNode(tray: *Tray, m: *c.sd_bus_message, depth: u8, shown: bool) void {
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
    const expanded = std.mem.indexOfScalar(i32, tray.expanded.items, id) != null;
    if (!root and shown and node.visible and tray.entries.items.len < max_entries) {
        const label = mnemonics(tray.gpa, node.label) catch return;
        tray.entries.append(tray.gpa, .{
            .id = id,
            .depth = depth - 1,
            .label = label,
            .enabled = node.enabled,
            .separator = std.mem.eql(u8, node.kind, "separator"),
            .submenu = submenu,
            .expanded = expanded,
            .toggle = if (node.toggle_type.len == 0) .none else if (node.toggle_state == 1) .on else .off,
        }) catch return tray.gpa.free(label);
    }
    const descend = root or (shown and node.visible and submenu and expanded);
    if (!enter(m, 'a', "v")) return;
    defer leave(m);
    while (enter(m, 'v', "(ia{sv}av)")) {
        if (depth < 6) tray.readNode(m, depth + 1, descend) else _ = c.sd_bus_message_skip(m, "(ia{sv}av)");
        leave(m);
    }
}

fn onLayout(message: ?*c.sd_bus_message, userdata: ?*anyopaque, _: [*c]c.sd_bus_error) callconv(.c) c_int {
    const tray: *Tray = @ptrCast(@alignCast(userdata));
    const m = message orelse return 0;
    const serial = tray.menu_serial orelse return 0;
    if (c.sd_bus_message_is_method_error(m, null) > 0) {
        std.log.warn("tray: menu could not be read", .{});
        return 0;
    }
    var revision: u32 = 0;
    if (c.sd_bus_message_read_basic(m, 'u', &revision) <= 0) return 0;
    tray.clearEntries();
    tray.readNode(m, 0, true);
    if (tray.listener) |l| l.menu(l.ctx, serial);
    return 0;
}
