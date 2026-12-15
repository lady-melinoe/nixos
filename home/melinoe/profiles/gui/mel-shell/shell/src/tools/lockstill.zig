const std = @import("std");
const Context = @import("../gfx/Context.zig");
const Pass = @import("../gfx/Pass.zig");
const Texture = @import("../gfx/Texture.zig");
const Still = @import("../gfx/Still.zig");
const Scene = @import("../lock/Scene.zig");
const Status = @import("../lock/Status.zig");
const Surface = @import("../Surface.zig");
const sys = @import("../sys.zig");

fn lap(t: *u64) u64 {
    const now = sys.monotonicNs();
    defer t.* = now;
    return now - t.*;
}

pub const Args = struct {
    wallpaper: []const u8,
    glyph_dir: []const u8 = "assets/glyphs",
    width: u32,
    height: u32,
    scale: f32,
    out: []const u8,
    frame: Scene.Frame = .{},
    validation: bool = false,
    out_scale: f32 = 1,
    hdr_gain: f32 = 6,
};

pub fn run(gpa: std.mem.Allocator, io: std.Io, arena: std.mem.Allocator, args: Args) !void {
    var ctx = try Context.init(gpa, .{ .validation = args.validation });
    defer ctx.deinit();

    var t0 = sys.monotonicNs();
    const scene = try Scene.init(gpa, io, &ctx, .{ .wallpaper = args.wallpaper, .glyph_dir = args.glyph_dir, .style = .{ .hdr_glow_gain = args.hdr_gain } });
    defer scene.deinit(gpa);
    const t_init = lap(&t0);
    var out = try scene.prepare(gpa, args.width, args.height, args.scale);
    defer out.destroy(&ctx);
    var status = try Status.init(gpa, &ctx, .r16g16b16a16_sfloat, .{});
    defer status.deinit();
    var status_out: Status.Output = .{};
    defer status_out.destroy(&ctx);
    const content = Status.read();
    _ = try status.update(&status_out, &content, args.scale);
    const t_prepare = lap(&t0);

    var target = try Texture.create(&ctx, .{ .width = args.width, .height = args.height, .format = .r16g16b16a16_sfloat, .render_target = true, .readback = true });
    defer target.destroy(&ctx);
    var shot = try Texture.OneShot.begin(&ctx);
    target.transition(shot.cmd, .undefined, .color_attachment_optimal);
    Pass.renderTo(shot.cmd, target.view, args.width, args.height, .{ 0, 0, 0, 0 });
    out.record(scene, shot.cmd, args.frame, args.out_scale, false);
    if (args.frame.progress > 0) {
        const w: f32 = @floatFromInt(args.width);
        const right_edge = w + (w - @floor(w / 2)) * (1 - args.frame.progress);
        status.record(&status_out, shot.cmd, .{ args.width, args.height }, right_edge, args.out_scale, false);
    }
    shot.cmd.endRendering();
    try shot.finish();
    const t_frame = lap(&t0);

    const pixels = try target.readback(&ctx, .color_attachment_optimal);
    const img: Still.Image = .{ .width = args.width, .height = args.height, .pixels = pixels };
    defer img.deinit(gpa);
    const ppm = try std.fmt.allocPrint(arena, "{s}.ppm", .{args.out});
    try Still.writePreviewPpm(io, img, ppm);
    var hist: [6]usize = @splat(0);
    var i: usize = 0;
    while (i < pixels.len) : (i += 4) {
        const m = @max(@as(f32, pixels[i]), @max(@as(f32, pixels[i + 1]), @as(f32, pixels[i + 2])));
        const nits = m / args.out_scale * 300;
        const bucket: usize = if (nits < 300) 0 else if (nits < 350) 1 else if (nits < 400) 2 else if (nits < 450) 3 else if (nits < 500) 4 else 5;
        hist[bucket] += 1;
    }
    std.debug.print("max component {d:.3} (x{d:.2} of SDR white); pixels >300 nits: {d}, 300-350 {d}, 350-400 {d}, 400-450 {d}, 450-500 {d}, 500+ {d}\n", .{ img.maxComponent(), img.maxComponent() / args.out_scale, hist[1] + hist[2] + hist[3] + hist[4] + hist[5], hist[1], hist[2], hist[3], hist[4], hist[5] });
    std.debug.print("{s}: init {d:.1} ms, prepare {d:.1} ms, frame {d:.1} ms, wrote {s}\n", .{
        ctx.deviceName(),
        @as(f64, @floatFromInt(t_init)) / std.time.ns_per_ms,
        @as(f64, @floatFromInt(t_prepare)) / std.time.ns_per_ms,
        @as(f64, @floatFromInt(t_frame)) / std.time.ns_per_ms,
        ppm,
    });
}
