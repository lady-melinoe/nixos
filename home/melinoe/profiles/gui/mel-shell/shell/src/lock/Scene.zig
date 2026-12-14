const std = @import("std");
const vk = @import("vulkan");
const Context = @import("../gfx/Context.zig");
const Pass = @import("../gfx/Pass.zig");
const Texture = @import("../gfx/Texture.zig");
const png = @import("../img/png.zig");
const layout = @import("layout.zig");
const shaders = @import("shaders");

const Scene = @This();

const rgba8: vk.Format = .r8g8b8a8_unorm;
const rgba16: vk.Format = .r16g16b16a16_sfloat;
const rg16: vk.Format = .r16g16_sfloat;

pub const Style = struct {
    tint: [3]f32 = rgb(0x240844),
    tint_opacity: f32 = 0.35,
    saturation: f32 = 0.2,
    glass_strength: f32 = 0.75,
    broad_scale: f32 = 220,
    broad_refraction: f32 = 6,
    fine_scale: f32 = 14,
    fine_refraction: f32 = 1.5,
    sheen: f32 = 0.012,
    etch_refraction: f32 = 4,
    etch_brightness: f32 = 0.05,
    etch_sheen: f32 = 0.12,
    etch_wobble: f32 = 1.6,
    etch_wobble_scale: f32 = 60,
    etch_depth_variation: f32 = 0.7,
    etch_depth_scale: f32 = 45,
    etch_grit: f32 = 0.35,
    etch_glint: f32 = 0.35,
    etch_rest: f32 = 0.25,
    glyph_relief: f32 = -1,
    pad: f32 = 96,
    light_dir: [2]f32 = .{ -0.6, -0.8 },
    key_pulse: f32 = 1.2,
    key_color: [3]f32 = rgb(0xD9C4FF),
    glow_color: [3]f32 = rgb(0xD9C4FF),
    caps_color: [3]f32 = rgb(0xFFD24A),
    caps_strength: f32 = 0.45,
    lockout_color: [3]f32 = rgb(0xFF4A6A),
    lockout_strength: f32 = 0.35,
    clear_glow_color: [3]f32 = rgb(0x4F8CFF),
    fingerprint_color: [3]f32 = rgb(0xFFC233),
    fingerprint_strength: f32 = 0.85,
    hdr_glow_gain: f32 = 6,
    hdr_saturation: f32 = 1.6,
    bloom_strength: f32 = 1.5,
};

pub const Frame = struct {
    progress: f32 = 1,
    reveal: f32 = 0,
    star_glow: f32 = 0,
    glow: f32 = 0,
    clear_glow: f32 = 0,
    fingerprint: f32 = 0,
    caps: f32 = 0,
    lockout: f32 = 0,
    blink: [5]f32 = @splat(0),
    glow_color: ?[3]f32 = null,
    hdr_glow: bool = true,
    show_etch: bool = true,
};

const bg_downsample: f32 = 0.25;

const Kernel = [3][2]f32;
const kernel_bg: Kernel = .{ .{ 0.394, 10.42 }, .{ 0.606, 24.86 }, .{ 0, 0 } };
const kernel_lines: Kernel = .{ .{ 0.628, 0 }, .{ 0.372, 1.70 }, .{ 0, 0 } };
const kernel_halo: Kernel = .{ .{ 0.258, 2.644 }, .{ 0.406, 5.93 }, .{ 0.297, 12.38 } };
const kernel_glyph: Kernel = .{ .{ 0.703, 0 }, .{ 0.297, 1.60 }, .{ 0, 0 } };
const kernel_bloom: Kernel = .{ .{ 0.45, 5 }, .{ 0.55, 16 }, .{ 0, 0 } };
const kernel_pulse: Kernel = .{ .{ 0.4955, 0 }, .{ 0.4613, 1.93 }, .{ 0.0431, 4.31 } };
const kernel_caps: Kernel = .{ .{ 0.2875, 0 }, .{ 0.5769, 2.035 }, .{ 0.1354, 5.465 } };
const kernel_theban: Kernel = .{ .{ 0.44, 0 }, .{ 0.51, 2.02 }, .{ 0.0497, 4.055 } };

const Instance = extern struct {
    geo: [4]f32,
    channels: [4]f32,
    params: [2]f32,
};

