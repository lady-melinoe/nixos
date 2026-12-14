const std = @import("std");
const wayland = @import("wayland");

const wl = wayland.client.wl;
const wp = wayland.client.wp;

const Color = @This();

pub const Params = struct {
    min_nits: f32 = 0.2,
    ref_nits: f32 = 80,
    peak_nits: f32 = 80,
    sdr_white_nits: ?f32 = null,

    pub fn white(p: Params) f32 {
        return @min(p.sdr_white_nits orelse p.ref_nits, p.peak_nits);
    }

    pub fn headroom(p: Params) f32 {
        return @max(1.0, p.peak_nits / p.white());
    }

    pub fn outScale(p: Params) f32 {
        return p.white() / p.peak_nits;
    }

    fn eql(a: Params, b: Params) bool {
        return a.min_nits == b.min_nits and a.ref_nits == b.ref_nits and a.peak_nits == b.peak_nits;
    }
};

pub const Listener = struct {
    ctx: *anyopaque,
    changed: *const fn (ctx: *anyopaque) void,
};

manager: *wp.ColorManagerV1,
surface: *wp.ColorManagementSurfaceV1,
feedback: *wp.ColorManagementSurfaceFeedbackV1,
listener: Listener,

preferred: ?*wp.ImageDescriptionV1 = null,
info: ?*wp.ImageDescriptionInfoV1 = null,
collecting: Params = .{},
collected_peak: ?f32 = null,

pending: ?*wp.ImageDescriptionV1 = null,
pending_params: Params = .{},

applied: ?Params = null,

pub fn init(color: *Color, manager: *wp.ColorManagerV1, wl_surface: *wl.Surface, listener: Listener) !void {
    color.* = .{
        .manager = manager,
        .surface = try manager.getSurface(wl_surface),
        .feedback = try manager.getSurfaceFeedback(wl_surface),
        .listener = listener,
    };
    color.feedback.setListener(*Color, feedbackListener, color);
    try color.requestPreferred();
}

pub fn deinit(color: *Color) void {
    if (color.info) |i| i.destroy();
    if (color.preferred) |p| p.destroy();
    if (color.pending) |p| p.destroy();
    color.feedback.destroy();
    color.surface.destroy();
}

pub fn ready(color: *const Color) bool {
    return color.applied != null;
}

fn requestPreferred(color: *Color) !void {
    if (color.info) |i| i.destroy();
    color.info = null;
    if (color.preferred) |p| p.destroy();
    const desc = try color.feedback.getPreferred();
    desc.setListener(*Color, preferredListener, color);
    color.preferred = desc;
}

fn feedbackListener(_: *wp.ColorManagementSurfaceFeedbackV1, event: wp.ColorManagementSurfaceFeedbackV1.Event, color: *Color) void {
    switch (event) {
        .preferred_changed => color.requestPreferred() catch |err| std.log.err("color: preferred request failed: {}", .{err}),
    }
}

fn preferredListener(desc: *wp.ImageDescriptionV1, event: wp.ImageDescriptionV1.Event, color: *Color) void {
    switch (event) {
        .ready => {
            color.collecting = .{};
            color.collected_peak = null;
            const info = desc.getInformation() catch return;
            info.setListener(*Color, infoListener, color);
            color.info = info;
        },
        .failed => |f| std.log.err("color: preferred description failed: {t}", .{f.cause}),
    }
}

fn infoListener(info: *wp.ImageDescriptionInfoV1, event: wp.ImageDescriptionInfoV1.Event, color: *Color) void {
    switch (event) {
        .luminances => |l| {
            color.collecting.min_nits = @as(f32, @floatFromInt(l.min_lum)) / 10000.0;
            color.collecting.peak_nits = @floatFromInt(l.max_lum);
            color.collecting.ref_nits = @floatFromInt(l.reference_lum);
        },
        .target_luminance => |l| color.collected_peak = @floatFromInt(l.max_lum),
        .done => {
            info.destroy();
            color.info = null;
            if (color.preferred) |p| p.destroy();
            color.preferred = null;
            var params = color.collecting;
            if (color.collected_peak) |peak| params.peak_nits = peak;
            params.ref_nits = @max(params.ref_nits, 1);
            params.peak_nits = @max(params.peak_nits, params.ref_nits);
            params.min_nits = @min(params.min_nits, params.ref_nits * 0.5);
            color.apply(params) catch |err| std.log.err("color: apply failed: {}", .{err});
        },
        else => {},
    }
}

fn apply(color: *Color, params: Params) !void {
    if (color.applied) |a| if (a.eql(params) and color.pending == null) return;
    if (color.pending) |p| p.destroy();
    const creator = try color.manager.createParametricCreator();
    creator.setPrimariesNamed(.bt2020);
    creator.setTfNamed(.ext_linear);
    creator.setLuminances(
        @intFromFloat(@round(params.min_nits * 10000)),
        @intFromFloat(@round(params.peak_nits)),
        @intFromFloat(@round(params.ref_nits)),
    );
    const desc = try creator.create();
    desc.setListener(*Color, oursListener, color);
    color.pending = desc;
    color.pending_params = params;
}

fn oursListener(desc: *wp.ImageDescriptionV1, event: wp.ImageDescriptionV1.Event, color: *Color) void {
    if (color.pending != desc) return;
    color.pending = null;
    switch (event) {
        .ready => {
            color.surface.setImageDescription(desc, .perceptual);
            color.applied = color.pending_params;
            std.log.info("color: ref {d:.0} nits, peak {d:.0} nits, headroom {d:.2}", .{
                color.pending_params.ref_nits, color.pending_params.peak_nits, color.pending_params.headroom(),
            });
            color.listener.changed(color.listener.ctx);
        },
        .failed => |f| std.log.err("color: our description failed: {t}", .{f.cause}),
    }
    desc.destroy();
}
