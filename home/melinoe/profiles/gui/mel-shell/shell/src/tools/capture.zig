const std = @import("std");
const wayland = @import("wayland");
const Client = @import("../wl/Client.zig");
const Surface = @import("../Surface.zig");
const sys = @import("../sys.zig");

const wl = wayland.client.wl;
const zwlr = wayland.client.zwlr;
const linux = std.os.linux;

const Globals = struct {
    shm: ?*wl.Shm = null,
    screencopy: ?*zwlr.ScreencopyManagerV1 = null,
};

fn registryListener(registry: *wl.Registry, event: wl.Registry.Event, g: *Globals) void {
    switch (event) {
        .global => |info| {
            const iface = std.mem.span(info.interface);
            if (std.mem.eql(u8, iface, std.mem.span(wl.Shm.interface.name))) {
                g.shm = registry.bind(info.name, wl.Shm, 1) catch null;
            } else if (std.mem.eql(u8, iface, std.mem.span(zwlr.ScreencopyManagerV1.interface.name))) {
                g.screencopy = registry.bind(info.name, zwlr.ScreencopyManagerV1, @min(info.version, 3)) catch null;
            }
        },
        .global_remove => {},
    }
}

const Frame = struct {
    format: ?wl.Shm.Format = null,
    width: u32 = 0,
    height: u32 = 0,
    stride: u32 = 0,
    buffer_done: bool = false,
    ready: bool = false,
    failed: bool = false,
    y_invert: bool = false,
};

fn frameListener(_: *zwlr.ScreencopyFrameV1, event: zwlr.ScreencopyFrameV1.Event, f: *Frame) void {
    switch (event) {
        .buffer => |b| {
            f.format = b.format;
            f.width = b.width;
            f.height = b.height;
            f.stride = b.stride;
        },
        .buffer_done => f.buffer_done = true,
        .flags => |fl| f.y_invert = fl.flags.y_invert,
        .ready => f.ready = true,
        .failed => f.failed = true,
        else => {},
    }
}

pub fn run(gpa: std.mem.Allocator, io: std.Io, prefix: []const u8, count: u32, interval_ms: u32, downscale: u32) !void {
    const client = try Client.create(gpa);
    defer client.destroy();
    var globals: Globals = .{};
    const registry = try client.display.getRegistry();
    defer registry.destroy();
    registry.setListener(*Globals, registryListener, &globals);
    if (client.display.roundtrip() != .SUCCESS) return error.RoundtripFailed;
    const shm = globals.shm orelse return error.NoShm;
    const screencopy = globals.screencopy orelse return error.NoScreencopy;
    const output = for (client.outputs.items) |o| {
        if (o.ready) break o;
    } else return error.NoOutput;

    const start = sys.monotonicNs();
    var i: u32 = 0;
    while (i < count) : (i += 1) {
        const target = start + @as(u64, i) * interval_ms * std.time.ns_per_ms;
        const now = sys.monotonicNs();
        if (target > now) {
            const wait = target - now;
            var ts: linux.timespec = .{ .sec = @intCast(wait / std.time.ns_per_s), .nsec = @intCast(wait % std.time.ns_per_s) };
            _ = linux.nanosleep(&ts, null);
        }
        const t_ms = (sys.monotonicNs() - start) / std.time.ns_per_ms;
        captureOne(gpa, io, client, shm, screencopy, output, prefix, i, t_ms, downscale) catch |err| std.log.err("capture {d}: {t}", .{ i, err });
    }
}

fn captureOne(gpa: std.mem.Allocator, io: std.Io, client: *Client, shm: *wl.Shm, screencopy: *zwlr.ScreencopyManagerV1, output: *Client.Output, prefix: []const u8, index: u32, t_ms: u64, downscale: u32) !void {
    var f: Frame = .{};
    const frame = try screencopy.captureOutput(0, output.wl_output);
    defer frame.destroy();
    frame.setListener(*Frame, frameListener, &f);
    while (!f.buffer_done and !f.failed) if (client.display.dispatch() != .SUCCESS) return error.DispatchFailed;
    if (f.failed) return error.CaptureFailed;
    const format = f.format orelse return error.NoShmFormat;

    const size = f.stride * f.height;
    const fd: i32 = @intCast(linux.memfd_create("mel-capture", linux.MFD.CLOEXEC));
    defer _ = linux.close(fd);
    if (linux.errno(linux.ftruncate(fd, size)) != .SUCCESS) return error.Truncate;
    const map = linux.mmap(null, size, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, 0);
    if (linux.errno(map) != .SUCCESS) return error.Mmap;
    const bytes: [*]u8 = @ptrFromInt(map);
    defer _ = linux.munmap(bytes, size);

    const pool = try shm.createPool(fd, @intCast(size));
    defer pool.destroy();
    const buffer = try pool.createBuffer(0, @intCast(f.width), @intCast(f.height), @intCast(f.stride), format);
    defer buffer.destroy();
    frame.copy(buffer);
    while (!f.ready and !f.failed) if (client.display.dispatch() != .SUCCESS) return error.DispatchFailed;
    if (f.failed) return error.CaptureFailed;

    const ow = f.width / downscale;
    const oh = f.height / downscale;
    const out = try gpa.alloc(u8, ow * oh * 3);
    defer gpa.free(out);
    for (0..oh) |oy| for (0..ow) |ox| {
        var acc: [3]u32 = .{ 0, 0, 0 };
        for (0..downscale) |dy| for (0..downscale) |dx| {
            var y = oy * downscale + dy;
            if (f.y_invert) y = f.height - 1 - y;
            const px = std.mem.readInt(u32, bytes[y * f.stride + (ox * downscale + dx) * 4 ..][0..4], .little);
            const rgb = decode(format, px);
            for (0..3) |c| acc[c] += rgb[c];
        };
        for (0..3) |c| out[(oy * ow + ox) * 3 + c] = @intCast(acc[c] / (downscale * downscale));
    };

    var path_buf: [512]u8 = undefined;
    const path = try std.fmt.bufPrint(&path_buf, "{s}{d:0>3}-{d:0>5}ms.ppm", .{ prefix, index, t_ms });
    const file = try std.Io.Dir.cwd().createFile(io, path, .{});
    defer file.close(io);
    var wbuf: [64 * 1024]u8 = undefined;
    var fw = file.writer(io, &wbuf);
    try fw.interface.print("P6\n{d} {d}\n255\n", .{ ow, oh });
    try fw.interface.writeAll(out);
    try fw.interface.flush();
    if (index == 0) std.debug.print("capture format {t}, {d}x{d}\n", .{ format, f.width, f.height });
}

fn decode(format: wl.Shm.Format, px: u32) [3]u8 {
    return switch (format) {
        .xrgb8888, .argb8888 => .{ @truncate(px >> 16), @truncate(px >> 8), @truncate(px) },
        .xbgr8888, .abgr8888 => .{ @truncate(px), @truncate(px >> 8), @truncate(px >> 16) },
        .xrgb2101010, .argb2101010 => .{ @truncate(px >> 22), @truncate(px >> 12), @truncate(px >> 2) },
        .xbgr2101010, .abgr2101010 => .{ @truncate(px >> 2), @truncate(px >> 12), @truncate(px >> 22) },
        else => .{ 255, 0, 255 },
    };
}