const StampPush = extern struct { view_size: [2]f32, scale: f32 };
const BgPush = extern struct { view_size: [2]f32, pad: f32, tint_opacity: f32, tint: [4]f32 };
const BlurPush = extern struct {
    select: [4][4]f32,
    weight: [3][4]f32,
    sigma: [3][4]f32,
    dir: [2]f32,
    scale: f32,
    saturation: f32,
    normalize: i32,
};
const EtchPush = extern struct {
    view_size: [2]f32,
    wobble: f32,
    wobble_scale: f32,
    depth_variation: f32,
    depth_scale: f32,
    grit: f32,
    line_amount: f32,
};
const GradPush = extern struct { view_size: [2]f32, glyph_pass: f32 };
const OffsetsPush = extern struct {
    view_size: [2]f32,
    broad_scale: f32,
    broad_refraction: f32,
    fine_scale: f32,
    fine_refraction: f32,
};
pub const FrostPush = extern struct {
    view_size: [2]f32,
    light_dir: [2]f32,
    pad: f32,
    left_x: f32,
    left_w: f32,
    right_x: f32,
    right_w: f32,
    sheen: f32,
    etch_refraction: f32,
    etch_brightness: f32,
    etch_sheen: f32,
    glint: f32,
    travel: f32,
    glow: f32,
    etch_strength: f32,
    glyph_relief: f32,
    star_glow: f32,
    reveal: f32,
    key_pulse: f32,
    clear_glow: f32,
    lockout: f32,
    caps: f32,
    fingerprint: f32,
    seam: f32,
    out_scale: f32,
    blink: [5]f32,
    glow_color: [4]f32,
    clear_glow_color: [4]f32,
    key_color: [4]f32,
    lockout_color: [4]f32,
    caps_color: [4]f32,
    fingerprint_color: [4]f32,
    headroom: f32,
    hdr_glow: f32,
    hdr_saturation: f32,
    bloom_strength: f32,
    to_bt2020: f32,
};

comptime {
    std.debug.assert(@offsetOf(FrostPush, "glow_color") == 128);
    std.debug.assert(@sizeOf(FrostPush) <= Pass.max_push_bytes);
    std.debug.assert(@offsetOf(BlurPush, "normalize") == 176);
}

ctx: *const Context,
style: Style,
sampler: vk.Sampler,
glyphs: Texture,
glyph_names: std.StringHashMapUnmanaged(u32),
wallpaper: Texture,
wallpaper_opaque: bool = true,
stamp: Pass,
bg: Pass,
blur16: Pass,
blur8: Pass,
etch: Pass,
grad16: Pass,
grad_rg: Pass,
offsets: Pass,
frost: Pass,

pub const default_output_format: vk.Format = .r16g16b16a16_sfloat;

pub const Options = struct {
    wallpaper: []const u8,
    glyph_dir: []const u8,
    output_format: vk.Format = default_output_format,
    style: Style = .{},
};

