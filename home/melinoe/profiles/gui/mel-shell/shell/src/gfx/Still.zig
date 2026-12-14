const std = @import("std");
const vk = @import("vulkan");
const Context = @import("Context.zig");
const FullscreenPass = @import("FullscreenPass.zig");

pub const format: vk.Format = .r16g16b16a16_sfloat;

pub const Image = struct {
    width: u32,
    height: u32,
    pixels: []f16,

    pub fn deinit(img: Image, gpa: std.mem.Allocator) void {
        gpa.free(img.pixels);
    }

    pub fn maxComponent(img: Image) f32 {
        var m: f32 = 0;
        var i: usize = 0;
        while (i < img.pixels.len) : (i += 4) {
            for (img.pixels[i .. i + 3]) |c| m = @max(m, @as(f32, c));
        }
        return m;
    }
};

pub fn render(ctx: *const Context, pass: *const FullscreenPass, width: u32, height: u32, push: []const u8) !Image {
    const dev = ctx.device;

    const image = try dev.createImage(&.{
        .image_type = .@"2d",
        .format = format,
        .extent = .{ .width = width, .height = height, .depth = 1 },
        .mip_levels = 1,
        .array_layers = 1,
        .samples = .{ .@"1" = true },
        .tiling = .optimal,
        .usage = .{ .color_attachment = true, .transfer_src = true },
        .sharing_mode = .exclusive,
        .initial_layout = .undefined,
    }, null);
    defer dev.destroyImage(image, null);
    const image_mem = try ctx.allocate(dev.getImageMemoryRequirements(image), .{ .device_local = true });
    defer dev.freeMemory(image_mem, null);
    try dev.bindImageMemory(image, image_mem, 0);

    const range: vk.ImageSubresourceRange = .{
        .aspect_mask = .{ .color = true },
        .base_mip_level = 0,
        .level_count = 1,
        .base_array_layer = 0,
        .layer_count = 1,
    };
    const view = try dev.createImageView(&.{
        .image = image,
        .view_type = .@"2d",
        .format = format,
        .components = .{ .r = .identity, .g = .identity, .b = .identity, .a = .identity },
        .subresource_range = range,
    }, null);
    defer dev.destroyImageView(view, null);

    const byte_len: u64 = @as(u64, width) * height * 8;
    const buffer = try dev.createBuffer(&.{
        .size = byte_len,
        .usage = .{ .transfer_dst = true },
        .sharing_mode = .exclusive,
    }, null);
    defer dev.destroyBuffer(buffer, null);
    const buffer_mem = try ctx.allocate(dev.getBufferMemoryRequirements(buffer), .{ .host_visible = true, .host_coherent = true });
    defer dev.freeMemory(buffer_mem, null);
    try dev.bindBufferMemory(buffer, buffer_mem, 0);

    const pool = try dev.createCommandPool(&.{ .queue_family_index = ctx.queue_family }, null);
    defer dev.destroyCommandPool(pool, null);
    var cmd_handle: vk.CommandBuffer = undefined;
    try dev.allocateCommandBuffers(&.{
        .command_pool = pool,
        .level = .primary,
        .command_buffer_count = 1,
    }, @ptrCast(&cmd_handle));
    const cmd = vk.CommandBufferProxy.init(cmd_handle, dev.wrapper);

    try cmd.beginCommandBuffer(&.{ .flags = .{ .one_time_submit = true } });

    transition(cmd, image, range, .undefined, .color_attachment_optimal, .{}, .{}, .{ .color_attachment_output = true }, .{ .color_attachment_write = true });

    const attachment = [_]vk.RenderingAttachmentInfo{.{
        .image_view = view,
        .image_layout = .color_attachment_optimal,
        .resolve_mode = .{},
        .resolve_image_layout = .undefined,
        .load_op = .clear,
        .store_op = .store,
        .clear_value = .{ .color = .{ .float_32 = .{ 0, 0, 0, 0 } } },
    }};
    cmd.beginRendering(&.{
        .render_area = .{ .offset = .{ .x = 0, .y = 0 }, .extent = .{ .width = width, .height = height } },
        .layer_count = 1,
        .view_mask = 0,
        .color_attachment_count = attachment.len,
        .p_color_attachments = &attachment,
    });
    pass.record(cmd, width, height, push);
    cmd.endRendering();

    transition(cmd, image, range, .color_attachment_optimal, .transfer_src_optimal, .{ .color_attachment_output = true }, .{ .color_attachment_write = true }, .{ .copy = true }, .{ .transfer_read = true });

    const region = [_]vk.BufferImageCopy{.{
        .buffer_offset = 0,
        .buffer_row_length = 0,
        .buffer_image_height = 0,
        .image_subresource = .{ .aspect_mask = .{ .color = true }, .mip_level = 0, .base_array_layer = 0, .layer_count = 1 },
        .image_offset = .{ .x = 0, .y = 0, .z = 0 },
        .image_extent = .{ .width = width, .height = height, .depth = 1 },
    }};
    cmd.copyImageToBuffer(image, .transfer_src_optimal, buffer, &region);

    const host_barrier = [_]vk.MemoryBarrier2{.{
        .src_stage_mask = .{ .copy = true },
        .src_access_mask = .{ .transfer_write = true },
        .dst_stage_mask = .{ .host = true },
        .dst_access_mask = .{ .host_read = true },
    }};
    cmd.pipelineBarrier2(&.{ .memory_barrier_count = host_barrier.len, .p_memory_barriers = &host_barrier });

    try cmd.endCommandBuffer();

    const fence = try dev.createFence(&.{}, null);
    defer dev.destroyFence(fence, null);
    const submit = [_]vk.SubmitInfo{.{
        .command_buffer_count = 1,
        .p_command_buffers = @ptrCast(&cmd_handle),
    }};
    try dev.queueSubmit(ctx.queue, &submit, fence);
    _ = try dev.waitForFences(&.{fence}, .true, std.math.maxInt(u64));

    const mapped = try dev.mapMemory(buffer_mem, 0, vk.WHOLE_SIZE, .{});
    defer dev.unmapMemory(buffer_mem);
    const src: [*]const f16 = @ptrCast(@alignCast(mapped.?));
    const pixels = try ctx.gpa.alloc(f16, @as(usize, width) * height * 4);
    @memcpy(pixels, src[0..pixels.len]);
    return .{ .width = width, .height = height, .pixels = pixels };
}

