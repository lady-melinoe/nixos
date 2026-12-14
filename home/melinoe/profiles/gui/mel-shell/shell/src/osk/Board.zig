const std = @import("std");
const vk = @import("vulkan");
const shaders = @import("shaders");
const Canvas = @import("../gfx/Canvas.zig");
const Context = @import("../gfx/Context.zig");
const Pass = @import("../gfx/Pass.zig");
const Texture = @import("../gfx/Texture.zig");
const Fonts = @import("../text/Fonts.zig");
const Osk = @import("Osk.zig");
const View = @import("View.zig");

const Board = @This();

const Push = extern struct {
    rect: [4]f32,
    target: [2]f32,
    pad: [2]f32 = .{ 0, 0 },
    params: [4]f32,
    unused: f32 = 0,
};

pub const Output = struct {
    texture: ?Texture = null,
    version: u32 = 0,

    pub fn destroy(out: *Output, ctx: *const Context) void {
        if (out.texture) |*t| t.destroy(ctx);
        out.texture = null;
    }
};

gpa: std.mem.Allocator,
ctx: *const Context,
fonts: Fonts,
sampler: vk.Sampler,
pass: Pass,
version: u32 = 1,

pub fn init(gpa: std.mem.Allocator, ctx: *const Context, format: vk.Format) !Board {
    var fonts = try Fonts.init("Sans");
    errdefer fonts.deinit();
    const sampler = try ctx.device.createSampler(&.{
        .mag_filter = .nearest,
        .min_filter = .nearest,
        .mipmap_mode = .nearest,
        .address_mode_u = .clamp_to_edge,
        .address_mode_v = .clamp_to_edge,
        .address_mode_w = .clamp_to_edge,
        .mip_lod_bias = 0,
        .anisotropy_enable = .false,
        .max_anisotropy = 1,
        .compare_enable = .false,
        .compare_op = .always,
        .min_lod = 0,
        .max_lod = 0,
        .border_color = .float_transparent_black,
        .unnormalized_coordinates = .false,
    }, null);
    errdefer ctx.device.destroySampler(sampler, null);
    const pass = try Pass.init(ctx, .{
        .vertex = shaders.quad_vert,
        .fragment = shaders.fragment("image") orelse return error.MissingShader,
        .format = format,
        .textures = 1,
        .sampler = sampler,
        .blend = .premultiplied,
    });
    return .{ .gpa = gpa, .ctx = ctx, .fonts = fonts, .sampler = sampler, .pass = pass };
}

pub fn deinit(board: *Board) void {
    board.pass.deinit(board.ctx);
    board.ctx.device.destroySampler(board.sampler, null);
    board.fonts.clearCache(board.gpa);
    board.fonts.deinit();
}

pub fn update(board: *Board, out: *Output, osk: *const Osk, width: u32, scale: f32) !void {
    const height: u32 = @intFromFloat(@round(Osk.height * scale));
    if (out.texture) |t| if (out.version == board.version and t.width == width and t.height == height) return;
    const pixels = try board.gpa.alloc(u8, @as(usize, width) * height * 4);
    defer board.gpa.free(pixels);
    const canvas: Canvas = .{ .width = width, .height = height, .scale = scale, .pixels = pixels };
    try View.draw(board.gpa, canvas, &board.fonts, osk, 0, @as(f32, @floatFromInt(width)) / scale);

    try board.ctx.device.deviceWaitIdle();
    if (out.texture) |t| if (t.width != width or t.height != height) out.destroy(board.ctx);
    if (out.texture == null) out.texture = try Texture.create(board.ctx, .{ .width = width, .height = height, .format = .r8g8b8a8_unorm });
    var shot = try Texture.OneShot.begin(board.ctx);
    try out.texture.?.upload(&shot, &.{pixels});
    try shot.finish();
    out.version = board.version;
}

pub fn record(board: *const Board, out: *const Output, cmd: vk.CommandBufferProxy, target: [2]u32, shown: f32, out_scale: f32) void {
    const tex = out.texture orelse return;
    const w: f32 = @floatFromInt(target[0]);
    const h: f32 = @floatFromInt(target[1]);
    const th: f32 = @floatFromInt(tex.height);
    const push: Push = .{
        .rect = .{ 0, @round(h - th * shown), w, th },
        .target = .{ w, h },
        .params = .{ out_scale, 1, 0, 0 },
    };
    board.pass.bind(cmd, target[0], target[1], &.{tex.view}, std.mem.asBytes(&push));
    cmd.draw(6, 1, 0, 0);
}