pub fn init(gpa: std.mem.Allocator, io: std.Io, ctx: *const Context, options: Options) !*Scene {
    const scene = try gpa.create(Scene);
    errdefer gpa.destroy(scene);
    scene.ctx = ctx;
    scene.style = options.style;
    scene.glyph_names = .empty;

    const dev = ctx.device;
    scene.sampler = try dev.createSampler(&.{
        .mag_filter = .linear,
        .min_filter = .linear,
        .mipmap_mode = .linear,
        .address_mode_u = .clamp_to_edge,
        .address_mode_v = .clamp_to_edge,
        .address_mode_w = .clamp_to_edge,
        .mip_lod_bias = 0,
        .anisotropy_enable = .false,
        .max_anisotropy = 1,
        .compare_enable = .false,
        .compare_op = .always,
        .min_lod = 0,
        .max_lod = vk.LOD_CLAMP_NONE,
        .border_color = .float_transparent_black,
        .unnormalized_coordinates = .false,
    }, null);

    var shot = try Texture.OneShot.begin(ctx);
    {
        const img = try png.load(gpa, io, options.wallpaper);
        defer img.deinit(gpa);
        scene.wallpaper = try Texture.create(ctx, .{
            .width = img.width,
            .height = img.height,
            .format = rgba8,
            .mips = Texture.mipCount(img.width, img.height),
        });
        try scene.wallpaper.upload(&shot, &.{img.pixels});
        var i: usize = 3;
        while (i < img.pixels.len) : (i += 4) if (img.pixels[i] != 255) {
            scene.wallpaper_opaque = false;
            break;
        };
    }
    try scene.loadGlyphs(gpa, io, &shot, options.glyph_dir);
    try shot.finish();

    const stamp_attrs = [_]vk.VertexInputAttributeDescription{
        .{ .location = 0, .binding = 0, .format = .r32g32b32a32_sfloat, .offset = @offsetOf(Instance, "geo") },
        .{ .location = 1, .binding = 0, .format = .r32g32b32a32_sfloat, .offset = @offsetOf(Instance, "channels") },
        .{ .location = 2, .binding = 0, .format = .r32g32_sfloat, .offset = @offsetOf(Instance, "params") },
    };
    const s = scene.sampler;
    scene.stamp = try Pass.init(ctx, .{
        .vertex = shaders.stamp_vert,
        .fragment = frag("stamp"),
        .format = rgba8,
        .textures = 1,
        .sampler = s,
        .blend = .max,
        .instance = .{ .stride = @sizeOf(Instance), .attributes = &stamp_attrs },
    });
    scene.bg = try Pass.init(ctx, .{ .fragment = frag("lock/bg"), .format = rgba8, .textures = 1, .sampler = s });
    scene.blur16 = try Pass.init(ctx, .{ .fragment = frag("lock/blur"), .format = rgba16, .textures = 1, .sampler = s });
    scene.blur8 = try Pass.init(ctx, .{ .fragment = frag("lock/blur"), .format = rgba8, .textures = 1, .sampler = s });
    scene.etch = try Pass.init(ctx, .{ .fragment = frag("lock/etch"), .format = rgba8, .textures = 2, .sampler = s });
    scene.grad16 = try Pass.init(ctx, .{ .fragment = frag("lock/grad"), .format = rgba16, .textures = 2, .sampler = s });
    scene.grad_rg = try Pass.init(ctx, .{ .fragment = frag("lock/grad"), .format = rg16, .textures = 2, .sampler = s });
    scene.offsets = try Pass.init(ctx, .{ .fragment = frag("lock/offsets"), .format = rg16 });
    scene.frost = try Pass.init(ctx, .{ .fragment = frag("lock/frost"), .format = options.output_format, .textures = 8, .sampler = s });
    return scene;
}

pub fn deinit(scene: *Scene, gpa: std.mem.Allocator) void {
    const ctx = scene.ctx;
    inline for (.{ "stamp", "bg", "blur16", "blur8", "etch", "grad16", "grad_rg", "offsets", "frost" }) |name| @field(scene, name).deinit(ctx);
    scene.glyphs.destroy(ctx);
    scene.wallpaper.destroy(ctx);
    var it = scene.glyph_names.keyIterator();
    while (it.next()) |k| gpa.free(k.*);
    scene.glyph_names.deinit(gpa);
    ctx.device.destroySampler(scene.sampler, null);
    gpa.destroy(scene);
}

fn frag(name: []const u8) []const u8 {
    return shaders.fragment(name) orelse @panic("missing shader");
}

fn rgb(hex: u24) [3]f32 {
    return .{
        @as(f32, @floatFromInt((hex >> 16) & 0xff)) / 255,
        @as(f32, @floatFromInt((hex >> 8) & 0xff)) / 255,
        @as(f32, @floatFromInt(hex & 0xff)) / 255,
    };
}

fn vec4(c: [3]f32) [4]f32 {
    return .{ c[0], c[1], c[2], 1 };
}

