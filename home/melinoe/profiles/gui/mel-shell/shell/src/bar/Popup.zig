const std = @import("std");
const Canvas = @import("../gfx/Canvas.zig");
const Fonts = @import("../text/Fonts.zig");
const Surface = @import("../Surface.zig");
const Texture = @import("../gfx/Texture.zig");

const Popup = @This();
const Rgb = Canvas.Rgb;

pub const Kind = union(enum) { power, tray: u32, tooltip };

pub const Row = struct {
    label: []const u8 = "",
    id: i32 = 0,
    kind: enum { item, separator, text, gap } = .item,
    enabled: bool = true,
    mark: enum { none, unchecked, checked, closed, opened } = .none,
};

pub const item_height = 20;
const text_height = 21;
const pad = 7;
const tip_pad = 6;
const gap_height = 4;
const mark_width = 18;
const max_width = 420;

const Style = struct { bg: Rgb, fg: Rgb, dim: Rgb, size: f32 };
const menu_style: Style = .{ .bg = .{ 0x24, 0x08, 0x44 }, .fg = .{ 0xE8, 0xE0, 0xFF }, .dim = .{ 0x80, 0x70, 0xA0 }, .size = 13 };
const tip_style: Style = .{ .bg = .{ 0x1e, 0x1e, 0x2e }, .fg = .{ 0xcd, 0xd6, 0xf4 }, .dim = .{ 0xcd, 0xd6, 0xf4 }, .size = 16 };
const accent: Rgb = .{ 0xAC, 0x70, 0xFF };
const dark: Rgb = .{ 0x2A, 0x2A, 0x2E };

kind: Kind,
arena: std.heap.ArenaAllocator,
rows: []const Row = &.{},
surface: ?*Surface = null,
texture: ?Texture = null,
dirty: bool = true,
hover: ?usize = null,
width: u32 = 1,
height: u32 = 1,
left: i32 = 0,

fn style(popup: *const Popup) Style {
    return if (popup.kind == .tooltip) tip_style else menu_style;
}

fn rowHeight(row: Row) u32 {
    return switch (row.kind) {
        .item => item_height,
        .separator => 1,
        .text => text_height,
        .gap => gap_height,
    };
}

fn margin(popup: *const Popup) u32 {
    return if (popup.kind == .tooltip) tip_pad else 0;
}

pub fn rowAt(popup: *const Popup, y: f64) ?usize {
    var top: f64 = @floatFromInt(popup.margin());
    for (popup.rows, 0..) |row, i| {
        const bottom = top + @as(f64, @floatFromInt(rowHeight(row)));
        if (y >= top and y < bottom) return if (row.kind == .item and row.enabled) i else null;
        top = bottom;
    }
    return null;
}

pub fn layout(popup: *Popup, gpa: std.mem.Allocator, fonts: *Fonts, scale: f32, min_width: u32) void {
    fonts.setSize(popup.style().size * scale);
    var width: f32 = @floatFromInt(min_width);
    var height: u32 = popup.margin() * 2;
    for (popup.rows) |row| {
        height += rowHeight(row);
        var w = (fonts.measure(gpa, row.label) catch 0) / scale + 2 * pad;
        if (row.mark != .none) w += mark_width;
        width = @max(width, w);
    }
    popup.width = @intFromFloat(@ceil(@min(width, max_width)));
    popup.height = @max(height, 1);
}

pub fn hasGaps(popup: *const Popup) bool {
    for (popup.rows) |row| if (row.kind == .gap) return true;
    return false;
}

fn frame(canvas: Canvas, top: f32, w: f32, h: f32) void {
    canvas.fillRect(0, top, w + 1, 1, accent);
    canvas.fillRect(0, top + h - 1, w + 1, 1, accent);
    canvas.fillRect(0, top, 1, h, accent);
    canvas.fillRect(w - 1, top, 1, h, accent);
}

pub fn render(popup: *const Popup, gpa: std.mem.Allocator, fonts: *Fonts, canvas: Canvas) !void {
    const s = popup.style();
    const w: f32 = @floatFromInt(popup.width);
    const h: f32 = @floatFromInt(popup.height);
    canvas.fillRect(0, 0, w + 1, h + 1, s.bg);
    fonts.setSize(s.size * canvas.scale);
    var top: f32 = @floatFromInt(popup.margin());
    var box: f32 = 0;
    for (popup.rows, 0..) |row, i| {
        const rh: f32 = @floatFromInt(rowHeight(row));
        if (row.kind == .gap) {
            frame(canvas, box, w, top - box);
            canvas.clearRect(0, top, w + 1, rh);
            box = top + rh;
        } else if (row.kind == .separator) {
            canvas.fillRect(0, top, w + 1, rh, accent);
        } else {
            const hovered = popup.hover == i;
            if (hovered) canvas.fillRect(0, top, w + 1, rh, accent);
            const color = if (hovered) dark else if (row.enabled) s.fg else s.dim;
            var x: f32 = pad;
            if (row.mark != .none) {
                const glyph = switch (row.mark) {
                    .none => unreachable,
                    .unchecked => "\u{f096}",
                    .checked => "\u{f046}",
                    .closed => "\u{f0da}",
                    .opened => "\u{f0d8}",
                };
                try canvas.text(gpa, fonts, x, top, rh, glyph, color);
                x += mark_width;
            }
            try canvas.text(gpa, fonts, x, top, rh, row.label, color);
        }
        top += rh;
    }
    frame(canvas, box, w, h - box);
}
