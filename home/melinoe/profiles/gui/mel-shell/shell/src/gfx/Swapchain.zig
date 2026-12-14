const std = @import("std");
const vk = @import("vulkan");
const Context = @import("Context.zig");

const Swapchain = @This();

const frames_in_flight = 2;

pub const Config = struct {
    extent: vk.Extent2D,
    format: vk.Format = .r16g16b16a16_sfloat,
    color_space: vk.ColorSpaceKHR = .srgb_nonlinear_khr,
    present_mode: vk.PresentModeKHR = .fifo_khr,
};

pub const Frame = struct {
    cmd: vk.CommandBufferProxy,
    image: vk.Image,
    view: vk.ImageView,
    image_index: u32,
    extent: vk.Extent2D,
};

const PerFrame = struct {
    cmd: vk.CommandBuffer,
    fence: vk.Fence,
    acquired: vk.Semaphore,
};

handle: vk.SwapchainKHR,
config: Config,
images: []vk.Image,
views: []vk.ImageView,
presentable: []vk.Semaphore,
pool: vk.CommandPool,
frames: [frames_in_flight]PerFrame,
frame_index: usize = 0,
current: ?u32 = null,

pub fn init(ctx: *const Context, surface: vk.SurfaceKHR, config: Config, old: vk.SwapchainKHR) !Swapchain {
    const dev = ctx.device;
    const gpa = ctx.gpa;

    if (try ctx.instance.getPhysicalDeviceSurfaceSupportKHR(ctx.pdev, ctx.queue_family, surface) != .true)
        return error.SurfaceNotPresentable;
    const caps = try ctx.instance.getPhysicalDeviceSurfaceCapabilitiesKHR(ctx.pdev, surface);
    if (!caps.supported_composite_alpha.pre_multiplied_khr) return error.NoPremultipliedAlpha;

    var image_count = @max(caps.min_image_count, 3);
    if (caps.max_image_count > 0) image_count = @min(image_count, caps.max_image_count);

    const handle = try dev.createSwapchainKHR(&.{
        .surface = surface,
        .min_image_count = image_count,
        .image_format = config.format,
        .image_color_space = config.color_space,
        .image_extent = config.extent,
        .image_array_layers = 1,
        .image_usage = .{ .color_attachment = true },
        .image_sharing_mode = .exclusive,
        .pre_transform = .{ .identity_khr = true },
        .composite_alpha = .{ .pre_multiplied_khr = true },
        .present_mode = config.present_mode,
        .clipped = .true,
        .old_swapchain = old,
    }, null);
    errdefer dev.destroySwapchainKHR(handle, null);

    const images = try dev.getSwapchainImagesAllocKHR(handle, gpa);
    errdefer gpa.free(images);

    const views = try gpa.alloc(vk.ImageView, images.len);
    errdefer gpa.free(views);
    const presentable = try gpa.alloc(vk.Semaphore, images.len);
    errdefer gpa.free(presentable);
    for (images, views, presentable) |image, *view, *sem| {
        view.* = try dev.createImageView(&.{
            .image = image,
            .view_type = .@"2d",
            .format = config.format,
            .components = .{ .r = .identity, .g = .identity, .b = .identity, .a = .identity },
            .subresource_range = color_range,
        }, null);
        sem.* = try dev.createSemaphore(&.{}, null);
    }

    const pool = try dev.createCommandPool(&.{
        .flags = .{ .reset_command_buffer = true },
        .queue_family_index = ctx.queue_family,
    }, null);
    var cmds: [frames_in_flight]vk.CommandBuffer = undefined;
    try dev.allocateCommandBuffers(&.{
        .command_pool = pool,
        .level = .primary,
        .command_buffer_count = frames_in_flight,
    }, &cmds);
    var frames: [frames_in_flight]PerFrame = undefined;
    for (&frames, cmds) |*f, cmd| {
        f.* = .{
            .cmd = cmd,
            .fence = try dev.createFence(&.{ .flags = .{ .signaled = true } }, null),
            .acquired = try dev.createSemaphore(&.{}, null),
        };
    }

    return .{
        .handle = handle,
        .config = config,
        .images = images,
        .views = views,
        .presentable = presentable,
        .pool = pool,
        .frames = frames,
    };
}

pub fn deinit(sc: *Swapchain, ctx: *const Context) void {
    const dev = ctx.device;
    var fences: [frames_in_flight]vk.Fence = undefined;
    for (sc.frames, &fences) |f, *fence| fence.* = f.fence;
    _ = dev.waitForFences(&fences, .true, std.math.maxInt(u64)) catch {};
    for (sc.frames) |f| {
        dev.destroyFence(f.fence, null);
        dev.destroySemaphore(f.acquired, null);
    }
    dev.destroyCommandPool(sc.pool, null);
    for (sc.views, sc.presentable) |view, sem| {
        dev.destroyImageView(view, null);
        dev.destroySemaphore(sem, null);
    }
    ctx.gpa.free(sc.views);
    ctx.gpa.free(sc.presentable);
    ctx.gpa.free(sc.images);
    dev.destroySwapchainKHR(sc.handle, null);
}

