const std = @import("std");
const c = @import("c");
const Bus = @import("../dbus/Bus.zig");

const Radio = @This();

pub const Network = struct {
    known: bool = false,
    connected: bool = false,
    name: [64]u8 = @splat(0),
    name_len: usize = 0,
    signal: u32 = 0,
};

pub const Bluetooth = struct {
    known: bool = false,
    powered: bool = false,
    adapter: Device = .{},
    devices: [6]Device = @splat(.{}),
    device_count: usize = 0,
};

pub const Device = struct {
    name: [64]u8 = @splat(0),
    name_len: usize = 0,
    address: [17]u8 = @splat(0),
    address_len: usize = 0,
    battery: ?u8 = null,

    fn from(object: Object) Device {
        var device: Device = .{ .battery = object.battery };
        copy(&device.name, &device.name_len, object.name);
        copy(&device.address, &device.address_len, object.address);
        return device;
    }
};

const Object = struct {
    path: []const u8 = "",
    connected: bool = false,
    powered: ?bool = null,
    name: []const u8 = "",
    address: []const u8 = "",
    station_network: []const u8 = "",
    station_state: []const u8 = "",
    is_station: bool = false,
    is_device: bool = false,
    battery: ?u8 = null,
};

fn copy(dst: []u8, len: *usize, src: []const u8) void {
    var end = @min(src.len, dst.len);
    while (end > 0 and end < src.len and src[end] & 0xC0 == 0x80) end -= 1;
    @memcpy(dst[0..end], src[0..end]);
    len.* = end;
}

fn str(m: *c.sd_bus_message, kind: u8) []const u8 {
    var s: [*c]const u8 = null;
    if (c.sd_bus_message_read_basic(m, kind, @ptrCast(&s)) <= 0) return "";
    return std.mem.span(s);
}

fn enter(m: *c.sd_bus_message, kind: u8, contents: [*:0]const u8) bool {
    return c.sd_bus_message_enter_container(m, kind, contents) > 0;
}

fn leave(m: *c.sd_bus_message) void {
    _ = c.sd_bus_message_exit_container(m);
}

fn readProperty(m: *c.sd_bus_message, iface: []const u8, key: []const u8, object: *Object) void {
    var kind: u8 = 0;
    var contents: [*c]const u8 = null;
    if (c.sd_bus_message_peek_type(m, &kind, &contents) <= 0) return;
    const signature = std.mem.span(contents);
    const eql = std.mem.eql;
    const station = eql(u8, iface, "net.connman.iwd.Station");
    const wanted = eql(u8, key, "Connected") or eql(u8, key, "Powered") or eql(u8, key, "Name") or
        eql(u8, key, "Alias") or eql(u8, key, "State") or eql(u8, key, "ConnectedNetwork") or eql(u8, key, "Percentage") or eql(u8, key, "Address");
    if (!wanted or signature.len != 1 or !enter(m, 'v', contents)) {
        _ = c.sd_bus_message_skip(m, "v");
        return;
    }
    defer leave(m);
    switch (signature[0]) {
        'b' => {
            var v: c_int = 0;
            _ = c.sd_bus_message_read_basic(m, 'b', &v);
            if (eql(u8, key, "Connected") and eql(u8, iface, "org.bluez.Device1")) object.connected = v != 0;
            if (eql(u8, key, "Powered") and eql(u8, iface, "org.bluez.Adapter1")) object.powered = v != 0;
        },
        's', 'o' => {
            const v = str(m, signature[0]);
            if (eql(u8, key, "Alias") or (eql(u8, key, "Name") and eql(u8, iface, "net.connman.iwd.Network"))) object.name = v;
            if (eql(u8, key, "Address")) object.address = v;
            if (station and eql(u8, key, "State")) object.station_state = v;
            if (station and eql(u8, key, "ConnectedNetwork")) object.station_network = v;
        },
        'y' => {
            var v: u8 = 0;
            _ = c.sd_bus_message_read_basic(m, 'y', &v);
            if (eql(u8, key, "Percentage")) object.battery = v;
        },
        else => _ = c.sd_bus_message_skip(m, contents),
    }
}