fn loadGlyphs(scene: *Scene, gpa: std.mem.Allocator, io: std.Io, shot: *Texture.OneShot, dir: []const u8) !void {
    var names: std.ArrayList([]const u8) = .empty;
    defer names.deinit(gpa);
    const add = struct {
        fn f(s: *Scene, a: std.mem.Allocator, list: *std.ArrayList([]const u8), script: []const u8, name: []const u8) !void {
            const key = try std.fmt.allocPrint(a, "{s}/{s}", .{ script, name });
            const gop = try s.glyph_names.getOrPut(a, key);
            if (gop.found_existing) {
                a.free(key);
                return;
            }
            gop.value_ptr.* = @intCast(list.items.len);
            try list.append(a, key);
        }
    }.f;
    for (layout.theban.letters) |l| try add(scene, gpa, &names, "theban", l);
    for (layout.elements.names) |n| try add(scene, gpa, &names, "elements", n);
    for (layout.constellations) |c| for (c.glyphs) |g| try add(scene, gpa, &names, c.script, g);

    var images: std.ArrayList(png.Image) = .empty;
    defer {
        for (images.items) |img| img.deinit(gpa);
        images.deinit(gpa);
    }
    var layers: std.ArrayList([]const u8) = .empty;
    defer layers.deinit(gpa);
    for (names.items) |name| {
        const path = try std.fmt.allocPrint(gpa, "{s}/{s}.png", .{ dir, name });
        defer gpa.free(path);
        const img = png.load(gpa, io, path) catch |err| {
            std.log.err("glyph {s}: {t}", .{ path, err });
            return err;
        };
        try images.append(gpa, img);
        if (img.width != images.items[0].width or img.height != images.items[0].height) return error.GlyphSizeMismatch;
        try layers.append(gpa, img.pixels);
    }
    const first = images.items[0];
    scene.glyphs = try Texture.create(scene.ctx, .{
        .width = first.width,
        .height = first.height,
        .format = rgba8,
        .mips = Texture.mipCount(first.width, first.height),
        .layers = @intCast(layers.items.len),
    });
    try scene.glyphs.upload(shot, layers.items);
}

fn glyphLayer(scene: *const Scene, script: []const u8, name: []const u8) f32 {
    var buf: [64]u8 = undefined;
    const key = std.fmt.bufPrint(&buf, "{s}/{s}", .{ script, name }) catch unreachable;
    return @floatFromInt(scene.glyph_names.get(key).?);
}

pub const Output = struct {
    width: u32,
    height: u32,
    scale: f32,
    view: [2]f32,
    bg: Texture,
    masks: Texture,
    glyph_masks: Texture,
    etch: Texture,
    grad_lines: Texture,
    grad_glyphs: Texture,
    offsets: Texture,
    bloom: Texture,

    pub fn destroy(out: *Output, ctx: *const Context) void {
        inline for (.{ "bg", "masks", "glyph_masks", "etch", "grad_lines", "grad_glyphs", "offsets", "bloom" }) |name| @field(out, name).destroy(ctx);
    }

    pub fn record(out: *const Output, scene: *const Scene, cmd: vk.CommandBufferProxy, frame: Frame, out_scale: f32, bt2020: bool) void {
        var push = scene.frostPush(out.view, frame, out_scale);
        push.headroom = 1 / out_scale;
        push.to_bt2020 = if (bt2020) 1 else 0;
        const views = [_]vk.ImageView{ out.bg.view, out.offsets.view, out.etch.view, out.masks.view, out.glyph_masks.view, out.grad_lines.view, out.grad_glyphs.view, out.bloom.view };
        scene.frost.draw(cmd, out.width, out.height, &views, std.mem.asBytes(&push));
    }
};

pub fn frostPush(scene: *const Scene, view: [2]f32, frame: Frame, out_scale: f32) FrostPush {
    const st = scene.style;
    const p = std.math.clamp(frame.progress, 0, 1);
    const half = @floor(view[0] / 2);
    const right_w = view[0] - half;
    const wave = @sin(std.math.pi * p);
    const etch_strength: f32 = if (!frame.show_etch) 0 else st.etch_rest + (1 - st.etch_rest) * @min(1, 2.5 * wave);
    return .{
        .view_size = view,
        .light_dir = st.light_dir,
        .pad = st.pad,
        .left_x = -half * (1 - p),
        .left_w = half,
        .right_x = half + right_w * (1 - p),
        .right_w = right_w,
        .sheen = st.sheen * st.glass_strength,
        .etch_refraction = st.etch_refraction,
        .etch_brightness = st.etch_brightness,
        .etch_sheen = st.etch_sheen,
        .glint = if (frame.show_etch) st.etch_glint * wave else 0,
        .travel = half * (1 - p),
        .glow = frame.glow,
        .etch_strength = etch_strength,
        .glyph_relief = st.glyph_relief,
        .star_glow = frame.star_glow,
        .reveal = frame.reveal,
        .key_pulse = st.key_pulse,
        .clear_glow = frame.clear_glow,
        .lockout = frame.lockout * st.lockout_strength,
        .caps = frame.caps * st.caps_strength,
        .fingerprint = frame.fingerprint * st.fingerprint_strength,
        .seam = 0.25 * @min(1, (1 - p) * 10),
        .out_scale = out_scale,
        .blink = frame.blink,
        .glow_color = vec4(frame.glow_color orelse st.glow_color),
        .clear_glow_color = vec4(st.clear_glow_color),
        .key_color = vec4(st.key_color),
        .lockout_color = vec4(st.lockout_color),
        .caps_color = vec4(st.caps_color),
        .fingerprint_color = vec4(st.fingerprint_color),
        .headroom = 1,
        .hdr_glow = if (frame.hdr_glow) st.hdr_glow_gain else 0,
        .hdr_saturation = st.hdr_saturation,
        .bloom_strength = st.bloom_strength,
        .to_bt2020 = 0,
    };
}

