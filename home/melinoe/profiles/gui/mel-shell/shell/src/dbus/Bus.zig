const std = @import("std");
const c = @import("c");
const Loop = @import("../Loop.zig");

const linux = std.os.linux;
const Bus = @This();

pub const Kind = enum { user, system };

gpa: std.mem.Allocator,
bus: *c.sd_bus,
loop: *Loop,
source: Loop.Source = undefined,
timer: Loop.Timer = undefined,

pub fn open(gpa: std.mem.Allocator, loop: *Loop, kind: Kind) !*Bus {
    var raw: ?*c.sd_bus = null;
    const rc = switch (kind) {
        .user => c.sd_bus_open_user(&raw),
        .system => c.sd_bus_open_system(&raw),
    };
    if (rc < 0) {
        std.log.err("sd_bus_open_{t}: {s}", .{ kind, c.strerror(-rc) });
        return error.BusOpenFailed;
    }
    const self = try gpa.create(Bus);
    errdefer gpa.destroy(self);
    self.* = .{ .gpa = gpa, .bus = raw.?, .loop = loop };
    errdefer _ = c.sd_bus_flush_close_unref(self.bus);
    self.source = .{ .ctx = self, .func = onReadable };
    try loop.add(c.sd_bus_get_fd(self.bus), Loop.readable, &self.source);
    try self.timer.init(loop, onTimer);
    loop.addHook(.{ .ctx = self, .before_wait = beforeWait, .after_wait = afterWait });
    return self;
}

pub fn close(self: *Bus) void {
    self.loop.remove(c.sd_bus_get_fd(self.bus));
    self.timer.deinit(self.loop);
    _ = c.sd_bus_flush_close_unref(self.bus);
    self.gpa.destroy(self);
}

pub fn dispatch(self: *Bus) void {
    while (true) {
        const rc = c.sd_bus_process(self.bus, null);
        if (rc < 0) {
            std.log.err("sd_bus_process: {s}", .{c.strerror(-rc)});
            break;
        }
        if (rc == 0) break;
    }
    _ = c.sd_bus_flush(self.bus);
    var usec: u64 = 0;
    if (c.sd_bus_get_timeout(self.bus, &usec) >= 0 and usec != std.math.maxInt(u64)) {
        var ts: linux.timespec = undefined;
        _ = linux.clock_gettime(.MONOTONIC, &ts);
        const now_us: u64 = @as(u64, @intCast(ts.sec)) * std.time.us_per_s + @as(u64, @intCast(ts.nsec)) / std.time.ns_per_us;
        const wait_us = if (usec > now_us) usec - now_us else 0;
        self.timer.arm(wait_us * std.time.ns_per_us, 0);
    } else self.timer.disarm();
}

fn beforeWait(ctx: *anyopaque) void {
    const self: *Bus = @ptrCast(@alignCast(ctx));
    self.dispatch();
}

fn afterWait(_: *anyopaque) void {}

fn onReadable(ctx: *anyopaque, _: u32) void {
    const self: *Bus = @ptrCast(@alignCast(ctx));
    self.dispatch();
}

fn onTimer(timer: *Loop.Timer) void {
    const self: *Bus = @fieldParentPtr("timer", timer);
    self.dispatch();
}

pub fn errorName(err: *const c.sd_bus_error) []const u8 {
    if (err.message) |m| return std.mem.span(m);
    if (err.name) |n| return std.mem.span(n);
    return "unknown error";
}