pub const color_range: vk.ImageSubresourceRange = .{
    .aspect_mask = .{ .color = true },
    .base_mip_level = 0,
    .level_count = 1,
    .base_array_layer = 0,
    .layer_count = 1,
};

pub fn begin(sc: *Swapchain, ctx: *const Context) !?Frame {
    const dev = ctx.device;
    const f = &sc.frames[sc.frame_index];
    _ = try dev.waitForFences(&.{f.fence}, .true, std.math.maxInt(u64));

    const acquired = dev.acquireNextImageKHR(sc.handle, std.math.maxInt(u64), f.acquired, .null) catch |err| switch (err) {
        error.OutOfDateKHR => return null,
        else => return err,
    };
    try dev.resetFences(&.{f.fence});

    const cmd = vk.CommandBufferProxy.init(f.cmd, dev.wrapper);
    try cmd.resetCommandBuffer(.{});
    try cmd.beginCommandBuffer(&.{ .flags = .{ .one_time_submit = true } });
    barrier(cmd, sc.images[acquired.image_index], .undefined, .color_attachment_optimal, .{ .color_attachment_output = true }, .{}, .{ .color_attachment_output = true }, .{ .color_attachment_write = true });

    sc.current = acquired.image_index;
    return .{
        .cmd = cmd,
        .image = sc.images[acquired.image_index],
        .view = sc.views[acquired.image_index],
        .image_index = acquired.image_index,
        .extent = sc.config.extent,
    };
}

pub fn beginRendering(frame: Frame, clear: [4]f32) void {
    const attachment = [_]vk.RenderingAttachmentInfo{.{
        .image_view = frame.view,
        .image_layout = .color_attachment_optimal,
        .resolve_mode = .{},
        .resolve_image_layout = .undefined,
        .load_op = .clear,
        .store_op = .store,
        .clear_value = .{ .color = .{ .float_32 = clear } },
    }};
    frame.cmd.beginRendering(&.{
        .render_area = .{ .offset = .{ .x = 0, .y = 0 }, .extent = frame.extent },
        .layer_count = 1,
        .view_mask = 0,
        .color_attachment_count = attachment.len,
        .p_color_attachments = &attachment,
    });
}

pub const PresentResult = enum { ok, recreate };

pub fn end(sc: *Swapchain, ctx: *const Context, frame: Frame) !PresentResult {
    const dev = ctx.device;
    const f = &sc.frames[sc.frame_index];
    sc.frame_index = (sc.frame_index + 1) % frames_in_flight;
    sc.current = null;

    barrier(frame.cmd, frame.image, .color_attachment_optimal, .present_src_khr, .{ .color_attachment_output = true }, .{ .color_attachment_write = true }, .{}, .{});
    try frame.cmd.endCommandBuffer();

    const wait_stage = [_]vk.PipelineStageFlags{.{ .color_attachment_output = true }};
    const submit = [_]vk.SubmitInfo{.{
        .wait_semaphore_count = 1,
        .p_wait_semaphores = &.{f.acquired},
        .p_wait_dst_stage_mask = &wait_stage,
        .command_buffer_count = 1,
        .p_command_buffers = &.{f.cmd},
        .signal_semaphore_count = 1,
        .p_signal_semaphores = &.{sc.presentable[frame.image_index]},
    }};
    try dev.queueSubmit(ctx.queue, &submit, f.fence);

    const result = dev.queuePresentKHR(ctx.queue, &.{
        .wait_semaphore_count = 1,
        .p_wait_semaphores = &.{sc.presentable[frame.image_index]},
        .swapchain_count = 1,
        .p_swapchains = &.{sc.handle},
        .p_image_indices = &.{frame.image_index},
    }) catch |err| switch (err) {
        error.OutOfDateKHR => return .recreate,
        else => return err,
    };
    return if (result == .suboptimal_khr) .recreate else .ok;
}

pub fn barrier(
    cmd: vk.CommandBufferProxy,
    image: vk.Image,
    old: vk.ImageLayout,
    new: vk.ImageLayout,
    src_stage: vk.PipelineStageFlags2,
    src_access: vk.AccessFlags2,
    dst_stage: vk.PipelineStageFlags2,
    dst_access: vk.AccessFlags2,
) void {
    const b = [_]vk.ImageMemoryBarrier2{.{
        .src_stage_mask = src_stage,
        .src_access_mask = src_access,
        .dst_stage_mask = dst_stage,
        .dst_access_mask = dst_access,
        .old_layout = old,
        .new_layout = new,
        .src_queue_family_index = vk.QUEUE_FAMILY_IGNORED,
        .dst_queue_family_index = vk.QUEUE_FAMILY_IGNORED,
        .image = image,
        .subresource_range = color_range,
    }};
    cmd.pipelineBarrier2(&.{ .image_memory_barrier_count = b.len, .p_image_memory_barriers = &b });
}