fn readObject(m: *c.sd_bus_message) ?Object {
    if (!enter(m, 'e', "oa{sa{sv}}")) return null;
    defer leave(m);
    var object: Object = .{ .path = str(m, 'o') };
    if (!enter(m, 'a', "{sa{sv}}")) return object;
    defer leave(m);
    while (enter(m, 'e', "sa{sv}")) {
        defer leave(m);
        const iface = str(m, 's');
        if (std.mem.eql(u8, iface, "net.connman.iwd.Station")) object.is_station = true;
        if (std.mem.eql(u8, iface, "org.bluez.Device1")) object.is_device = true;
        if (!enter(m, 'a', "{sv}")) continue;
        defer leave(m);
        while (enter(m, 'e', "sv")) {
            defer leave(m);
            const key = str(m, 's');
            readProperty(m, iface, key, &object);
        }
    }
    return object;
}

fn managed(bus: *Bus, service: [*:0]const u8) ?*c.sd_bus_message {
    var err: c.sd_bus_error = std.mem.zeroes(c.sd_bus_error);
    defer c.sd_bus_error_free(&err);
    var reply: ?*c.sd_bus_message = null;
    const rc = c.sd_bus_call_method(bus.bus, service, "/", "org.freedesktop.DBus.ObjectManager", "GetManagedObjects", &err, &reply, null);
    if (rc < 0) return null;
    return reply;
}

pub fn readBluetooth(bus: *Bus) Bluetooth {
    var out: Bluetooth = .{};
    const m = managed(bus, "org.bluez") orelse return out;
    defer _ = c.sd_bus_message_unref(m);
    if (!enter(m, 'a', "{oa{sa{sv}}}")) return out;
    while (readObject(m)) |object| {
        if (object.powered) |p| {
            out.known = true;
            out.powered = out.powered or p;
            if (out.adapter.address_len == 0) out.adapter = .from(object);
        }
        if (object.is_device and object.connected and out.device_count < out.devices.len) {
            out.devices[out.device_count] = .from(object);
            out.device_count += 1;
        }
    }
    return out;
}

pub fn readNetwork(bus: *Bus) Network {
    var out: Network = .{};
    const m = managed(bus, "net.connman.iwd") orelse return out;
    defer _ = c.sd_bus_message_unref(m);
    out.known = true;
    var station: [128]u8 = undefined;
    var network: [160]u8 = undefined;
    var station_len: usize = 0;
    var network_len: usize = 0;
    if (!enter(m, 'a', "{oa{sa{sv}}}")) return out;
    while (readObject(m)) |object| {
        if (object.is_station and std.mem.eql(u8, object.station_state, "connected") and object.station_network.len < network.len and object.path.len < station.len) {
            out.connected = true;
            @memcpy(station[0..object.path.len], object.path);
            station_len = object.path.len;
            @memcpy(network[0..object.station_network.len], object.station_network);
            network_len = object.station_network.len;
        }
    }
    if (!out.connected) return out;
    if (c.sd_bus_message_rewind(m, 1) < 0 or !enter(m, 'a', "{oa{sa{sv}}}")) return out;
    while (readObject(m)) |object| {
        if (std.mem.eql(u8, object.path, network[0..network_len])) copy(&out.name, &out.name_len, object.name);
    }

    station[station_len] = 0;
    var err: c.sd_bus_error = std.mem.zeroes(c.sd_bus_error);
    defer c.sd_bus_error_free(&err);
    var reply: ?*c.sd_bus_message = null;
    if (c.sd_bus_call_method(bus.bus, "net.connman.iwd", &station, "net.connman.iwd.Station", "GetOrderedNetworks", &err, &reply, null) < 0) return out;
    const list = reply orelse return out;
    defer _ = c.sd_bus_message_unref(list);
    if (!enter(list, 'a', "(on)")) return out;
    while (enter(list, 'r', "on")) {
        defer leave(list);
        const path = str(list, 'o');
        var strength: i16 = 0;
        _ = c.sd_bus_message_read_basic(list, 'n', &strength);
        if (std.mem.eql(u8, path, network[0..network_len])) {
            out.signal = @intCast(std.math.clamp(2 * (@divTrunc(@as(i32, strength), 100) + 100), 0, 100));
        }
    }
    return out;
}
