const std = @import("std");
const Fonts = @import("../text/Fonts.zig");

const Canvas = @This();

pub const Rgb = [3]u8;

width: u32,
height: u32,
scale: f32,
pixels: []u8,

fn edge(canvas: Canvas, v: f32, limit: u32) u32 {
    return @intFromFloat(std.math.clamp(@round(v * canvas.scale), 0, @as(f32, @floatFromInt(limit))));
}

fn blend(canvas: Canvas, x: usize, y: usize, color: Rgb, a: u32) void {
    const dst = canvas.pixels[(y * canvas.width + x) * 4 ..][0..3];
    for (dst, color) |*d, s| d.* = @intCast((@as(u32, s) * a + @as(u32, d.*) * (255 - a) + 127) / 255);
}

pub fn fillRect(canvas: Canvas, x0: f32, y0: f32, w: f32, h: f32, color: Rgb) void {
    const a = canvas.edge(x0, canvas.width);
    const b = canvas.edge(x0 + w, canvas.width);
    for (canvas.edge(y0, canvas.height)..canvas.edge(y0 + h, canvas.height)) |y| {
        var x = a;
        while (x < b) : (x += 1) canvas.pixels[(y * canvas.width + x) * 4 ..][0..4].* = .{ color[0], color[1], color[2], 255 };
    }
}

pub fn roundRect(canvas: Canvas, x0: f32, y0: f32, w: f32, h: f32, radius: f32, color: Rgb) void {
    const l = x0 * canvas.scale;
    const t = y0 * canvas.scale;
    const r = (x0 + w) * canvas.scale;
    const b = (y0 + h) * canvas.scale;
    const rad = radius * canvas.scale;
    canvas.fillRect(x0 + radius, y0, w - radius * 2, h, color);
    canvas.fillRect(x0, y0 + radius, radius, h - radius * 2, color);
    canvas.fillRect(x0 + w - radius, y0 + radius, radius, h - radius * 2, color);
    for ([2]f32{ y0, y0 + h - radius }) |cy| for ([2]f32{ x0, x0 + w - radius }) |cx| {
        for (canvas.edge(cy, canvas.height)..canvas.edge(cy + radius, canvas.height)) |y| {
            for (canvas.edge(cx, canvas.width)..canvas.edge(cx + radius, canvas.width)) |x| {
            const px = @as(f32, @floatFromInt(x)) + 0.5;
            const py = @as(f32, @floatFromInt(y)) + 0.5;
            const dx = @max(l + rad - px, px - (r - rad), 0);
            const dy = @max(t + rad - py, py - (b - rad), 0);
            const cover = std.math.clamp(rad - @sqrt(dx * dx + dy * dy) + 0.5, 0, 1);
            canvas.blend(x, y, color, @intFromFloat(cover * 255));
            }
        }
    };
}

pub fn centered(canvas: Canvas, gpa: std.mem.Allocator, fonts: *Fonts, x: f32, box: f32, top: f32, row: f32, str: []const u8, color: Rgb) !void {
    const label = try fonts.label(gpa, str, @intFromFloat(@round(row * canvas.scale)));
    const left = x + (box - label.advance / canvas.scale) / 2;
    const top_px: u32 = @intFromFloat(@round(top * canvas.scale));
    canvas.stamp(label.mask, label.width, label.height, @as(i64, @intFromFloat(@round(left * canvas.scale))) - 4, top_px, color);
}

fn stamp(canvas: Canvas, mask: []const u8, w: u32, h: u32, origin: i64, top: u32, color: Rgb) void {
    for (0..h) |y| for (0..w) |col| {
        const a: u32 = mask[y * w + col];
        const dx = origin + @as(i64, @intCast(col));
        if (a == 0 or dx < 0 or dx >= canvas.width or top + y >= canvas.height) continue;
        canvas.blend(@intCast(dx), top + y, color, a);
    };
}

pub fn text(canvas: Canvas, gpa: std.mem.Allocator, fonts: *Fonts, x: f32, top: f32, row: f32, str: []const u8, color: Rgb) !void {
    const row_px: u32 = @intFromFloat(@round(row * canvas.scale));
    const top_px: u32 = @intFromFloat(@round(top * canvas.scale));
    const px_width = try fonts.measure(gpa, str);
    const w: u32 = @as(u32, @intFromFloat(@ceil(px_width))) + 8;
    const mask = try gpa.alloc(u8, w * row_px);
    defer gpa.free(mask);
    @memset(mask, 0);
    const baseline = @round((@as(f32, @floatFromInt(row_px)) - fonts.lineHeight()) / 2 + fonts.ascender());
    try fonts.draw(gpa, .{ .width = w, .height = row_px, .pixels = mask }, 4, baseline, str);
    canvas.stamp(mask, w, row_px, @as(i64, @intFromFloat(@round(x * canvas.scale))) - 4, top_px, color);
}