fn transition(
    cmd: vk.CommandBufferProxy,
    image: vk.Image,
    range: vk.ImageSubresourceRange,
    old: vk.ImageLayout,
    new: vk.ImageLayout,
    src_stage: vk.PipelineStageFlags2,
    src_access: vk.AccessFlags2,
    dst_stage: vk.PipelineStageFlags2,
    dst_access: vk.AccessFlags2,
) void {
    const barrier = [_]vk.ImageMemoryBarrier2{.{
        .src_stage_mask = src_stage,
        .src_access_mask = src_access,
        .dst_stage_mask = dst_stage,
        .dst_access_mask = dst_access,
        .old_layout = old,
        .new_layout = new,
        .src_queue_family_index = vk.QUEUE_FAMILY_IGNORED,
        .dst_queue_family_index = vk.QUEUE_FAMILY_IGNORED,
        .image = image,
        .subresource_range = range,
    }};
    cmd.pipelineBarrier2(&.{ .image_memory_barrier_count = barrier.len, .p_image_memory_barriers = &barrier });
}

pub fn writeRaw(io: std.Io, img: Image, path: []const u8) !void {
    const file = try std.Io.Dir.cwd().createFile(io, path, .{});
    defer file.close(io);
    var buf: [64 * 1024]u8 = undefined;
    var fw = file.writer(io, &buf);
    try fw.interface.writeAll(std.mem.sliceAsBytes(img.pixels));
    try fw.interface.flush();
}

pub fn writePreviewPpm(io: std.Io, img: Image, path: []const u8) !void {
    const file = try std.Io.Dir.cwd().createFile(io, path, .{});
    defer file.close(io);
    var buf: [64 * 1024]u8 = undefined;
    var fw = file.writer(io, &buf);
    const w = &fw.interface;
    try w.print("P6\n{d} {d}\n255\n", .{ img.width, img.height });
    var i: usize = 0;
    while (i < img.pixels.len) : (i += 4) {
        for (img.pixels[i .. i + 3]) |c| try w.writeByte(encodeSrgb8(@as(f32, c)));
    }
    try w.flush();
}

fn encodeSrgb8(linear: f32) u8 {
    const x = std.math.clamp(linear, 0, 1);
    const s = if (x <= 0.0031308) x * 12.92 else 1.055 * std.math.pow(f32, x, 1.0 / 2.4) - 0.055;
    return @intFromFloat(@round(s * 255));
}
