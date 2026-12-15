const std = @import("std");
const sys = @import("../sys.zig");
const Bus = @import("../dbus/Bus.zig");
const Radio = @import("Radio.zig");

const Stats = @This();

bus: ?*Bus = null,
ticks: u64 = 0,
show_date: bool = false,
clock: [16]u8 = undefined,
clock_len: usize = 0,
battery: ?sys.Battery = null,
cpu_percent: u32 = 0,
cpu_idle: u64 = 0,
cpu_total: u64 = 0,
temperature: u32 = 0,
network: Radio.Network = .{},
bluetooth: Radio.Bluetooth = .{},

pub fn clockText(stats: *const Stats) []const u8 {
    return stats.clock[0..stats.clock_len];
}

pub fn batteryCritical(stats: *const Stats) bool {
    const b = stats.battery orelse return false;
    return b.percent <= 15 and !b.charging;
}

pub fn tick(stats: *Stats) bool {
    stats.ticks += 1;
    return stats.refresh();
}

pub fn refresh(stats: *Stats) bool {
    var changed = stats.readClock();
    if (stats.ticks % 2 == 0) changed = stats.readCpu() or changed;
    if (stats.ticks % 5 == 0) {
        changed = stats.readTemperature() or changed;
        changed = stats.readBattery() or changed;
    }
    if (stats.ticks % 3 == 0) changed = stats.readRadios() or changed;
    return changed;
}

pub fn readClock(stats: *Stats) bool {
    const tm = sys.localTime() orelse return false;
    var buf: [16]u8 = undefined;
    const text = (if (stats.show_date) sys.dateText(tm, &buf) else sys.clockText(tm, &buf)) catch return false;
    if (std.mem.eql(u8, text, stats.clockText())) return false;
    @memcpy(stats.clock[0..text.len], text);
    stats.clock_len = text.len;
    return true;
}

fn readCpu(stats: *Stats) bool {
    var buf: [256]u8 = undefined;
    const data = sys.readSmall("/proc/stat", &buf) orelse return false;
    var line = std.mem.tokenizeScalar(u8, data[0 .. std.mem.indexOfScalar(u8, data, '\n') orelse data.len], ' ');
    _ = line.next();
    var total: u64 = 0;
    var idle: u64 = 0;
    var i: usize = 0;
    while (line.next()) |field| : (i += 1) {
        const v = std.fmt.parseInt(u64, field, 10) catch break;
        total += v;
        if (i == 3 or i == 4) idle += v;
    }
    const d_total = total -| stats.cpu_total;
    const d_idle = idle -| stats.cpu_idle;
    stats.cpu_total = total;
    stats.cpu_idle = idle;
    if (d_total == 0) return false;
    const percent: u32 = @intCast(((d_total -| d_idle) * 100 + d_total / 2) / d_total);
    defer stats.cpu_percent = percent;
    return percent != stats.cpu_percent;
}

fn readTemperature(stats: *Stats) bool {
    const milli = sys.readNumber("/sys/class/thermal/thermal_zone0/temp") orelse 0;
    const value: u32 = @intCast((milli + 500) / 1000);
    defer stats.temperature = value;
    return value != stats.temperature;
}

fn readBattery(stats: *Stats) bool {
    const next = sys.battery();
    defer stats.battery = next;
    return !std.meta.eql(next, stats.battery);
}

fn readRadios(stats: *Stats) bool {
    const bus = stats.bus orelse return false;
    const network = Radio.readNetwork(bus);
    const bluetooth = Radio.readBluetooth(bus);
    const changed = !std.meta.eql(network, stats.network) or !std.meta.eql(bluetooth, stats.bluetooth);
    stats.network = network;
    stats.bluetooth = bluetooth;
    bus.dispatch();
    return changed;
}
