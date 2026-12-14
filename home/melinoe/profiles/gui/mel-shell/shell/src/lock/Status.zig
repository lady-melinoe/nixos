const std = @import("std");
const vk = @import("vulkan");
const c = @import("c");
const shaders = @import("shaders");
const Context = @import("../gfx/Context.zig");
const Pass = @import("../gfx/Pass.zig");
const Texture = @import("../gfx/Texture.zig");
const Fonts = @import("../text/Fonts.zig");

const linux = std.os.linux;
const Status = @This();

pub const Style = struct {
    family: [:0]const u8 = "Symbols Nerd Font",
    pixel_size: f32 = 13,
    color: [3]f32 = .{ 232.0 / 255.0, 224.0 / 255.0, 1.0 },
    row_height: f32 = 36,
    spacing: f32 = 4,
    item_pad: f32 = 14,
    power_pad: f32 = 6,
    right_margin: f32 = 3,
    coverage_gamma: f32 = 1.0,
};

const Push = extern struct {
    rect: [4]f32,
    target: [2]f32,
    pad: [2]f32 = .{ 0, 0 },
    color: [4]f32,
    coverage_gamma: f32,
};

pub const Output = struct {
    texture: ?Texture = null,
    width: u32 = 0,
    height: u32 = 0,
    scale: f32 = 0,
    key: [96]u8 = undefined,
    key_len: usize = 0,

    pub fn destroy(out: *Output, ctx: *const Context) void {
        if (out.texture) |*t| t.destroy(ctx);
        out.texture = null;
    }
};

gpa: std.mem.Allocator,
ctx: *const Context,
style: Style,
fonts: Fonts,
sampler: vk.Sampler,
pass: Pass,

pub fn init(gpa: std.mem.Allocator, ctx: *const Context, format: vk.Format, style: Style) !Status {
    var fonts = try Fonts.init(style.family);
    errdefer fonts.deinit();
    const sampler = try ctx.device.createSampler(&.{
        .mag_filter = .linear,
        .min_filter = .linear,
        .mipmap_mode = .nearest,
        .address_mode_u = .clamp_to_edge,
        .address_mode_v = .clamp_to_edge,
        .address_mode_w = .clamp_to_edge,
        .mip_lod_bias = 0,
        .anisotropy_enable = .false,
        .max_anisotropy = 1,
        .compare_enable = .false,
        .compare_op = .always,
        .min_lod = 0,
        .max_lod = 0,
        .border_color = .float_transparent_black,
        .unnormalized_coordinates = .false,
    }, null);
    errdefer ctx.device.destroySampler(sampler, null);
    const pass = try Pass.init(ctx, .{
        .vertex = shaders.quad_vert,
        .fragment = shaders.fragment("text") orelse return error.MissingShader,
        .format = format,
        .textures = 1,
        .sampler = sampler,
        .blend = .premultiplied,
    });
    return .{ .gpa = gpa, .ctx = ctx, .style = style, .fonts = fonts, .sampler = sampler, .pass = pass };
}

pub fn deinit(status: *Status) void {
    status.pass.deinit(status.ctx);
    status.ctx.device.destroySampler(status.sampler, null);
    status.fonts.deinit();
}

pub const Content = struct {
    battery: ?[32]u8 = null,
    battery_len: usize = 0,
    clock: [16]u8 = undefined,
    clock_len: usize = 0,

    pub fn batteryText(content: *const Content) ?[]const u8 {
        return if (content.battery) |*b| b[0..content.battery_len] else null;
    }

    pub fn clockText(content: *const Content) []const u8 {
        return content.clock[0..content.clock_len];
    }

    fn key(content: *const Content, buf: []u8) []const u8 {
        return std.fmt.bufPrint(buf, "{s}|{s}", .{ content.batteryText() orelse "", content.clockText() }) catch buf[0..0];
    }
};

pub fn read() Content {
    var content: Content = .{};
    var tm: c.struct_tm = undefined;
    const now = c.time(null);
    if (c.localtime_r(&now, &tm) != null) {
        const h12: c_int = @mod(tm.tm_hour + 11, 12) + 1;
        const ap = if (tm.tm_hour < 12) "AM" else "PM";
        const text = std.fmt.bufPrint(&content.clock, "{d:0>2}:{d:0>2} {s}", .{ @as(u32, @intCast(h12)), @as(u32, @intCast(tm.tm_min)), ap }) catch "";
        content.clock_len = text.len;
    }
    for ([_][]const u8{ "BAT0", "BAT1", "BAT2" }) |name| {
        var path_buf: [96]u8 = undefined;
        var cap_buf: [16]u8 = undefined;
        var status_buf: [32]u8 = undefined;
        const cap_path = pathZ(&path_buf, name, "capacity") orelse continue;
        const cap_text = readSmall(cap_path, &cap_buf) orelse continue;
        const pct = std.fmt.parseInt(u32, std.mem.trim(u8, cap_text, " \n"), 10) catch continue;
        const status_path = pathZ(&path_buf, name, "status") orelse continue;
        const state = std.mem.trim(u8, readSmall(status_path, &status_buf) orelse "", " \n");
        const charging = std.mem.eql(u8, state, "Charging") or std.mem.eql(u8, state, "Not charging");
        const icon: []const u8 = if (charging) "\u{f0e7}" else if (pct > 90) "\u{f240}" else if (pct > 60) "\u{f241}" else if (pct > 30) "\u{f242}" else if (pct > 10) "\u{f243}" else "\u{f244}";
        var buf: [32]u8 = undefined;
        const text = std.fmt.bufPrint(&buf, "{d}% {s}", .{ pct, icon }) catch continue;
        content.battery = buf;
        content.battery_len = text.len;
        break;
    }
    return content;
}

