const std = @import("std");

pub const Image = struct {
    width: u32,
    height: u32,
    pixels: []u8,

    pub fn deinit(img: Image, gpa: std.mem.Allocator) void {
        gpa.free(img.pixels);
    }
};

const signature = "\x89PNG\r\n\x1a\n";

pub fn load(gpa: std.mem.Allocator, io: std.Io, path: []const u8) !Image {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(256 << 20));
    defer gpa.free(bytes);
    return decode(gpa, bytes);
}

pub fn decode(gpa: std.mem.Allocator, bytes: []const u8) !Image {
    if (bytes.len < 8 or !std.mem.eql(u8, bytes[0..8], signature)) return error.NotPng;

    var width: u32 = 0;
    var height: u32 = 0;
    var color_type: u8 = 0;
    var palette: [256][4]u8 = @splat(.{ 0, 0, 0, 255 });
    var idat: std.ArrayList(u8) = .empty;
    defer idat.deinit(gpa);

    var pos: usize = 8;
    while (pos + 12 <= bytes.len) {
        const len = std.mem.readInt(u32, bytes[pos..][0..4], .big);
        const kind = bytes[pos + 4 ..][0..4];
        if (pos + 12 + len > bytes.len) return error.Truncated;
        const data = bytes[pos + 8 ..][0..len];
        pos += 12 + len;
        if (std.mem.eql(u8, kind, "IHDR")) {
            if (len < 13) return error.BadHeader;
            width = std.mem.readInt(u32, data[0..4], .big);
            height = std.mem.readInt(u32, data[4..8], .big);
            const depth = data[8];
            color_type = data[9];
            if (depth != 8) return error.UnsupportedDepth;
            if (data[12] != 0) return error.UnsupportedInterlace;
        } else if (std.mem.eql(u8, kind, "PLTE")) {
            for (0..len / 3) |i| palette[i] = .{ data[i * 3], data[i * 3 + 1], data[i * 3 + 2], 255 };
        } else if (std.mem.eql(u8, kind, "tRNS")) {
            if (color_type == 3) for (data, 0..) |a, i| {
                palette[i][3] = a;
            };
        } else if (std.mem.eql(u8, kind, "IDAT")) {
            try idat.appendSlice(gpa, data);
        } else if (std.mem.eql(u8, kind, "IEND")) break;
    }
    if (width == 0 or height == 0) return error.BadHeader;

    const channels: usize = switch (color_type) {
        0 => 1,
        2 => 3,
        3 => 1,
        4 => 2,
        6 => 4,
        else => return error.UnsupportedColorType,
    };
    const stride = width * channels;
    const raw_len = (stride + 1) * height;

    var input: std.Io.Reader = .fixed(idat.items);
    var window: [std.compress.flate.max_window_len]u8 = undefined;
    var inflate: std.compress.flate.Decompress = .init(&input, .zlib, &window);
    const raw = try gpa.alloc(u8, raw_len);
    defer gpa.free(raw);
    try inflate.reader.readSliceAll(raw);

    const rows = try gpa.alloc(u8, stride * height);
    defer gpa.free(rows);
    var prev: []const u8 = &.{};
    for (0..height) |y| {
        const filter = raw[y * (stride + 1)];
        const src = raw[y * (stride + 1) + 1 ..][0..stride];
        const dst = rows[y * stride ..][0..stride];
        for (dst, src, 0..) |*d, s, i| {
            const a: u8 = if (i >= channels) dst[i - channels] else 0;
            const b: u8 = if (prev.len > 0) prev[i] else 0;
            const c: u8 = if (prev.len > 0 and i >= channels) prev[i - channels] else 0;
            d.* = s +% switch (filter) {
                0 => 0,
                1 => a,
                2 => b,
                3 => @as(u8, @intCast((@as(u16, a) + b) / 2)),
                4 => paeth(a, b, c),
                else => return error.BadFilter,
            };
        }
        prev = dst;
    }

    const pixels = try gpa.alloc(u8, @as(usize, width) * height * 4);
    errdefer gpa.free(pixels);
    for (0..@as(usize, width) * height) |i| {
        const s = rows[i * channels ..][0..channels];
        pixels[i * 4 ..][0..4].* = switch (color_type) {
            0 => .{ s[0], s[0], s[0], 255 },
            2 => .{ s[0], s[1], s[2], 255 },
            3 => palette[s[0]],
            4 => .{ s[0], s[0], s[0], s[1] },
            else => s[0..4].*,
        };
    }
    return .{ .width = width, .height = height, .pixels = pixels };
}

fn paeth(a: u8, b: u8, c: u8) u8 {
    const p = @as(i16, a) + b - c;
    const pa = @abs(p - a);
    const pb = @abs(p - b);
    const pc = @abs(p - c);
    if (pa <= pb and pa <= pc) return a;
    if (pb <= pc) return b;
    return c;
}
