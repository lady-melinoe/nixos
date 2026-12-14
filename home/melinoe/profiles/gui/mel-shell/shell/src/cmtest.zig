const std = @import("std");
const vk = @import("vulkan");
const Client = @import("wl/Client.zig");
const Context = @import("gfx/Context.zig");
const Swapchain = @import("gfx/Swapchain.zig");

pub fn run(gpa: std.mem.Allocator, color_space: vk.ColorSpaceKHR, claim_first: bool) !void {
    const client = try Client.create(gpa);
    defer client.destroy();
    const cm = client.color_manager orelse return error.NoColorManager;

    var ctx = try Context.init(gpa, .{});
    defer ctx.deinit();

    const surface = try client.compositor.?.createSurface();
    defer surface.destroy();

    const ours = if (claim_first) try cm.getSurface(surface) else null;
    defer if (ours) |o| o.destroy();

    const vk_surface = try ctx.instance.createWaylandSurfaceKHR(&.{
        .display = @ptrCast(client.display),
        .surface = @ptrCast(surface),
    }, null);
    defer ctx.instance.destroySurfaceKHR(vk_surface, null);

    var sc = try Swapchain.init(&ctx, vk_surface, .{
        .extent = .{ .width = 64, .height = 64 },
        .color_space = color_space,
    }, .null);
    defer sc.deinit(&ctx);

    const late = if (!claim_first) try cm.getSurface(surface) else null;
    defer if (late) |o| o.destroy();

    const rt = client.display.roundtrip();
    std.debug.print("colorspace {t}, ours {s}: roundtrip {t}, display error {d}\n", .{
        color_space, if (claim_first) "before swapchain" else "after swapchain", rt, client.display.getError(),
    });
}
