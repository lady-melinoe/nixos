const std = @import("std");
const vk = @import("vulkan");
const Context = @import("Context.zig");
const FullscreenPass = @import("FullscreenPass.zig");
const shaders = @import("shaders");

const Pass = @This();

pub const max_push_bytes = 256;
pub const max_textures = 8;

pub const Blend = enum { none, premultiplied, max };

pub const Instance = struct {
    stride: u32,
    attributes: []const vk.VertexInputAttributeDescription,
};

pub const Options = struct {
    vertex: []const u8 = shaders.fullscreen_vert,
    fragment: []const u8,
    format: vk.Format,
    textures: u32 = 0,
    sampler: vk.Sampler = .null,
    blend: Blend = .none,
    instance: ?Instance = null,
};

set_layout: vk.DescriptorSetLayout,
layout: vk.PipelineLayout,
pipeline: vk.Pipeline,
textures: u32,
sampler: vk.Sampler,

pub fn init(ctx: *const Context, options: Options) !Pass {
    const dev = ctx.device;
    std.debug.assert(options.textures <= max_textures);

    const vert = try FullscreenPass.createModule(ctx, options.vertex);
    defer dev.destroyShaderModule(vert, null);
    const frag = try FullscreenPass.createModule(ctx, options.fragment);
    defer dev.destroyShaderModule(frag, null);

    var immutable: [max_textures]vk.Sampler = @splat(options.sampler);
    var bindings: [max_textures]vk.DescriptorSetLayoutBinding = undefined;
    for (bindings[0..options.textures], 0..) |*b, i| b.* = .{
        .binding = @intCast(i),
        .descriptor_type = .combined_image_sampler,
        .descriptor_count = 1,
        .stage_flags = .{ .fragment = true },
        .p_immutable_samplers = (&immutable[i])[0..1],
    };
    const set_layout = try dev.createDescriptorSetLayout(&.{
        .flags = .{ .push_descriptor = true },
        .binding_count = options.textures,
        .p_bindings = &bindings,
    }, null);
    errdefer dev.destroyDescriptorSetLayout(set_layout, null);

    const push_range = [_]vk.PushConstantRange{.{
        .stage_flags = .{ .vertex = true, .fragment = true },
        .offset = 0,
        .size = max_push_bytes,
    }};
    const set_layouts = [_]vk.DescriptorSetLayout{set_layout};
    const layout = try dev.createPipelineLayout(&.{
        .set_layout_count = set_layouts.len,
        .p_set_layouts = &set_layouts,
        .push_constant_range_count = push_range.len,
        .p_push_constant_ranges = &push_range,
    }, null);
    errdefer dev.destroyPipelineLayout(layout, null);

    const stages = [_]vk.PipelineShaderStageCreateInfo{
        .{ .stage = .{ .vertex = true }, .module = vert, .p_name = "main" },
        .{ .stage = .{ .fragment = true }, .module = frag, .p_name = "main" },
    };
    const formats = [_]vk.Format{options.format};
    const rendering: vk.PipelineRenderingCreateInfo = .{
        .view_mask = 0,
        .color_attachment_count = formats.len,
        .p_color_attachment_formats = &formats,
        .depth_attachment_format = .undefined,
        .stencil_attachment_format = .undefined,
    };
    const blend_attachments = [_]vk.PipelineColorBlendAttachmentState{switch (options.blend) {
        .none => .{
            .blend_enable = .false,
            .src_color_blend_factor = .one,
            .dst_color_blend_factor = .zero,
            .color_blend_op = .add,
            .src_alpha_blend_factor = .one,
            .dst_alpha_blend_factor = .zero,
            .alpha_blend_op = .add,
            .color_write_mask = .{ .r = true, .g = true, .b = true, .a = true },
        },
        .premultiplied => .{
            .blend_enable = .true,
            .src_color_blend_factor = .one,
            .dst_color_blend_factor = .one_minus_src_alpha,
            .color_blend_op = .add,
            .src_alpha_blend_factor = .one,
            .dst_alpha_blend_factor = .one_minus_src_alpha,
            .alpha_blend_op = .add,
            .color_write_mask = .{ .r = true, .g = true, .b = true, .a = true },
        },
        .max => .{
            .blend_enable = .true,
            .src_color_blend_factor = .one,
            .dst_color_blend_factor = .one,
            .color_blend_op = .max,
            .src_alpha_blend_factor = .one,
            .dst_alpha_blend_factor = .one,
            .alpha_blend_op = .max,
            .color_write_mask = .{ .r = true, .g = true, .b = true, .a = true },
        },
    }};
    const dynamic_states = [_]vk.DynamicState{ .viewport, .scissor };

    var binding_desc: [1]vk.VertexInputBindingDescription = undefined;
    var vertex_input: vk.PipelineVertexInputStateCreateInfo = .{};
    if (options.instance) |inst| {
        binding_desc[0] = .{ .binding = 0, .stride = inst.stride, .input_rate = .instance };
        vertex_input = .{
            .vertex_binding_description_count = 1,
            .p_vertex_binding_descriptions = &binding_desc,
            .vertex_attribute_description_count = @intCast(inst.attributes.len),
            .p_vertex_attribute_descriptions = inst.attributes.ptr,
        };
    }

    var pipeline: vk.Pipeline = undefined;
    _ = try dev.createGraphicsPipelines(.null, &.{.{
        .p_next = &rendering,
        .stage_count = stages.len,
        .p_stages = &stages,
        .p_vertex_input_state = &vertex_input,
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

    return .{ .set_layout = set_layout, .layout = layout, .pipeline = pipeline, .textures = options.textures, .sampler = options.sampler };
}

pub fn deinit(pass: *Pass, ctx: *const Context) void {
    ctx.device.destroyPipeline(pass.pipeline, null);
    ctx.device.destroyPipelineLayout(pass.layout, null);
    ctx.device.destroyDescriptorSetLayout(pass.set_layout, null);
}

pub fn bind(pass: *const Pass, cmd: vk.CommandBufferProxy, width: u32, height: u32, views: []const vk.ImageView, push: []const u8) void {
    std.debug.assert(views.len == pass.textures);
    std.debug.assert(push.len <= max_push_bytes);
    cmd.bindPipeline(.graphics, pass.pipeline);
    cmd.setViewport(0, &.{.{ .x = 0, .y = 0, .width = @floatFromInt(width), .height = @floatFromInt(height), .min_depth = 0, .max_depth = 1 }});
    cmd.setScissor(0, &.{.{ .offset = .{ .x = 0, .y = 0 }, .extent = .{ .width = width, .height = height } }});
    if (views.len > 0) {
        var infos: [max_textures]vk.DescriptorImageInfo = undefined;
        var writes: [max_textures]vk.WriteDescriptorSet = undefined;
        for (views, 0..) |view, i| {
            infos[i] = .{ .sampler = .null, .image_view = view, .image_layout = .shader_read_only_optimal };
            writes[i] = .{
                .dst_set = .null,
                .dst_binding = @intCast(i),
                .dst_array_element = 0,
                .descriptor_count = 1,
                .descriptor_type = .combined_image_sampler,
                .p_image_info = (&infos[i])[0..1],
                .p_buffer_info = undefined,
                .p_texel_buffer_view = undefined,
            };
        }
        cmd.pushDescriptorSetKHR(.graphics, pass.layout, 0, writes[0..views.len]);
    }
    if (push.len > 0) cmd.pushConstants(pass.layout, .{ .vertex = true, .fragment = true }, 0, @intCast(push.len), push.ptr);
}

pub fn draw(pass: *const Pass, cmd: vk.CommandBufferProxy, width: u32, height: u32, views: []const vk.ImageView, push: []const u8) void {
    pass.bind(cmd, width, height, views, push);
    cmd.draw(3, 1, 0, 0);
}

pub fn renderTo(cmd: vk.CommandBufferProxy, view: vk.ImageView, width: u32, height: u32, clear: ?[4]f32) void {
    const attachment: vk.RenderingAttachmentInfo = .{
        .image_view = view,
        .image_layout = .color_attachment_optimal,
        .resolve_mode = .{},
        .resolve_image_layout = .undefined,
        .load_op = if (clear != null) .clear else .dont_care,
        .store_op = .store,
        .clear_value = .{ .color = .{ .float_32 = clear orelse .{ 0, 0, 0, 0 } } },
    };
    cmd.beginRendering(&.{
        .render_area = .{ .offset = .{ .x = 0, .y = 0 }, .extent = .{ .width = width, .height = height } },
        .layer_count = 1,
        .view_mask = 0,
        .color_attachment_count = 1,
        .p_color_attachments = (&attachment)[0..1],
    });
}
