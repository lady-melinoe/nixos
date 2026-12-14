const std = @import("std");
const c = @import("c");
const Bus = @import("../dbus/Bus.zig");

const Service = @This();

pub const name = "xyz.melinoe.MelShell";
pub const path = "/xyz/melinoe/MelShell";
pub const iface = "xyz.melinoe.MelShell";

const introspection =
    \\<!DOCTYPE node PUBLIC "-//freedesktop//DTD D-BUS Object Introspection 1.0//EN"
    \\ "http://www.freedesktop.org/standards/dbus/1.0/introspect.dtd">
    \\<node>
    \\  <interface name="xyz.melinoe.MelShell">
    \\    <method name="Lock"/>
    \\    <method name="LockImmediate"/>
    \\    <method name="ToggleKeyboard"/>
    \\    <property name="Locked" type="b" access="read"/>
    \\  </interface>
    \\  <interface name="org.freedesktop.DBus.Introspectable">
    \\    <method name="Introspect"><arg name="xml" type="s" direction="out"/></method>
    \\  </interface>
    \\  <interface name="org.freedesktop.DBus.Properties">
    \\    <method name="Get"><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="v" direction="out"/></method>
    \\  </interface>
    \\</node>
    \\
;

pub const Listener = struct {
    ctx: *anyopaque,
    lock: *const fn (ctx: *anyopaque, immediate: bool) void,
    locked: *const fn (ctx: *anyopaque) bool,
    keyboard: *const fn (ctx: *anyopaque) void,
};

gpa: std.mem.Allocator,
bus: *Bus,
listener: Listener,
slot: ?*c.sd_bus_slot = null,

pub fn create(gpa: std.mem.Allocator, bus: *Bus, listener: Listener) !*Service {
    const self = try gpa.create(Service);
    errdefer gpa.destroy(self);
    self.* = .{ .gpa = gpa, .bus = bus, .listener = listener };
    var rc = c.sd_bus_add_object(bus.bus, &self.slot, path, onMessage, self);
    if (rc < 0) {
        std.log.err("add object: {s}", .{c.strerror(-rc)});
        return error.ServiceFailed;
    }
    errdefer _ = c.sd_bus_slot_unref(self.slot);
    rc = c.sd_bus_request_name(bus.bus, name, 0);
    if (rc < 0) {
        if (rc == -@as(c_int, @intFromEnum(std.os.linux.E.EXIST))) {
            std.log.err("{s} is already owned: another mel-shell is running", .{name});
            return error.AlreadyRunning;
        }
        std.log.err("request name {s}: {s}", .{ name, c.strerror(-rc) });
        return error.ServiceFailed;
    }
    return self;
}

pub fn destroy(self: *Service) void {
    _ = c.sd_bus_release_name(self.bus.bus, name);
    if (self.slot) |s| _ = c.sd_bus_slot_unref(s);
    self.gpa.destroy(self);
}

fn onMessage(m: ?*c.sd_bus_message, userdata: ?*anyopaque, _: [*c]c.sd_bus_error) callconv(.c) c_int {
    const self: *Service = @ptrCast(@alignCast(userdata));
    if (c.sd_bus_message_is_method_call(m, iface, "Lock") > 0) {
        self.listener.lock(self.listener.ctx, false);
        return c.sd_bus_reply_method_return(m, null);
    }
    if (c.sd_bus_message_is_method_call(m, iface, "LockImmediate") > 0) {
        self.listener.lock(self.listener.ctx, true);
        return c.sd_bus_reply_method_return(m, null);
    }
    if (c.sd_bus_message_is_method_call(m, iface, "ToggleKeyboard") > 0) {
        self.listener.keyboard(self.listener.ctx);
        return c.sd_bus_reply_method_return(m, null);
    }
    if (c.sd_bus_message_is_method_call(m, "org.freedesktop.DBus.Introspectable", "Introspect") > 0) {
        return c.sd_bus_reply_method_return(m, "s", introspection.ptr);
    }
    if (c.sd_bus_message_is_method_call(m, "org.freedesktop.DBus.Properties", "Get") > 0) {
        var interface: [*c]const u8 = null;
        var property: [*c]const u8 = null;
        if (c.sd_bus_message_read(m, "ss", &interface, &property) < 0) return 0;
        if (std.mem.eql(u8, std.mem.span(property), "Locked")) {
            return c.sd_bus_reply_method_return(m, "v", "b", @as(c_int, @intFromBool(self.listener.locked(self.listener.ctx))));
        }
        return c.sd_bus_reply_method_errorf(m, "org.freedesktop.DBus.Error.UnknownProperty", "no property %s", property);
    }
    return 0;
}

pub fn call(method: [*:0]const u8) !void {
    var raw: ?*c.sd_bus = null;
    var rc = c.sd_bus_open_user(&raw);
    if (rc < 0) {
        std.log.err("open user bus: {s}", .{c.strerror(-rc)});
        return error.BusOpenFailed;
    }
    defer _ = c.sd_bus_flush_close_unref(raw);
    var err: c.sd_bus_error = std.mem.zeroes(c.sd_bus_error);
    defer c.sd_bus_error_free(&err);
    rc = c.sd_bus_call_method(raw, name, path, iface, method, &err, null, null);
    if (rc < 0) {
        std.log.err("{s}: {s}", .{ method, Bus.errorName(&err) });
        return error.CallFailed;
    }
}