fn pathZ(buf: []u8, name: []const u8, file: []const u8) ?[:0]const u8 {
    const s = std.fmt.bufPrint(buf[0 .. buf.len - 1], "/sys/class/power_supply/{s}/{s}", .{ name, file }) catch return null;
    buf[s.len] = 0;
    return buf[0..s.len :0];
}

pub fn readSmall(path: [:0]const u8, buf: []u8) ?[]const u8 {
    const rc = linux.open(path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return null;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    const n = linux.read(fd, buf.ptr, buf.len);
    if (linux.errno(n) != .SUCCESS) return null;
    return buf[0..n];
}

pub fn update(status: *Status, out: *Output, content: *const Content, scale: f32) !bool {
    var key_buf: [96]u8 = undefined;
    const key = content.key(&key_buf);
    if (out.texture != null and out.scale == scale and std.mem.eql(u8, key, out.key[0..out.key_len])) return false;

    const st = status.style;
    const gpa = status.gpa;
    status.fonts.setSize(st.pixel_size * scale);

    var texts: [3][]const u8 = undefined;
    var pads: [3]f32 = undefined;
    var n: usize = 0;
    if (content.batteryText()) |b| {
        texts[n] = b;
        pads[n] = st.item_pad;
        n += 1;
    }
    texts[n] = content.clockText();
    pads[n] = st.item_pad;
    n += 1;
    texts[n] = "\u{f011}";
    pads[n] = st.power_pad;
    n += 1;

    var widths: [3]f32 = undefined;
    var item_w: [3]f32 = undefined;
    var total: f32 = 0;
    for (0..n) |i| {
        widths[i] = try status.fonts.measure(gpa, texts[i]);
        item_w[i] = @ceil(widths[i] / scale) + pads[i];
        total += item_w[i];
    }
    total += st.spacing * @as(f32, @floatFromInt(n - 1));

    const w: u32 = @intFromFloat(@ceil(total * scale));
    const h: u32 = @intFromFloat(@ceil(st.row_height * scale));
    const pixels = try gpa.alloc(u8, w * h);
    defer gpa.free(pixels);
    @memset(pixels, 0);
    const canvas: Fonts.Bitmap = .{ .width = w, .height = h, .pixels = pixels };
    const line_h = status.fonts.lineHeight();
    const baseline = @round((st.row_height * scale - line_h) / 2 + status.fonts.ascender());
    var x: f32 = 0;
    for (0..n - 1) |i| {
        const tx = @round((x + (item_w[i] * scale - widths[i]) / 2));
        try status.fonts.draw(gpa, canvas, tx, baseline, texts[i]);
        x += (item_w[i] + st.spacing) * scale;
    }

    status.ctx.device.deviceWaitIdle() catch {};
    if (out.texture == null or out.width != w or out.height != h) {
        out.destroy(status.ctx);
        out.texture = try Texture.create(status.ctx, .{ .width = w, .height = h, .format = .r8_unorm });
        out.width = w;
        out.height = h;
    }
    var shot = try Texture.OneShot.begin(status.ctx);
    try out.texture.?.upload(&shot, &.{pixels});
    try shot.finish();
    out.scale = scale;
    @memcpy(out.key[0..key.len], key);
    out.key_len = key.len;
    return true;
}

pub fn record(status: *const Status, out: *const Output, cmd: vk.CommandBufferProxy, target: [2]u32, right_edge_px: f32, out_scale: f32, bt2020: bool) void {
    const tex = out.texture orelse return;
    const st = status.style;
    const lin = [3]f32{ srgbToLinear(st.color[0]), srgbToLinear(st.color[1]), srgbToLinear(st.color[2]) };
    const col = if (bt2020) to2020(lin) else lin;
    const fw: f32 = @floatFromInt(out.width);
    const fh: f32 = @floatFromInt(out.height);
    const x = @round(right_edge_px - st.right_margin * out.scale - fw);
    const y = @as(f32, @floatFromInt(target[1])) - fh;
    const push: Push = .{
        .rect = .{ x, y, fw, fh },
        .target = .{ @floatFromInt(target[0]), @floatFromInt(target[1]) },
        .color = .{ col[0] * out_scale, col[1] * out_scale, col[2] * out_scale, 1 },
        .coverage_gamma = st.coverage_gamma,
    };
    status.pass.bind(cmd, target[0], target[1], &.{tex.view}, std.mem.asBytes(&push));
    cmd.draw(6, 1, 0, 0);
}

fn srgbToLinear(v: f32) f32 {
    return if (v <= 0.04045) v / 12.92 else std.math.pow(f32, (v + 0.055) / 1.055, 2.4);
}

fn to2020(v: [3]f32) [3]f32 {
    return .{
        0.6274 * v[0] + 0.3293 * v[1] + 0.0433 * v[2],
        0.0691 * v[0] + 0.9195 * v[1] + 0.0114 * v[2],
        0.0164 * v[0] + 0.0880 * v[1] + 0.8956 * v[2],
    };
}
