const std = @import("std");
const c = @import("c");

const linux = std.os.linux;

pub const Battery = struct {
    percent: u32,
    charging: bool,
    seconds: u64,

    pub fn icon(b: Battery) []const u8 {
        return if (b.charging) "\u{f0e7}" else if (b.percent > 90) "\u{f240}" else if (b.percent > 60) "\u{f241}" else if (b.percent > 30) "\u{f242}" else if (b.percent > 10) "\u{f243}" else "\u{f244}";
    }
};

pub fn monotonicNs() u64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) * std.time.ns_per_s + @as(u64, @intCast(ts.nsec));
}

pub fn readSmall(path: [:0]const u8, buf: []u8) ?[]const u8 {
    const rc = linux.open(path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return null;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    const n = linux.read(fd, buf.ptr, buf.len);
    if (linux.errno(n) != .SUCCESS) return null;
    return buf[0..n];
}

pub fn readNumber(path: [:0]const u8) ?u64 {
    var buf: [32]u8 = undefined;
    const data = readSmall(path, &buf) orelse return null;
    return std.fmt.parseInt(u64, std.mem.trim(u8, data, " \n"), 10) catch null;
}

fn batteryValue(comptime name: []const u8, comptime file: []const u8) ?u64 {
    return readNumber("/sys/class/power_supply/" ++ name ++ "/" ++ file);
}

pub fn battery() ?Battery {
    inline for (.{ "BAT0", "BAT1", "BAT2" }) |name| {
        if (batteryValue(name, "capacity")) |percent| {
            var buf: [32]u8 = undefined;
            const state = std.mem.trim(u8, readSmall("/sys/class/power_supply/" ++ name ++ "/status", &buf) orelse "", " \n");
            const charging = std.mem.eql(u8, state, "Charging") or std.mem.eql(u8, state, "Not charging");
            const now = batteryValue(name, "energy_now") orelse batteryValue(name, "charge_now") orelse 0;
            const full = batteryValue(name, "energy_full") orelse batteryValue(name, "charge_full") orelse 0;
            const rate = batteryValue(name, "power_now") orelse batteryValue(name, "current_now") orelse 0;
            const left = if (charging) full -| now else now;
            return .{
                .percent = @intCast(@min(percent, 100)),
                .charging = charging,
                .seconds = if (rate > 0) left * 3600 / rate else 0,
            };
        }
    }
    return null;
}

pub fn localTime() ?c.struct_tm {
    var tm: c.struct_tm = undefined;
    const now = c.time(null);
    if (c.localtime_r(&now, &tm) == null) return null;
    return tm;
}

pub fn clockText(tm: c.struct_tm, buf: []u8) ![]const u8 {
    return std.fmt.bufPrint(buf, "{d:0>2}:{d:0>2} {s}", .{ @as(u32, @intCast(@mod(tm.tm_hour + 11, 12) + 1)), @as(u32, @intCast(tm.tm_min)), if (tm.tm_hour < 12) "AM" else "PM" });
}

pub fn dateText(tm: c.struct_tm, buf: []u8) ![]const u8 {
    return std.fmt.bufPrint(buf, "{d}-{d:0>2}-{d:0>2}", .{ @as(u32, @intCast(tm.tm_year + 1900)), @as(u32, @intCast(tm.tm_mon + 1)), @as(u32, @intCast(tm.tm_mday)) });
}
