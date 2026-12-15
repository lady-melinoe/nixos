const std = @import("std");
const c = @import("c");
const Popup = @import("Popup.zig");
const Radio = @import("Radio.zig");
const utf8 = @import("../text/utf8.zig");

const linux = std.os.linux;
const Rows = std.ArrayList(Popup.Row);

const Addresses = struct {
    list: [*c]c.struct_ifaddrs,
    next: [*c]c.struct_ifaddrs,

    const Entry = struct {
        name: []const u8,
        addr: [*c]c.struct_sockaddr,
    };

    fn open() ?Addresses {
        var list: [*c]c.struct_ifaddrs = null;
        if (c.getifaddrs(&list) != 0) return null;
        return .{ .list = list, .next = list };
    }

    fn close(it: *Addresses) void {
        c.freeifaddrs(it.list);
    }

    fn rewind(it: *Addresses) void {
        it.next = it.list;
    }

    fn entry(it: *Addresses) ?Entry {
        const current = it.next;
        if (current == null) return null;
        it.next = current.*.ifa_next;
        return .{ .name = std.mem.span(current.*.ifa_name), .addr = current.*.ifa_addr };
    }
};

fn isWireless(name: []const u8) bool {
    var path: [128]u8 = undefined;
    const wireless = std.fmt.bufPrintSentinel(&path, "/sys/class/net/{s}/wireless", .{name}, 0) catch return false;
    return c.access(wireless.ptr, c.F_OK) == 0;
}

fn hostText(addr: [*c]c.struct_sockaddr, buf: []u8) ?[]const u8 {
    const len: u32 = if (addr.*.sa_family == linux.AF.INET) 16 else 28;
    if (c.getnameinfo(addr, len, buf.ptr, @intCast(buf.len), null, 0, c.NI_NUMERICHOST) != 0) return null;
    return std.mem.sliceTo(buf, 0);
}

pub fn primaryIp(buf: []u8) ?[]const u8 {
    var addresses = Addresses.open() orelse return null;
    defer addresses.close();
    while (addresses.entry()) |e| {
        if (e.addr == null or e.addr.*.sa_family != linux.AF.INET) continue;
        if (!isWireless(e.name)) continue;
        return hostText(e.addr, buf) orelse continue;
    }
    return null;
}

pub fn text(arena: std.mem.Allocator, rows: *Rows, markup: []const u8) !void {
    var plain: std.ArrayList(u8) = .empty;
    var tag = false;
    for (markup) |byte| {
        if (byte == '<') tag = true else if (byte == '>' and tag) tag = false else if (!tag) try plain.append(arena, byte);
    }
    var lines = std.mem.tokenizeScalar(u8, plain.items, '\n');
    while (lines.next()) |line| {
        if (rows.items.len >= 16) return;
        try rows.append(arena, .{ .kind = .text, .label = utf8.prefix(line, 200) });
    }
}

pub fn network(arena: std.mem.Allocator, rows: *Rows, net: *const Radio.Network) !void {
    var addresses = Addresses.open() orelse return text(arena, rows, "Network Status");
    defer addresses.close();
    var names: [8][]const u8 = undefined;
    var count: usize = 0;
    while (addresses.entry()) |e| {
        if (std.mem.eql(u8, e.name, "lo") or e.addr == null or count == names.len) continue;
        for (names[0..count]) |seen| {
            if (std.mem.eql(u8, seen, e.name)) break;
        } else {
            names[count] = e.name;
            count += 1;
        }
    }
    for (names[0..count]) |name| {
        var v4: std.ArrayList(u8) = .empty;
        var v6: std.ArrayList(u8) = .empty;
        addresses.rewind();
        while (addresses.entry()) |e| {
            if (e.addr == null or !std.mem.eql(u8, e.name, name)) continue;
            const family = e.addr.*.sa_family;
            if (family != linux.AF.INET and family != linux.AF.INET6) continue;
            var host: [64]u8 = undefined;
            const address = hostText(e.addr, &host) orelse continue;
            if (std.mem.startsWith(u8, address, "fe80") or std.mem.startsWith(u8, address, "169.254.")) continue;
            const out = if (family == linux.AF.INET) &v4 else &v6;
            if (out.items.len > 0) try out.appendSlice(arena, ", ");
            try out.appendSlice(arena, address);
        }
        if (v4.items.len == 0 and v6.items.len == 0) continue;
        const header = if (net.connected and isWireless(name))
            try std.fmt.allocPrint(arena, "{s}  {s} ({d}%)", .{ name, net.name[0..net.name_len], net.signal })
        else
            try arena.dupe(u8, name);
        try rows.append(arena, .{ .kind = .text, .label = header });
        for ([_][]const u8{ v4.items, v6.items }) |family| if (family.len > 0) {
            try rows.append(arena, .{ .kind = .text, .label = try std.fmt.allocPrint(arena, "    {s}", .{family}) });
        };
    }
    if (rows.items.len == 0) try text(arena, rows, "No addresses");
}

pub fn bluetooth(arena: std.mem.Allocator, rows: *Rows, bt: *const Radio.Bluetooth) !void {
    if (!bt.known or !bt.powered) return text(arena, rows, "Bluetooth: Powered Off");
    const adapter = &bt.adapter;
    const title = if (adapter.name_len > 0) adapter.name[0..adapter.name_len] else "Bluetooth Adapter";
    try text(arena, rows, try std.fmt.allocPrint(arena, "{s}  {s}", .{ title, adapter.address[0..adapter.address_len] }));
    for (bt.devices[0..bt.device_count]) |*device| {
        const line = if (device.battery) |pct|
            try std.fmt.allocPrint(arena, "   {s}  {s}  {d}%", .{ device.name[0..device.name_len], device.address[0..device.address_len], pct })
        else
            try std.fmt.allocPrint(arena, "   {s}  {s}", .{ device.name[0..device.name_len], device.address[0..device.address_len] });
        try text(arena, rows, line);
    }
}
