const std = @import("std");

pub const Constellation = struct {
    center: [2]f32,
    px_per_degree: f32,
    angle: f32 = 0,
    glyph_size: f32 = 30,
    script: []const u8,
    glyphs: []const []const u8,
    edges: []const [2]u8,
    stars: []const [2]f32,
};

pub const ring_width: f32 = 5;
pub const line_width: f32 = 3;

pub const Ring = struct {
    count: u32,
    radius: f32,
    offset: f32,
};

pub const heptagon: Ring = .{ .count = 7, .radius = 246, .offset = -std.math.pi / 2.0 };
pub const pentagram: Ring = .{ .count = 5, .radius = 114, .offset = 3 * std.math.pi / 2.0 + std.math.pi / 5.0 };

pub const theban = struct {
    pub const radius: f32 = 282;
    pub const size: f32 = 75;
    pub const offset: f32 = -std.math.pi / 2.0;
    pub const letters = [_][]const u8{ "n", "i", "l", "e", "m", "e", "o" };
};

pub const elements = struct {
    pub const radius: f32 = 145;
    pub const size: f32 = 45;
    pub const offset: f32 = 3 * std.math.pi / 2.0 + std.math.pi / 5.0;
    pub const names = [_][]const u8{ "fire", "water", "spirit", "air", "earth" };
};

pub fn ringPoint(ring: Ring, i: u32) [2]f32 {
    const a = 2 * std.math.pi * @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(ring.count)) + ring.offset;
    return .{ ring.radius * @cos(a), -ring.radius * @sin(a) };
}

pub fn circlePoint(count: u32, radius: f32, offset: f32, i: usize) [2]f32 {
    const a = 2 * std.math.pi * @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(count)) + offset;
    return .{ radius * @cos(a), -radius * @sin(a) };
}

pub fn starPoint(c: Constellation, i: usize) [2]f32 {
    const cs = @cos(c.angle);
    const sn = @sin(c.angle);
    const s = c.stars[i];
    const px = c.center[0] + c.px_per_degree * (s[0] * cs - s[1] * sn);
    const py = c.center[1] + c.px_per_degree * (s[0] * sn + s[1] * cs);
    return .{ px, -py };
}

