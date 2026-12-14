const std = @import("std");
const Loop = @import("../Loop.zig");
const Status = @import("../lock/Status.zig");

const linux = std.os.linux;
const Backlight = @This();

pub const Listener = struct {
    ctx: *anyopaque,
    changed: *const fn (ctx: *anyopaque) void,
};

loop: *Loop = undefined,
listener: Listener = undefined,
name: [64]u8 = undefined,
name_len: usize = 0,
percent: ?u32 = null,
fd: i32 = -1,
source: Loop.Source = undefined,

pub fn init(light: *Backlight, loop: *Loop, listener: Listener) void {
    light.* = .{ .loop = loop, .listener = listener };
    light.find();
    if (light.name_len == 0) return;
    light.read();
    const rc = linux.socket(linux.AF.NETLINK, linux.SOCK.DGRAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, linux.NETLINK.KOBJECT_UEVENT);
    if (linux.errno(rc) != .SUCCESS) return;
    const fd: i32 = @intCast(rc);
    var addr: linux.sockaddr.nl = .{ .pid = 0, .groups = 1 };
    light.source = .{ .ctx = light, .func = onEvent };
    if (linux.errno(linux.bind(fd, @ptrCast(&addr), @sizeOf(linux.sockaddr.nl))) == .SUCCESS) {
        if (loop.add(fd, Loop.readable, &light.source)) |_| {
            light.fd = fd;
            return;
        } else |_| {}
    }
    _ = linux.close(fd);
}

pub fn deinit(light: *Backlight) void {
    if (light.fd < 0) return;
    light.loop.remove(light.fd);
    _ = linux.close(light.fd);
}

fn find(light: *Backlight) void {
    const rc = linux.open("/sys/class/backlight", .{ .DIRECTORY = true, .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return;
    const dir: i32 = @intCast(rc);
    defer _ = linux.close(dir);
    var buf: [1024]u8 align(8) = undefined;
    const n = linux.getdents64(dir, &buf, buf.len);
    if (linux.errno(n) != .SUCCESS) return;
    var off: usize = 0;
    while (off < n) {
        const entry: *align(1) const linux.dirent64 = @ptrCast(&buf[off]);
        off += entry.reclen;
        const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&entry.name)), 0);
        if (name[0] == '.' or name.len > light.name.len) continue;
        @memcpy(light.name[0..name.len], name);
        light.name_len = name.len;
        return;
    }
}

fn value(light: *const Backlight, file: []const u8) ?u64 {
    var path: [160]u8 = undefined;
    const p = std.fmt.bufPrint(path[0 .. path.len - 1], "/sys/class/backlight/{s}/{s}", .{ light.name[0..light.name_len], file }) catch return null;
    path[p.len] = 0;
    var buf: [32]u8 = undefined;
    const data = Status.readSmall(path[0..p.len :0], &buf) orelse return null;
    return std.fmt.parseInt(u64, std.mem.trim(u8, data, " \n"), 10) catch null;
}

fn read(light: *Backlight) void {
    const now = light.value("brightness") orelse return;
    const max = light.value("max_brightness") orelse return;
    if (max == 0) return;
    light.percent = @intCast((now * 100 + max / 2) / max);
}

fn onEvent(ctx: *anyopaque, _: u32) void {
    const light: *Backlight = @ptrCast(@alignCast(ctx));
    var buf: [4096]u8 = undefined;
    var relevant = false;
    while (true) {
        const n = linux.read(light.fd, &buf, buf.len);
        if (linux.errno(n) != .SUCCESS or n == 0) break;
        if (std.mem.indexOf(u8, buf[0..n], "backlight") != null) relevant = true;
    }
    if (!relevant) return;
    const before = light.percent;
    light.read();
    if (light.percent != before) light.listener.changed(light.listener.ctx);
}