fn segment(a: [2]f32, b: [2]f32, c: [2]f32, width: f32, channel: usize) Instance {
    var ch: [4]f32 = @splat(0);
    ch[channel] = 1;
    return .{ .geo = .{ c[0] + a[0], c[1] + a[1], c[0] + b[0], c[1] + b[1] }, .channels = ch, .params = .{ width, 0 } };
}

fn glyph(at: [2]f32, c: [2]f32, size: f32, layer: f32, channel: usize) Instance {
    var ch: [4]f32 = @splat(0);
    ch[channel] = 1;
    return .{ .geo = .{ c[0] + at[0], c[1] + at[1], size, layer }, .channels = ch, .params = .{ 0, 1 } };
}

fn kernelPush(select: [4][4]f32, kernels: [4]Kernel, dir: [2]f32, scale: f32, saturation: f32, normalize: bool) BlurPush {
    var push: BlurPush = .{
        .select = select,
        .weight = undefined,
        .sigma = undefined,
        .dir = dir,
        .scale = scale,
        .saturation = saturation,
        .normalize = @intFromBool(normalize),
    };
    for (0..3) |k| for (0..4) |c| {
        push.weight[k][c] = kernels[c][k][0];
        push.sigma[k][c] = kernels[c][k][1];
    };
    return push;
}

const identity: [4][4]f32 = .{ .{ 1, 0, 0, 0 }, .{ 0, 1, 0, 0 }, .{ 0, 0, 1, 0 }, .{ 0, 0, 0, 1 } };