pub const constellations = [_]Constellation{
    .{
        .center = .{ 615.2, -29.3 },
        .px_per_degree = 30.71,
        .angle = 13 * std.math.pi / 8.0,
        .script = "etruscan",
        .edges = &.{ .{ 0, 2 }, .{ 2, 4 }, .{ 4, 7 }, .{ 2, 3 }, .{ 4, 5 }, .{ 5, 6 }, .{ 6, 9 }, .{ 9, 8 }, .{ 0, 1 }, .{ 1, 10 }, .{ 10, 14 }, .{ 14, 13 }, .{ 13, 12 }, .{ 14, 11 } },
        .glyphs = &.{ "p", "a", "e", "t", "n", "i", "a", "s", "c", "h", "c", "e", "m", "i", "s" },
        .stars = &.{ .{ 4.74, -10.33 }, .{ -0.89, -5.73 }, .{ -1.28, -8.53 }, .{ -1.28, -10.13 }, .{ -7.31, -3.83 }, .{ -4.78, -0.93 }, .{ -3.42, 1.67 }, .{ -17.80, 2.87 }, .{ -12.75, 9.17 }, .{ -7.11, 7.77 }, .{ 2.99, -0.73 }, .{ 17.56, 2.87 }, .{ 10.57, 7.07 }, .{ 10.18, 4.87 }, .{ 10.57, 3.87 } },
    },
    .{
        .center = .{ -353.6, -302.6 },
        .px_per_degree = 26.46,
        .glyph_size = 20,
        .script = "brahmi",
        .edges = &.{ .{ 0, 1 }, .{ 1, 2 }, .{ 2, 3 }, .{ 3, 4 }, .{ 4, 0 }, .{ 3, 5 }, .{ 5, 6 }, .{ 6, 7 }, .{ 7, 8 }, .{ 8, 9 }, .{ 9, 10 }, .{ 10, 11 }, .{ 11, 12 }, .{ 12, 13 }, .{ 13, 14 }, .{ 14, 15 }, .{ 15, 16 }, .{ 16, 17 }, .{ 17, 18 }, .{ 18, 19 }, .{ 19, 20 }, .{ 20, 17 } },
        .glyphs = &.{ "ra", "o", "ma", "va", "pha", "ha", "a", "ta", "i", "va", "a", "sa", "ta", "o", "va", "ha", "a", "ta", "i", "a", "ma" },
        .stars = &.{ .{ 22.74, -7.16 }, .{ 20.30, -9.16 }, .{ 16.63, -8.66 }, .{ 17.12, -4.86 }, .{ 20.05, -4.06 }, .{ 12.47, -3.56 }, .{ 0.24, -2.86 }, .{ -3.18, -2.56 }, .{ -5.87, -2.86 }, .{ -9.78, -4.36 }, .{ -12.47, -4.96 }, .{ -15.41, -7.26 }, .{ -17.61, -7.66 }, .{ -13.45, -1.26 }, .{ -11.49, 1.64 }, .{ -10.03, 4.84 }, .{ -8.80, 8.74 }, .{ -5.14, 10.54 }, .{ -5.87, 14.14 }, .{ -7.09, 16.84 }, .{ -5.38, 19.64 } },
    },
    .{
        .center = .{ -601.6, 242.3 },
        .px_per_degree = 24.45,
        .script = "ogham",
        .edges = &.{ .{ 1, 0 }, .{ 0, 2 }, .{ 2, 3 }, .{ 3, 4 }, .{ 2, 5 }, .{ 5, 6 }, .{ 6, 7 }, .{ 7, 8 }, .{ 8, 9 }, .{ 9, 10 }, .{ 10, 11 }, .{ 11, 12 }, .{ 12, 13 }, .{ 13, 14 }, .{ 14, 15 } },
        .glyphs = &.{ "edad", "beith", "luis", "tinne", "ailm", "nion", "edad", "beith", "luis", "edad", "sail", "sail", "idad", "nion", "gort", "sail" },
        .stars = &.{ .{ 8.69, 12.36 }, .{ 7.19, 12.66 }, .{ 9.76, 9.56 }, .{ 9.98, 6.06 }, .{ 10.41, 2.96 }, .{ 5.26, 6.56 }, .{ 3.55, 5.76 }, .{ 2.05, 3.96 }, .{ -0.95, -2.14 }, .{ -1.38, -5.84 }, .{ -2.02, -10.24 }, .{ -5.67, -11.04 }, .{ -11.02, -10.84 }, .{ -13.38, -7.94 }, .{ -12.09, -6.84 }, .{ -10.38, -4.94 } },
    },
    .{
        .center = .{ -783.0, 393.0 },
        .px_per_degree = 28,
        .glyph_size = 26,
        .script = "linearb",
        .edges = &.{ .{ 0, 2 }, .{ 2, 1 }, .{ 1, 3 }, .{ 3, 0 }, .{ 3, 4 } },
        .glyphs = &.{ "wi", "ro", "po", "ra", "ka" },
        .stars = &.{ .{ 0.84, 3.44 }, .{ -3.36, -2.46 }, .{ -2.43, 4.44 }, .{ 2.24, -1.66 }, .{ 2.71, -3.76 } },
    },
    .{
        .center = .{ -349.7, -486.7 },
        .px_per_degree = 28,
        .angle = 9 * std.math.pi / 8.0 - 5.37 * std.math.pi / 180.0,
        .glyph_size = 26,
        .script = "inuktitut",
        .edges = &.{ .{ 0, 1 }, .{ 1, 2 }, .{ 2, 3 }, .{ 3, 4 }, .{ 4, 5 } },
        .glyphs = &.{ "ti", "ri", "ga", "ni", "a", "q" },
        .stars = &.{ .{ 9.42, -4.07 }, .{ 6.59, -0.80 }, .{ 0.97, -1.39 }, .{ -0.76, 2.29 }, .{ -3.90, 2.34 }, .{ -12.31, 1.64 } },
    },
    .{
        .center = .{ 566.4, -409.8 },
        .px_per_degree = 17.76,
        .angle = 5 * std.math.pi / 24.0 - 3 * std.math.pi / 180.0,
        .glyph_size = 26,
        .script = "runic",
        .edges = &.{ .{ 2, 0 }, .{ 0, 3 }, .{ 3, 4 }, .{ 4, 5 }, .{ 5, 6 }, .{ 6, 10 }, .{ 10, 1 }, .{ 4, 7 }, .{ 7, 11 }, .{ 7, 8 } },
        .glyphs = &.{ "isa", "jera", "raido", "gebo", "othala", "wunjo", "ehwaz", "laguz", "isa", "gebo", "mannaz", "laguz" },
        .stars = &.{ .{ -3.34, -0.32 }, .{ -15.39, 11.78 }, .{ -18.09, 4.31 }, .{ -1.59, -0.96 }, .{ 0.51, -1.20 }, .{ -0.23, 0.71 }, .{ -1.59, 2.35 }, .{ 5.08, -4.34 }, .{ 13.66, -7.80 }, .{ 8.24, 7.28 }, .{ -4.84, 6.13 }, .{ 4.48, -10.84 } },
    },
    .{
        .center = .{ 55, 410 },
        .px_per_degree = 16,
        .angle = -std.math.pi / 12.0,
        .glyph_size = 26,
        .script = "phoenician",
        .edges = &.{ .{ 8, 7 }, .{ 7, 4 }, .{ 4, 3 }, .{ 3, 1 }, .{ 1, 9 }, .{ 9, 0 }, .{ 1, 5 }, .{ 5, 2 }, .{ 5, 6 }, .{ 6, 12 }, .{ 12, 13 }, .{ 0, 14 }, .{ 14, 15 }, .{ 6, 10 }, .{ 10, 11 } },
        .glyphs = &.{ "yod", "nun", "gimel", "aleph", "het", "ayin", "dalet", "taw", "yod", "kaph", "samekh", "samekh", "dalet", "he", "ayin", "waw" },
        .stars = &.{ .{ -1.46, -9.92 }, .{ 9.42, -0.21 }, .{ 4.29, 12.20 }, .{ 14.87, 0.57 }, .{ 22.17, 3.00 }, .{ 5.94, 4.64 }, .{ -3.83, 0.64 }, .{ 23.37, 7.77 }, .{ 18.54, 9.97 }, .{ 2.37, -4.30 }, .{ -14.16, -4.76 }, .{ -20.93, -4.42 }, .{ -10.56, 2.78 }, .{ -21.71, 3.13 }, .{ -13.38, -9.03 }, .{ -14.93, -12.13 } },
    },
};
