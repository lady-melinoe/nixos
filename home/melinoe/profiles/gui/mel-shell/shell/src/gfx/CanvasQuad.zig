const std = @import("std");
const vk = @import("vulkan");
const shaders = @import("shaders");
const Canvas = @import("Canvas.zig");
const Context = @import("Context.zig");
const Pass = @import("Pass.zig");
const Texture = @import("Texture.zig");
const samplers = @import("sampler.zig");

const CanvasQuad = @This();

const Push = extern struct {
    rect: [4]f32,
    target: [2]f32,
    pad: [2]f32 = .{ 0, 0 },
    params: [4]f32,
    unused: f32 = 0,
};

sampler: vk.Sampler,
pass: Pass,

pub fn init(ctx: *const Context, format: vk.Format) !CanvasQuad {
    const nearest = try samplers.create(ctx, .nearest, .nearest, 0);
    errdefer ctx.device.destroySampler(nearest, null);
    const pass = try Pass.init(ctx, .{
        .vertex = shaders.quad_vert,
        .fragment = shaders.fragment("image") orelse return error.MissingShader,
        .format = format,
        .textures = 1,
        .sampler = nearest,
        .blend = .premultiplied,
    });
    return .{ .sampler = nearest, .pass = pass };
}

pub fn deinit(quad: *CanvasQuad, ctx: *const Context) void {
    quad.pass.deinit(ctx);
    ctx.device.destroySampler(quad.sampler, null);
}

pub fn upload(ctx: *const Context, texture: *?Texture, canvas: Canvas) !void {
    try ctx.device.deviceWaitIdle();
    if (texture.*) |*t| if (t.width != canvas.width or t.height != canvas.height) {
        t.destroy(ctx);
        texture.* = null;
    };
    if (texture.* == null) texture.* = try Texture.create(ctx, .{ .width = canvas.width, .height = canvas.height, .format = .r8g8b8a8_unorm });
    var shot = try Texture.OneShot.begin(ctx);
    try texture.*.?.upload(&shot, &.{canvas.pixels});
    try shot.finish();
}

pub fn draw(quad: *const CanvasQuad, cmd: vk.CommandBufferProxy, texture: Texture, target: [2]u32, y: f32, out_scale: f32) void {
    const w: f32 = @floatFromInt(target[0]);
    const h: f32 = @floatFromInt(target[1]);
    const push: Push = .{
        .rect = .{ 0, y, w, @floatFromInt(texture.height) },
        .target = .{ w, h },
        .params = .{ out_scale, 1, 0, 0 },
    };
    quad.pass.bind(cmd, target[0], target[1], &.{texture.view}, std.mem.asBytes(&push));
    cmd.draw(6, 1, 0, 0);
}
