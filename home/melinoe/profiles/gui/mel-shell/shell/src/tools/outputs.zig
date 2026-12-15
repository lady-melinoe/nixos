const std = @import("std");
const Loop = @import("../Loop.zig");
const Client = @import("../wl/Client.zig");

fn added(_: *anyopaque, o: *Client.Output) void {
    std.debug.print("+ {s}: {d}x{d} @ {d}.{d:0>3} Hz, scale {d}, \"{s}\"\n", .{
        o.name, o.width, o.height, @as(u32, @intCast(@divTrunc(o.refresh_mhz, 1000))), @as(u32, @intCast(@mod(o.refresh_mhz, 1000))), o.scale, o.description,
    });
}

fn removed(_: *anyopaque, o: *Client.Output) void {
    std.debug.print("- {s}\n", .{o.name});
}

pub fn run(gpa: std.mem.Allocator) !void {
    var loop = try Loop.init();
    defer loop.deinit();
    const client = try Client.create(gpa);
    defer client.destroy();
    var dummy: u8 = 0;
    for (client.outputs.items) |o| if (o.ready) added(&dummy, o);
    client.listener = .{ .ctx = &dummy, .output_added = added, .output_removed = removed };
    try client.attach(&loop);
    try loop.run();
}
