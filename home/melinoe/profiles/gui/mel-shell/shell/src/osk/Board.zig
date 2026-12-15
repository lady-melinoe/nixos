const std = @import("std");
const vk = @import("vulkan");
const Canvas = @import("../gfx/Canvas.zig");
const Context = @import("../gfx/Context.zig");
const Texture = @import("../gfx/Texture.zig");
const CanvasQuad = @import("../gfx/CanvasQuad.zig");
const Fonts = @import("../text/Fonts.zig");
const Osk = @import("Osk.zig");
const View = @import("View.zig");

const Board = @This();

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
quad: CanvasQuad,
version: u32 = 1,

pub fn init(gpa: std.mem.Allocator, ctx: *const Context, format: vk.Format) !Board {
    var fonts = try Fonts.init("Sans");
    errdefer fonts.deinit();
    return .{ .gpa = gpa, .ctx = ctx, .fonts = fonts, .quad = try CanvasQuad.init(ctx, format) };
}

pub fn deinit(board: *Board) void {
    board.quad.deinit(board.ctx);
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

    try CanvasQuad.upload(board.ctx, &out.texture, canvas);
    out.version = board.version;
}

pub fn record(board: *const Board, out: *const Output, cmd: vk.CommandBufferProxy, target: [2]u32, shown: f32, out_scale: f32) void {
    const tex = out.texture orelse return;
    const y = @round(@as(f32, @floatFromInt(target[1])) - @as(f32, @floatFromInt(tex.height)) * shown);
    board.quad.draw(cmd, tex, target, y, out_scale);
}
