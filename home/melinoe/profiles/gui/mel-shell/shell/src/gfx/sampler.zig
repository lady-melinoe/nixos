const vk = @import("vulkan");
const Context = @import("Context.zig");

pub fn create(ctx: *const Context, filter: vk.Filter, mipmap: vk.SamplerMipmapMode, max_lod: f32) !vk.Sampler {
    return ctx.device.createSampler(&.{
        .mag_filter = filter,
        .min_filter = filter,
        .mipmap_mode = mipmap,
        .address_mode_u = .clamp_to_edge,
        .address_mode_v = .clamp_to_edge,
        .address_mode_w = .clamp_to_edge,
        .mip_lod_bias = 0,
        .anisotropy_enable = .false,
        .max_anisotropy = 1,
        .compare_enable = .false,
        .compare_op = .always,
        .min_lod = 0,
        .max_lod = max_lod,
        .border_color = .float_transparent_black,
        .unnormalized_coordinates = .false,
    }, null);
}
