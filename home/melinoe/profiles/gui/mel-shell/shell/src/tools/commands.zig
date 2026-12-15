const std = @import("std");
const Args = @import("../args.zig");
const hyprland = @import("../compositor/hyprland.zig");
const capture = @import("capture.zig");
const lockcmd = @import("lockcmd.zig");
const lockdemo = @import("lockdemo.zig");
const lockstill = @import("lockstill.zig");
const outputs = @import("outputs.zig");
const probe = @import("probe.zig");
const still = @import("still.zig");

pub const usage =
    \\  outputs                              list outputs, then follow hotplug until interrupted
    \\  still <shader|file.spv> <W>x<H> <out> [peak]
    \\                                       render a fragment shader offscreen to <out>.ppm and <out>.rgba16f
    \\  lock-still <wallpaper.png> <W>x<H> <scale> <out> [progress] [reveal] [star_glow] [glow]
    \\                                       render the lock scene offscreen to <out>.ppm
    \\  lock-demo <wallpaper.png> [hold]     lock, close the doors, hold, flash, open, unlock
    \\  lock-test <wallpaper.png> [test_seconds]
    \\                                       lock until a password or fingerprint unlocks; optional auto-unlock for testing
    \\  capture <prefix> [count] [interval_ms] [downscale]
    \\                                       screenshot the first output to <prefix>NNN-Tms.ppm
    \\  probe                                report compositor protocols and Vulkan surface formats
    \\  hypr-sdr <output>                    print the compositor's SDR white level
    \\
;

pub fn run(cmd: []const u8, args: Args) !bool {
    const gpa = args.init.gpa;
    const io = args.init.io;
    const arena = args.init.arena.allocator();
    const eql = std.mem.eql;
    if (eql(u8, cmd, "outputs")) {
        try outputs.run(gpa);
    } else if (eql(u8, cmd, "still")) {
        const size = try args.size(3);
        try still.run(gpa, io, arena, .{
            .shader = try args.get(2),
            .width = size.width,
            .height = size.height,
            .out = try args.get(4),
            .peak = try args.float(5, 4),
            .validation = args.validation(),
        });
    } else if (eql(u8, cmd, "lock-still")) {
        const size = try args.size(3);
        try lockstill.run(gpa, io, arena, .{
            .wallpaper = try args.get(2),
            .glyph_dir = args.glyphDir(),
            .width = size.width,
            .height = size.height,
            .scale = try std.fmt.parseFloat(f32, try args.get(4)),
            .out = try args.get(5),
            .frame = .{ .progress = try args.float(6, 1), .reveal = try args.float(7, 0), .star_glow = try args.float(8, 0), .glow = try args.float(9, 0) },
            .out_scale = try args.envFloat("MEL_OUT_SCALE") orelse 1,
            .hdr_gain = try args.envFloat("MEL_HDR_GAIN") orelse 6,
            .validation = args.validation(),
        });
    } else if (eql(u8, cmd, "lock-demo")) {
        try lockdemo.run(gpa, io, .{
            .wallpaper = try args.get(2),
            .glyph_dir = args.glyphDir(),
            .environ = args.init.environ_map,
            .hdr_gain = try args.envFloat("MEL_HDR_GAIN") orelse 6,
            .hold_seconds = try args.float(3, 3),
            .validation = args.validation(),
        });
    } else if (eql(u8, cmd, "lock-test")) {
        try lockcmd.run(gpa, io, .{
            .wallpaper = try args.get(2),
            .glyph_dir = args.glyphDir(),
            .environ = args.init.environ_map,
            .test_seconds = if (args.has(3)) try args.float(3, 0) else null,
            .validation = args.validation(),
        });
    } else if (eql(u8, cmd, "capture")) {
        try capture.run(gpa, io, try args.get(2), try args.int(3, 1), try args.int(4, 500), try args.int(5, 4));
    } else if (eql(u8, cmd, "hypr-sdr")) {
        std.debug.print("{?d}\n", .{hyprland.sdrWhite(gpa, args.init.environ_map, try args.get(2))});
    } else if (eql(u8, cmd, "probe")) {
        try probe.run(gpa);
    } else return false;
    return true;
}
