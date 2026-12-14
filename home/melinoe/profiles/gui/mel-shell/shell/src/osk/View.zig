const std = @import("std");
const Canvas = @import("../gfx/Canvas.zig");
const Fonts = @import("../text/Fonts.zig");
const Osk = @import("Osk.zig");

const Rgb = Canvas.Rgb;
const Scheme = struct { key: Rgb, high: Rgb, text: Rgb, text_press: Rgb };
const background: Rgb = .{ 0x21, 0x22, 0x2c };
const schemes = [_]Scheme{
    .{ .key = .{ 0x44, 0x47, 0x5a }, .high = .{ 0xbd, 0x93, 0xf9 }, .text = .{ 0xf8, 0xf8, 0xf2 }, .text_press = .{ 0x28, 0x2a, 0x36 } },
    .{ .key = .{ 0x28, 0x2a, 0x36 }, .high = .{ 0xff, 0x79, 0xc6 }, .text = .{ 0xbd, 0x93, 0xf9 }, .text_press = .{ 0x28, 0x2a, 0x36 } },
    .{ .key = .{ 0x28, 0x2a, 0x36 }, .high = .{ 0x50, 0xfa, 0x7b }, .text = .{ 0xff, 0x79, 0xc6 }, .text_press = .{ 0x28, 0x2a, 0x36 } },
};

pub fn draw(gpa: std.mem.Allocator, canvas: Canvas, fonts: *Fonts, osk: *const Osk, top: f32, width: f32) !void {
    canvas.fillRect(0, top, width + 1, Osk.height + 1, background);
    fonts.setSize(16.0 * 4.0 / 3.0 * canvas.scale);
    const unit = width / Osk.columns;
    const row_h = @as(f32, Osk.height) / 5;
    for (Osk.layers[osk.page], 0..) |row, i| {
        const y = top + @as(f32, @floatFromInt(i)) * row_h;
        var x: f32 = 0;
        for (row) |*key| {
            const w = key.width * unit;
            const scheme = schemes[key.scheme];
            const lit = osk.lit(key);
            canvas.roundRect(x + 2, y + 2, w - 4, row_h - 4, 8, if (lit) scheme.high else scheme.key);
            const caption = osk.caption(key);
            if (caption.len > 0) try canvas.centered(gpa, fonts, x, w, y, row_h, caption, if (lit) scheme.text_press else scheme.text);
            x += w;
        }
    }
}
