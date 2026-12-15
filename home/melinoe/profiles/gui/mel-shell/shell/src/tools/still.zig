const std = @import("std");
const shaders = @import("shaders");
const Context = @import("../gfx/Context.zig");
const FullscreenPass = @import("../gfx/FullscreenPass.zig");
const Still = @import("../gfx/Still.zig");

const Push = extern struct {
    size: [2]f32,
    time: f32,
    peak: f32,
};

pub const Args = struct {
    shader: []const u8,
    width: u32,
    height: u32,
    out: []const u8,
    peak: f32 = 4,
    validation: bool = false,
};

pub fn run(gpa: std.mem.Allocator, io: std.Io, arena: std.mem.Allocator, args: Args) !void {
    const spv: []const u8 = if (std.mem.endsWith(u8, args.shader, ".spv"))
        try std.Io.Dir.cwd().readFileAlloc(io, args.shader, arena, .limited(16 << 20))
    else
        shaders.fragment(args.shader) orelse {
            std.debug.print("unknown shader {s}\n", .{args.shader});
            return error.InvalidArguments;
        };

    var ctx = try Context.init(gpa, .{ .validation = args.validation });
    defer ctx.deinit();
    var pass = try FullscreenPass.init(&ctx, spv, Still.format);
    defer pass.deinit(&ctx);

    const push: Push = .{
        .size = .{ @floatFromInt(args.width), @floatFromInt(args.height) },
        .time = 0,
        .peak = args.peak,
    };
    const img = try Still.render(&ctx, &pass, args.width, args.height, std.mem.asBytes(&push));
    defer img.deinit(gpa);

    const ppm = try std.fmt.allocPrint(arena, "{s}.ppm", .{args.out});
    const raw = try std.fmt.allocPrint(arena, "{s}.rgba16f", .{args.out});
    try Still.writePreviewPpm(io, img, ppm);
    try Still.writeRaw(io, img, raw);
    std.debug.print("{s}: {d}x{d}, max component {d:.3}, wrote {s} and {s}\n", .{ ctx.deviceName(), args.width, args.height, img.maxComponent(), ppm, raw });
}
