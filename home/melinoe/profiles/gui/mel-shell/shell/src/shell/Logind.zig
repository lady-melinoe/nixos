const std = @import("std");
const c = @import("c");
const Bus = @import("../dbus/Bus.zig");

const linux = std.os.linux;
const Logind = @This();

const dest = "org.freedesktop.login1";
const manager_path = "/org/freedesktop/login1";
const manager_iface = "org.freedesktop.login1.Manager";
const session_iface = "org.freedesktop.login1.Session";

pub const Listener = struct {
    ctx: *anyopaque,
    lock: *const fn (ctx: *anyopaque) void,
    prepare_for_sleep: *const fn (ctx: *anyopaque) void,
    resumed: *const fn (ctx: *anyopaque) void,
};

gpa: std.mem.Allocator,
bus: *Bus,
listener: Listener,
session_path: [:0]u8,
lock_slot: ?*c.sd_bus_slot = null,
sleep_slot: ?*c.sd_bus_slot = null,
inhibit_fd: i32 = -1,
locked_hint: bool = false,

pub fn create(gpa: std.mem.Allocator, bus: *Bus, listener: Listener) !*Logind {
    const self = try gpa.create(Logind);
    errdefer gpa.destroy(self);
    const path = try findSession(gpa, bus);
    errdefer gpa.free(path);
    self.* = .{ .gpa = gpa, .bus = bus, .listener = listener, .session_path = path };
    std.log.info("logind session {s}", .{path});

    var rc = c.sd_bus_match_signal(bus.bus, &self.lock_slot, dest, path.ptr, session_iface, "Lock", onLock, self);
    if (rc < 0) return failed("match Lock", rc);
    rc = c.sd_bus_match_signal(bus.bus, &self.sleep_slot, dest, manager_path, manager_iface, "PrepareForSleep", onPrepareForSleep, self);
    if (rc < 0) return failed("match PrepareForSleep", rc);

    self.locked_hint = self.readLockedHint();
    self.takeInhibitor();
    return self;
}

pub fn destroy(self: *Logind) void {
    if (self.lock_slot) |s| _ = c.sd_bus_slot_unref(s);
    if (self.sleep_slot) |s| _ = c.sd_bus_slot_unref(s);
    self.releaseInhibitor();
    self.gpa.free(self.session_path);
    self.gpa.destroy(self);
}

fn failed(what: []const u8, rc: c_int) error{LogindFailed} {
    std.log.err("logind {s}: {s}", .{ what, c.strerror(-rc) });
    return error.LogindFailed;
}

fn findSession(gpa: std.mem.Allocator, bus: *Bus) ![:0]u8 {
    var session: [*c]u8 = null;
    var rc = c.sd_uid_get_display(c.getuid(), &session);
    if (rc < 0) {
        rc = c.sd_pid_get_session(0, &session);
        if (rc < 0) return failed("find display session", rc);
    }
    defer c.free(session);

    var err: c.sd_bus_error = std.mem.zeroes(c.sd_bus_error);
    defer c.sd_bus_error_free(&err);
    var reply: ?*c.sd_bus_message = null;
    rc = c.sd_bus_call_method(bus.bus, dest, manager_path, manager_iface, "GetSession", &err, &reply, "s", session);
    if (rc < 0) {
        std.log.err("logind GetSession: {s}", .{Bus.errorName(&err)});
        return error.LogindFailed;
    }
    defer _ = c.sd_bus_message_unref(reply);
    var path: [*c]const u8 = null;
    rc = c.sd_bus_message_read(reply, "o", &path);
    if (rc < 0) return failed("read session path", rc);
    return gpa.dupeSentinel(u8, std.mem.span(path), 0);
}

fn readLockedHint(self: *Logind) bool {
    var err: c.sd_bus_error = std.mem.zeroes(c.sd_bus_error);
    defer c.sd_bus_error_free(&err);
    var value: c_int = 0;
    const rc = c.sd_bus_get_property_trivial(self.bus.bus, dest, self.session_path.ptr, session_iface, "LockedHint", &err, 'b', &value);
    if (rc < 0) {
        std.log.warn("logind LockedHint: {s}", .{Bus.errorName(&err)});
        return false;
    }
    return value != 0;
}

pub fn setLockedHint(self: *Logind, locked: bool) void {
    if (self.locked_hint == locked) return;
    self.locked_hint = locked;
    const rc = c.sd_bus_call_method_async(self.bus.bus, null, dest, self.session_path.ptr, session_iface, "SetLockedHint", null, null, "b", @as(c_int, @intFromBool(locked)));
    if (rc < 0) std.log.warn("logind SetLockedHint: {s}", .{c.strerror(-rc)});
}

pub fn takeInhibitor(self: *Logind) void {
    if (self.inhibit_fd >= 0) return;
    var err: c.sd_bus_error = std.mem.zeroes(c.sd_bus_error);
    defer c.sd_bus_error_free(&err);
    var reply: ?*c.sd_bus_message = null;
    var rc = c.sd_bus_call_method(self.bus.bus, dest, manager_path, manager_iface, "Inhibit", &err, &reply, "ssss", "sleep", "mel-shell", "Lock the screen before sleep", "delay");
    if (rc < 0) {
        std.log.warn("logind Inhibit: {s}", .{Bus.errorName(&err)});
        return;
    }
    defer _ = c.sd_bus_message_unref(reply);
    var fd: c_int = -1;
    rc = c.sd_bus_message_read(reply, "h", &fd);
    if (rc < 0) {
        std.log.warn("logind Inhibit reply: {s}", .{c.strerror(-rc)});
        return;
    }
    self.inhibit_fd = c.fcntl(fd, c.F_DUPFD_CLOEXEC, @as(c_int, 3));
}

pub fn releaseInhibitor(self: *Logind) void {
    if (self.inhibit_fd < 0) return;
    _ = linux.close(self.inhibit_fd);
    self.inhibit_fd = -1;
}

fn onLock(_: ?*c.sd_bus_message, userdata: ?*anyopaque, _: [*c]c.sd_bus_error) callconv(.c) c_int {
    const self: *Logind = @ptrCast(@alignCast(userdata));
    self.listener.lock(self.listener.ctx);
    return 0;
}

fn onPrepareForSleep(m: ?*c.sd_bus_message, userdata: ?*anyopaque, _: [*c]c.sd_bus_error) callconv(.c) c_int {
    const self: *Logind = @ptrCast(@alignCast(userdata));
    var start: c_int = 0;
    if (c.sd_bus_message_read(m, "b", &start) < 0) return 0;
    if (start != 0) {
        self.listener.prepare_for_sleep(self.listener.ctx);
    } else {
        self.takeInhibitor();
        self.listener.resumed(self.listener.ctx);
    }
    return 0;
}
