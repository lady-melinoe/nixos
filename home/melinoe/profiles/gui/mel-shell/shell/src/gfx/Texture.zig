const std = @import("std");
const vk = @import("vulkan");
const Context = @import("Context.zig");

const Texture = @This();

image: vk.Image,
memory: vk.DeviceMemory,
view: vk.ImageView,
format: vk.Format,
width: u32,
height: u32,
mips: u32,
layers: u32,

pub const Options = struct {
    width: u32,
    height: u32,
    format: vk.Format,
    mips: u32 = 1,
    layers: u32 = 1,
    render_target: bool = false,
    readback: bool = false,
};

pub fn mipCount(width: u32, height: u32) u32 {
    return std.math.log2_int(u32, @max(width, height, 1)) + 1;
}

pub fn create(ctx: *const Context, options: Options) !Texture {
    const dev = ctx.device;
    const image = try dev.createImage(&.{
        .image_type = .@"2d",
        .format = options.format,
        .extent = .{ .width = options.width, .height = options.height, .depth = 1 },
        .mip_levels = options.mips,
        .array_layers = options.layers,
        .samples = .{ .@"1" = true },
        .tiling = .optimal,
        .usage = .{
            .sampled = true,
            .transfer_dst = true,
            .transfer_src = options.mips > 1 or options.readback,
            .color_attachment = options.render_target,
        },
        .sharing_mode = .exclusive,
        .initial_layout = .undefined,
    }, null);
    errdefer dev.destroyImage(image, null);
    const memory = try ctx.allocate(dev.getImageMemoryRequirements(image), .{ .device_local = true });
    errdefer dev.freeMemory(memory, null);
    try dev.bindImageMemory(image, memory, 0);
    const view = try dev.createImageView(&.{
        .image = image,
        .view_type = if (options.layers > 1) .@"2d_array" else .@"2d",
        .format = options.format,
        .components = .{ .r = .identity, .g = .identity, .b = .identity, .a = .identity },
        .subresource_range = .{
            .aspect_mask = .{ .color = true },
            .base_mip_level = 0,
            .level_count = options.mips,
            .base_array_layer = 0,
            .layer_count = options.layers,
        },
    }, null);
    return .{
        .image = image,
        .memory = memory,
        .view = view,
        .format = options.format,
        .width = options.width,
        .height = options.height,
        .mips = options.mips,
        .layers = options.layers,
    };
}

pub fn destroy(tex: *Texture, ctx: *const Context) void {
    ctx.device.destroyImageView(tex.view, null);
    ctx.device.destroyImage(tex.image, null);
    ctx.device.freeMemory(tex.memory, null);
    tex.* = undefined;
}

pub fn range(tex: *const Texture, base_mip: u32, mip_count: u32) vk.ImageSubresourceRange {
    return .{
        .aspect_mask = .{ .color = true },
        .base_mip_level = base_mip,
        .level_count = mip_count,
        .base_array_layer = 0,
        .layer_count = tex.layers,
    };
}

pub fn barrier(cmd: vk.CommandBufferProxy, image: vk.Image, sub: vk.ImageSubresourceRange, old: vk.ImageLayout, new: vk.ImageLayout) void {
    const b: vk.ImageMemoryBarrier2 = .{
        .src_stage_mask = .{ .all_commands = true },
        .src_access_mask = .{ .memory_write = true },
        .dst_stage_mask = .{ .all_commands = true },
        .dst_access_mask = .{ .memory_read = true, .memory_write = true },
        .old_layout = old,
        .new_layout = new,
        .src_queue_family_index = vk.QUEUE_FAMILY_IGNORED,
        .dst_queue_family_index = vk.QUEUE_FAMILY_IGNORED,
        .image = image,
        .subresource_range = sub,
    };
    cmd.pipelineBarrier2(&.{ .image_memory_barrier_count = 1, .p_image_memory_barriers = (&b)[0..1] });
}