pub fn prepare(scene: *Scene, gpa: std.mem.Allocator, width: u32, height: u32, scale: f32) !Output {
    const ctx = scene.ctx;
    const st = scene.style;
    const view: [2]f32 = .{ @as(f32, @floatFromInt(width)) / scale, @as(f32, @floatFromInt(height)) / scale };
    const center: [2]f32 = .{ view[0] / 2, view[1] / 2 };
    const bg_scale = scale * bg_downsample;
    const pw: u32 = @intFromFloat(@ceil((view[0] + 2 * st.pad) * bg_scale));
    const ph: u32 = @intFromFloat(@ceil((view[1] + 2 * st.pad) * bg_scale));

    var out: Output = .{
        .width = width,
        .height = height,
        .scale = scale,
        .view = view,
        .bg = try Texture.create(ctx, .{ .width = pw, .height = ph, .format = rgba8, .render_target = true }),
        .masks = try Texture.create(ctx, .{ .width = width, .height = height, .format = rgba8, .render_target = true }),
        .glyph_masks = try Texture.create(ctx, .{ .width = width, .height = height, .format = rgba8, .render_target = true }),
        .etch = try Texture.create(ctx, .{ .width = width, .height = height, .format = rgba8, .render_target = true }),
        .grad_lines = try Texture.create(ctx, .{ .width = width, .height = height, .format = rgba16, .render_target = true }),
        .grad_glyphs = try Texture.create(ctx, .{ .width = width, .height = height, .format = rg16, .render_target = true }),
        .offsets = try Texture.create(ctx, .{ .width = width, .height = height, .format = rg16, .render_target = true }),
        .bloom = try Texture.create(ctx, .{ .width = width, .height = height, .format = rgba8, .render_target = true }),
    };
    errdefer out.destroy(ctx);

    var raw_masks = try Texture.create(ctx, .{ .width = width, .height = height, .format = rgba8, .render_target = true });
    defer raw_masks.destroy(ctx);
    var raw_glyphs = try Texture.create(ctx, .{ .width = width, .height = height, .format = rgba8, .render_target = true });
    defer raw_glyphs.destroy(ctx);
    var tmp = try Texture.create(ctx, .{ .width = width, .height = height, .format = rgba16, .render_target = true });
    defer tmp.destroy(ctx);
    var raw_bg = try Texture.create(ctx, .{ .width = pw, .height = ph, .format = rgba8, .render_target = true });
    defer raw_bg.destroy(ctx);
    var tmp_bg = try Texture.create(ctx, .{ .width = pw, .height = ph, .format = rgba16, .render_target = true });
    defer tmp_bg.destroy(ctx);

    var masks: std.ArrayList(Instance) = .empty;
    defer masks.deinit(gpa);
    for (layout.constellations) |c| {
        for (c.edges) |e| try masks.append(gpa, segment(layout.starPoint(c, e[0]), layout.starPoint(c, e[1]), center, layout.line_width, 0));
    }
    for (0..layout.heptagon.count) |i| {
        const n = layout.heptagon.count;
        try masks.append(gpa, segment(layout.ringPoint(layout.heptagon, @intCast(i)), layout.ringPoint(layout.heptagon, @intCast((i + 1) % n)), center, layout.ring_width, 1));
    }
    for (0..5) |i| for (i + 1..5) |j| {
        try masks.append(gpa, segment(layout.ringPoint(layout.pentagram, @intCast(i)), layout.ringPoint(layout.pentagram, @intCast(j)), center, layout.ring_width, 1));
    };
    for (layout.constellations) |c| {
        for (c.glyphs, 0..) |g, i| try masks.append(gpa, glyph(layout.starPoint(c, i), center, c.glyph_size, scene.glyphLayer(c.script, g), 2));
    }
    const masks_count: u32 = @intCast(masks.items.len);
    for (layout.theban.letters, 0..) |l, i| {
        const at = layout.circlePoint(7, layout.theban.radius, layout.theban.offset, i);
        try masks.append(gpa, glyph(at, center, layout.theban.size, scene.glyphLayer("theban", l), 0));
    }
    for (layout.elements.names, 0..) |n, i| {
        const at = layout.circlePoint(5, layout.elements.radius, layout.elements.offset, i);
        try masks.append(gpa, glyph(at, center, layout.elements.size, scene.glyphLayer("elements", n), 1));
    }
    const glyph_count: u32 = @as(u32, @intCast(masks.items.len)) - masks_count;

    var shot = try Texture.OneShot.begin(ctx);
    const cmd = shot.cmd;
    const instances = try shot.stage(std.mem.sliceAsBytes(masks.items));

    const stamp_push: StampPush = .{ .view_size = view, .scale = scale };
    const Stamp = struct { target: *Texture, first: u32, count: u32 };
    for ([_]Stamp{ .{ .target = &raw_masks, .first = 0, .count = masks_count }, .{ .target = &raw_glyphs, .first = masks_count, .count = glyph_count } }) |job| {
        job.target.transition(cmd, .undefined, .color_attachment_optimal);
        Pass.renderTo(cmd, job.target.view, width, height, .{ 0, 0, 0, 0 });
        scene.stamp.bind(cmd, width, height, &.{scene.glyphs.view}, std.mem.asBytes(&stamp_push));
        cmd.bindVertexBuffers(0, &.{instances}, &.{0});
        cmd.draw(6, job.count, 0, job.first);
        cmd.endRendering();
        job.target.transition(cmd, .color_attachment_optimal, .shader_read_only_optimal);
    }

    const bg_push: BgPush = .{ .view_size = view, .pad = st.pad, .tint_opacity = st.tint_opacity, .tint = vec4(st.tint) };
    render(cmd, &raw_bg, &scene.bg, &.{scene.wallpaper.view}, std.mem.asBytes(&bg_push), .undefined);

    const bg_kernels: [4]Kernel = .{ kernel_bg, kernel_bg, kernel_bg, kernel_bg };
    scene.blur(cmd, &raw_bg, &tmp_bg, &out.bg, identity, bg_kernels, bg_scale, st.saturation, .undefined);

    const mask_select: [4][4]f32 = .{ .{ 1, 0, 0, 0 }, .{ 0, 1, 0, 0 }, .{ 0, 0, 1, 0 }, .{ 0, 1, 0, 0 } };
    scene.blur(cmd, &raw_masks, &tmp, &out.masks, mask_select, .{ kernel_lines, kernel_lines, kernel_glyph, kernel_halo }, scale, 0, .undefined);
    const glyph_select: [4][4]f32 = .{ .{ 1, 0, 0, 0 }, .{ 0, 1, 0, 0 }, .{ 0, 1, 0, 0 }, .{ 1, 1, 0, 0 } };
    scene.blur(cmd, &raw_glyphs, &tmp, &out.glyph_masks, glyph_select, .{ kernel_theban, kernel_pulse, kernel_caps, kernel_glyph }, scale, 0, .shader_read_only_optimal);

    const etch_push: EtchPush = .{
        .view_size = view,
        .wobble = st.etch_wobble,
        .wobble_scale = st.etch_wobble_scale,
        .depth_variation = st.etch_depth_variation,
        .depth_scale = st.etch_depth_scale,
        .grit = st.etch_grit,
        .line_amount = 1,
    };
    render(cmd, &out.etch, &scene.etch, &.{ out.masks.view, out.glyph_masks.view }, std.mem.asBytes(&etch_push), .undefined);

    const bloom_select: [4][4]f32 = .{ .{ 0, 0, 0, 1 }, .{ 0, 0, 0, 0 }, .{ 0, 0, 0, 0 }, .{ 0, 0, 0, 0 } };
    const no_kernel: Kernel = .{ .{ 0, 0 }, .{ 0, 0 }, .{ 0, 0 } };
    scene.blur(cmd, &out.etch, &tmp, &out.bloom, bloom_select, .{ kernel_bloom, no_kernel, no_kernel, no_kernel }, scale, 0, .shader_read_only_optimal);

    const grad_lines_push: GradPush = .{ .view_size = view, .glyph_pass = 0 };
    render(cmd, &out.grad_lines, &scene.grad16, &.{ out.etch.view, out.masks.view }, std.mem.asBytes(&grad_lines_push), .undefined);
    const grad_glyphs_push: GradPush = .{ .view_size = view, .glyph_pass = 1 };
    render(cmd, &out.grad_glyphs, &scene.grad_rg, &.{ out.etch.view, out.masks.view }, std.mem.asBytes(&grad_glyphs_push), .undefined);

    const offsets_push: OffsetsPush = .{
        .view_size = view,
        .broad_scale = st.broad_scale,
        .broad_refraction = st.broad_refraction * st.glass_strength,
        .fine_scale = st.fine_scale,
        .fine_refraction = st.fine_refraction * st.glass_strength,
    };
    render(cmd, &out.offsets, &scene.offsets, &.{}, std.mem.asBytes(&offsets_push), .undefined);

    try shot.finish();
    return out;
}

fn render(cmd: vk.CommandBufferProxy, target: *const Texture, pass: *const Pass, views: []const vk.ImageView, push: []const u8, old: vk.ImageLayout) void {
    target.transition(cmd, old, .color_attachment_optimal);
    Pass.renderTo(cmd, target.view, target.width, target.height, null);
    pass.draw(cmd, target.width, target.height, views, push);
    cmd.endRendering();
    target.transition(cmd, .color_attachment_optimal, .shader_read_only_optimal);
}

fn blur(scene: *const Scene, cmd: vk.CommandBufferProxy, src: *const Texture, tmp: *const Texture, dst: *const Texture, select: [4][4]f32, kernels: [4]Kernel, scale: f32, saturation: f32, tmp_layout: vk.ImageLayout) void {
    const h = kernelPush(select, kernels, .{ 1, 0 }, scale, 0, false);
    render(cmd, tmp, &scene.blur16, &.{src.view}, std.mem.asBytes(&h), tmp_layout);
    const v = kernelPush(identity, kernels, .{ 0, 1 }, scale, saturation, true);
    render(cmd, dst, &scene.blur8, &.{tmp.view}, std.mem.asBytes(&v), .undefined);
}
