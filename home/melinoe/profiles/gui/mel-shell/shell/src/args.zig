const std = @import("std");

const Args = @This();

init: std.process.Init,
list: []const [:0]const u8,

pub fn has(args: Args, i: usize) bool {
    return args.list.len > i;
}

pub fn get(args: Args, i: usize) ![:0]const u8 {
    if (!args.has(i)) return error.MissingArgument;
    return args.list[i];
}

pub fn float(args: Args, i: usize, default: f32) !f32 {
    return if (args.has(i)) std.fmt.parseFloat(f32, args.list[i]) else default;
}

pub fn int(args: Args, i: usize, default: u32) !u32 {
    return if (args.has(i)) std.fmt.parseInt(u32, args.list[i], 10) else default;
}

pub fn size(args: Args, i: usize) !struct { width: u32, height: u32 } {
    const text = try args.get(i);
    const x = std.mem.findScalar(u8, text, 'x') orelse return error.BadSize;
    return .{
        .width = try std.fmt.parseInt(u32, text[0..x], 10),
        .height = try std.fmt.parseInt(u32, text[x + 1 ..], 10),
    };
}

pub fn env(args: Args, name: []const u8) ?[]const u8 {
    return args.init.environ_map.get(name);
}

pub fn envFloat(args: Args, name: []const u8) !?f32 {
    return if (args.env(name)) |v| try std.fmt.parseFloat(f32, v) else null;
}

pub fn glyphDir(args: Args) []const u8 {
    return args.env("MEL_GLYPHS") orelse "assets/glyphs";
}

pub fn validation(args: Args) bool {
    return args.env("MEL_VK_VALIDATION") != null;
}