pub fn transition(tex: *const Texture, cmd: vk.CommandBufferProxy, old: vk.ImageLayout, new: vk.ImageLayout) void {
    barrier(cmd, tex.image, tex.range(0, tex.mips), old, new);
}

pub const OneShot = struct {
    ctx: *const Context,
    pool: vk.CommandPool,
    cmd: vk.CommandBufferProxy,
    staging: std.ArrayList(Staging) = .empty,

    const Staging = struct { buffer: vk.Buffer, memory: vk.DeviceMemory };

    pub fn begin(ctx: *const Context) !OneShot {
        const dev = ctx.device;
        const pool = try dev.createCommandPool(&.{ .flags = .{ .transient = true }, .queue_family_index = ctx.queue_family }, null);
        errdefer dev.destroyCommandPool(pool, null);
        var handle: vk.CommandBuffer = undefined;
        try dev.allocateCommandBuffers(&.{ .command_pool = pool, .level = .primary, .command_buffer_count = 1 }, (&handle)[0..1]);
        const cmd = vk.CommandBufferProxy.init(handle, dev.wrapper);
        try cmd.beginCommandBuffer(&.{ .flags = .{ .one_time_submit = true } });
        return .{ .ctx = ctx, .pool = pool, .cmd = cmd };
    }

    pub fn stage(shot: *OneShot, bytes: []const u8) !vk.Buffer {
        const dev = shot.ctx.device;
        const buffer = try dev.createBuffer(&.{ .size = bytes.len, .usage = .{ .transfer_src = true, .transfer_dst = true, .vertex_buffer = true }, .sharing_mode = .exclusive }, null);
        errdefer dev.destroyBuffer(buffer, null);
        const memory = try shot.ctx.allocate(dev.getBufferMemoryRequirements(buffer), .{ .host_visible = true, .host_coherent = true });
        errdefer dev.freeMemory(memory, null);
        try dev.bindBufferMemory(buffer, memory, 0);
        if (bytes.len > 0) {
            const mapped: [*]u8 = @ptrCast((try dev.mapMemory(memory, 0, vk.WHOLE_SIZE, .{})).?);
            @memcpy(mapped[0..bytes.len], bytes);
            dev.unmapMemory(memory);
        }
        try shot.staging.append(shot.ctx.gpa, .{ .buffer = buffer, .memory = memory });
        return buffer;
    }

    pub fn finish(shot: *OneShot) !void {
        const dev = shot.ctx.device;
        defer {
            for (shot.staging.items) |s| {
                dev.destroyBuffer(s.buffer, null);
                dev.freeMemory(s.memory, null);
            }
            shot.staging.deinit(shot.ctx.gpa);
            dev.destroyCommandPool(shot.pool, null);
        }
        try shot.cmd.endCommandBuffer();
        const fence = try dev.createFence(&.{}, null);
        defer dev.destroyFence(fence, null);
        const submit: vk.SubmitInfo = .{
            .command_buffer_count = 1,
            .p_command_buffers = (&shot.cmd.handle)[0..1],
        };
        try dev.queueSubmit(shot.ctx.queue, &.{submit}, fence);
        _ = try dev.waitForFences(&.{fence}, .true, std.math.maxInt(u64));
    }
};

