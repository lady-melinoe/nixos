const std = @import("std");
const vk = @import("vulkan");
const Context = @import("Context.zig");
const shaders = @import("shaders");

const FullscreenPass = @This();

pub const max_push_bytes = 128;

layout: vk.PipelineLayout,
pipeline: vk.Pipeline,
format: vk.Format,

pub fn init(ctx: *const Context, fragment_spv: []const u8, format: vk.Format) !FullscreenPass {
    const dev = ctx.device;

    const vert = try createModule(ctx, shaders.fullscreen_vert);
    defer dev.destroyShaderModule(vert, null);
    const frag = try createModule(ctx, fragment_spv);
    defer dev.destroyShaderModule(frag, null);

    const push_range = [_]vk.PushConstantRange{.{
        .stage_flags = .{ .fragment = true },
        .offset = 0,
        .size = max_push_bytes,
    }};
    const layout = try dev.createPipelineLayout(&.{
        .push_constant_range_count = push_range.len,
        .p_push_constant_ranges = &push_range,
    }, null);
    errdefer dev.destroyPipelineLayout(layout, null);

    const stages = [_]vk.PipelineShaderStageCreateInfo{
        .{ .stage = .{ .vertex = true }, .module = vert, .p_name = "main" },
        .{ .stage = .{ .fragment = true }, .module = frag, .p_name = "main" },
    };
    const formats = [_]vk.Format{format};
    const rendering: vk.PipelineRenderingCreateInfo = .{
        .view_mask = 0,
        .color_attachment_count = formats.len,
        .p_color_attachment_formats = &formats,
        .depth_attachment_format = .undefined,
        .stencil_attachment_format = .undefined,
    };
    const blend_attachments = [_]vk.PipelineColorBlendAttachmentState{.{
        .blend_enable = .false,
        .src_color_blend_factor = .one,
        .dst_color_blend_factor = .zero,
        .color_blend_op = .add,
        .src_alpha_blend_factor = .one,
        .dst_alpha_blend_factor = .zero,
        .alpha_blend_op = .add,
        .color_write_mask = .{ .r = true, .g = true, .b = true, .a = true },
    }};
    const dynamic_states = [_]vk.DynamicState{ .viewport, .scissor };

    var pipeline: vk.Pipeline = undefined;
    _ = try dev.createGraphicsPipelines(.null, &.{.{
        .p_next = &rendering,
        .stage_count = stages.len,
        .p_stages = &stages,
        .p_vertex_input_state = &.{},
        .p_input_assembly_state = &.{ .topology = .triangle_list, .primitive_restart_enable = .false },
        .p_viewport_state = &.{ .viewport_count = 1, .scissor_count = 1 },
        .p_rasterization_state = &.{
            .depth_clamp_enable = .false,
            .rasterizer_discard_enable = .false,
            .polygon_mode = .fill,
            .cull_mode = .{},
            .front_face = .counter_clockwise,
            .depth_bias_enable = .false,
            .depth_bias_constant_factor = 0,
            .depth_bias_clamp = 0,
            .depth_bias_slope_factor = 0,
            .line_width = 1,
        },
        .p_multisample_state = &.{
            .rasterization_samples = .{ .@"1" = true },
            .sample_shading_enable = .false,
            .min_sample_shading = 1,
            .alpha_to_coverage_enable = .false,
            .alpha_to_one_enable = .false,
        },
        .p_color_blend_state = &.{
            .logic_op_enable = .false,
            .logic_op = .copy,
            .attachment_count = blend_attachments.len,
            .p_attachments = &blend_attachments,
            .blend_constants = .{ 0, 0, 0, 0 },
        },
        .p_dynamic_state = &.{ .dynamic_state_count = dynamic_states.len, .p_dynamic_states = &dynamic_states },
        .layout = layout,
        .subpass = 0,
        .base_pipeline_index = -1,
    }}, null, (&pipeline)[0..1]);

    return .{ .layout = layout, .pipeline = pipeline, .format = format };
}

pub fn deinit(pass: *FullscreenPass, ctx: *const Context) void {
    ctx.device.destroyPipeline(pass.pipeline, null);
    ctx.device.destroyPipelineLayout(pass.layout, null);
}

pub fn record(pass: *const FullscreenPass, cmd: vk.CommandBufferProxy, width: u32, height: u32, push: []const u8) void {
    std.debug.assert(push.len <= max_push_bytes);
    cmd.bindPipeline(.graphics, pass.pipeline);
    const viewport: vk.Viewport = .{
        .x = 0,
        .y = 0,
        .width = @floatFromInt(width),
        .height = @floatFromInt(height),
        .min_depth = 0,
        .max_depth = 1,
    };
    cmd.setViewport(0, &.{viewport});
    const scissor: vk.Rect2D = .{ .offset = .{ .x = 0, .y = 0 }, .extent = .{ .width = width, .height = height } };
    cmd.setScissor(0, &.{scissor});
    if (push.len > 0) cmd.pushConstants(pass.layout, .{ .fragment = true }, 0, @intCast(push.len), push.ptr);
    cmd.draw(3, 1, 0, 0);
}

pub fn createModule(ctx: *const Context, spv: []const u8) !vk.ShaderModule {
    if (spv.len % 4 != 0) return error.InvalidSpirv;
    const words = try ctx.gpa.alloc(u32, spv.len / 4);
    defer ctx.gpa.free(words);
    @memcpy(std.mem.sliceAsBytes(words), spv);
    return ctx.device.createShaderModule(&.{ .code_size = spv.len, .p_code = words.ptr }, null);
}
