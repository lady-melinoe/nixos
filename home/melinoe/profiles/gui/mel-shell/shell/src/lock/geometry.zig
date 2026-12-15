const std = @import("std");
const layout = @import("layout.zig");

const centre_reach = 50;
const element_reach = 32;
const gap_step: f32 = 10;

fn fromCentre(size: [2]u32, pos: [2]f64) [2]f64 {
    return .{
        pos[0] - @as(f64, @floatFromInt(size[0])) / 2,
        pos[1] - @as(f64, @floatFromInt(size[1])) / 2,
    };
}

pub fn centreHit(size: [2]u32, start: [2]f64, pos: [2]f64) bool {
    const from = fromCentre(size, start);
    if (@abs(from[0]) > centre_reach or @abs(from[1]) > centre_reach) return false;
    const at = fromCentre(size, pos);
    return inPentagon(at[0], -at[1]);
}

fn inPentagon(dx: f64, dy: f64) bool {
    const apothem = 114 * @cos(2 * std.math.pi / 5.0);
    for (0..5) |k| {
        const a = 2 * std.math.pi * @as(f64, @floatFromInt(k)) / 5 + 3 * std.math.pi / 2.0 + std.math.pi / 5.0;
        if (dx * @cos(a) + dy * @sin(a) > apothem) return false;
    }
    return true;
}

pub fn elementAt(size: [2]u32, pos: [2]f64) ?usize {
    const from = fromCentre(size, pos);
    for (0..layout.elements.names.len) |i| {
        const at = layout.circlePoint(5, layout.elements.radius, layout.elements.offset, i);
        if (@abs(from[0] - at[0]) <= element_reach and @abs(from[1] - at[1]) <= element_reach) return i;
    }
    return null;
}

fn snapGap(gap: f32, opening: bool) f32 {
    if (gap <= 0 and !opening) return 0;
    return (@floor(@max(gap, 0) / gap_step) + 1) * gap_step;
}

pub const Doors = struct {
    left_w: i32,
    right_x: i32,
    rects: [2][4]i32,
};

pub fn doors(size: [2]u32, progress: f32, opening: bool) Doors {
    const lw: f32 = @floatFromInt(size[0]);
    const lw_i: i32 = @intCast(size[0]);
    const lh: i32 = @intCast(size[1]);
    const half = @floor(lw / 2);
    const p = if (progress > 0) std.math.clamp(progress, 0, 1) else 0;
    const left_end = half * p;
    const right_start = lw - (lw - half) * p;
    const left_w: i32 = @intFromFloat(@max(0, half - snapGap(half - left_end, opening)));
    const right_x: i32 = @intFromFloat(@min(lw, half + snapGap(right_start - half, opening)));
    return .{ .left_w = left_w, .right_x = right_x, .rects = .{ .{ 0, 0, left_w, lh }, .{ right_x, 0, lw_i - right_x, lh } } };
}