pub fn upload(tex: *const Texture, shot: *OneShot, layer_bytes: []const []const u8) !void {
    const cmd = shot.cmd;
    tex.transition(cmd, .undefined, .transfer_dst_optimal);
    for (layer_bytes, 0..) |bytes, layer| {
        const buffer = try shot.stage(bytes);
        const region: vk.BufferImageCopy = .{
            .buffer_offset = 0,
            .buffer_row_length = 0,
            .buffer_image_height = 0,
            .image_subresource = .{ .aspect_mask = .{ .color = true }, .mip_level = 0, .base_array_layer = @intCast(layer), .layer_count = 1 },
            .image_offset = .{ .x = 0, .y = 0, .z = 0 },
            .image_extent = .{ .width = tex.width, .height = tex.height, .depth = 1 },
        };
        cmd.copyBufferToImage(buffer, tex.image, .transfer_dst_optimal, &.{region});
    }
    var w: i32 = @intCast(tex.width);
    var h: i32 = @intCast(tex.height);
    var level: u32 = 1;
    while (level < tex.mips) : (level += 1) {
        barrier(cmd, tex.image, tex.range(level - 1, 1), .transfer_dst_optimal, .transfer_src_optimal);
        const nw = @max(1, @divTrunc(w, 2));
        const nh = @max(1, @divTrunc(h, 2));
        const blit: vk.ImageBlit = .{
            .src_subresource = .{ .aspect_mask = .{ .color = true }, .mip_level = level - 1, .base_array_layer = 0, .layer_count = tex.layers },
            .src_offsets = .{ .{ .x = 0, .y = 0, .z = 0 }, .{ .x = w, .y = h, .z = 1 } },
            .dst_subresource = .{ .aspect_mask = .{ .color = true }, .mip_level = level, .base_array_layer = 0, .layer_count = tex.layers },
            .dst_offsets = .{ .{ .x = 0, .y = 0, .z = 0 }, .{ .x = nw, .y = nh, .z = 1 } },
        };
        cmd.blitImage(tex.image, .transfer_src_optimal, tex.image, .transfer_dst_optimal, &.{blit}, .linear);
        barrier(cmd, tex.image, tex.range(level - 1, 1), .transfer_src_optimal, .shader_read_only_optimal);
        w = nw;
        h = nh;
    }
    barrier(cmd, tex.image, tex.range(tex.mips - 1, 1), .transfer_dst_optimal, .shader_read_only_optimal);
}

pub fn readback(tex: *const Texture, ctx: *const Context, layout: vk.ImageLayout) ![]f16 {
    std.debug.assert(tex.format == .r16g16b16a16_sfloat);
    const len = @as(usize, tex.width) * tex.height * 4;
    var shot = try OneShot.begin(ctx);
    const dev = ctx.device;
    const buf = try dev.createBuffer(&.{ .size = len * 2, .usage = .{ .transfer_dst = true }, .sharing_mode = .exclusive }, null);
    defer dev.destroyBuffer(buf, null);
    const mem = try ctx.allocate(dev.getBufferMemoryRequirements(buf), .{ .host_visible = true, .host_coherent = true });
    defer dev.freeMemory(mem, null);
    try dev.bindBufferMemory(buf, mem, 0);
    barrier(shot.cmd, tex.image, tex.range(0, 1), layout, .transfer_src_optimal);
    shot.cmd.copyImageToBuffer(tex.image, .transfer_src_optimal, buf, &.{.{
        .buffer_offset = 0,
        .buffer_row_length = 0,
        .buffer_image_height = 0,
        .image_subresource = .{ .aspect_mask = .{ .color = true }, .mip_level = 0, .base_array_layer = 0, .layer_count = 1 },
        .image_offset = .{ .x = 0, .y = 0, .z = 0 },
        .image_extent = .{ .width = tex.width, .height = tex.height, .depth = 1 },
    }});
    const host: vk.MemoryBarrier2 = .{
        .src_stage_mask = .{ .all_commands = true },
        .src_access_mask = .{ .memory_write = true },
        .dst_stage_mask = .{ .host = true },
        .dst_access_mask = .{ .host_read = true },
    };
    shot.cmd.pipelineBarrier2(&.{ .memory_barrier_count = 1, .p_memory_barriers = (&host)[0..1] });
    try shot.finish();
    const mapped: [*]const f16 = @ptrCast(@alignCast((try dev.mapMemory(mem, 0, vk.WHOLE_SIZE, .{})).?));
    defer dev.unmapMemory(mem);
    const pixels = try ctx.gpa.alloc(f16, len);
    @memcpy(pixels, mapped[0..len]);
    return pixels;
}
