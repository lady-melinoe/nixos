const std = @import("std");
const wayland = @import("wayland");
const vk = @import("vulkan");
const Loop = @import("Loop.zig");
const Client = @import("wl/Client.zig");
const Color = @import("wl/Color.zig");
const Context = @import("gfx/Context.zig");
const Swapchain = @import("gfx/Swapchain.zig");

const wl = wayland.client.wl;
const wp = wayland.client.wp;
const zwlr = wayland.client.zwlr;
const ext = wayland.client.ext;
const linux = std.os.linux;

const Surface = @This();

pub const format: vk.Format = .r16g16b16a16_sfloat;

pub const LayerConfig = struct {
    layer: zwlr.LayerShellV1.Layer = .top,
    anchor: zwlr.LayerSurfaceV1.Anchor = .{},
    width: u32 = 0,
    height: u32 = 0,
    margin: [4]i32 = .{ 0, 0, 0, 0 },
    exclusive_zone: i32 = 0,
    namespace: [*:0]const u8 = "mel-shell",
};

pub const DrawInfo = struct {
    frame: Swapchain.Frame,
    logical_width: u32,
    logical_height: u32,
    scale: f32,
    color: Color.Params,
    now_ns: u64,
    wait_ns: u64,
};

pub const Delegate = struct {
    ctx: *anyopaque,
    draw: *const fn (ctx: *anyopaque, surface: *Surface, info: DrawInfo) void,
    closed: *const fn (ctx: *anyopaque, surface: *Surface) void,
};

gpa: std.mem.Allocator,
client: *Client,
gfx: *const Context,
loop: *Loop,
output: *Client.Output,
delegate: Delegate,

wl_surface: *wl.Surface,
viewport: *wp.Viewport,
fractional: ?*wp.FractionalScaleV1 = null,
layer_surface: ?*zwlr.LayerSurfaceV1 = null,
lock_surface: ?*ext.SessionLockSurfaceV1 = null,
color: Color = undefined,

vk_surface: vk.SurfaceKHR,
swapchain: ?Swapchain = null,

logical_width: u32 = 0,
logical_height: u32 = 0,
destination: [2]i32 = .{ 0, 0 },
scale120: u32,
scale_known: bool = false,
configured: bool = false,

frame_callback: ?*wl.Callback = null,
needs_draw: bool = false,
drawing: bool = false,
animating: bool = false,
scale_timer: Loop.Timer = undefined,

pub fn createLayer(
    gpa: std.mem.Allocator,
    client: *Client,
    gfx: *const Context,
    loop: *Loop,
    output: *Client.Output,
    config: LayerConfig,
    delegate: Delegate,
) !*Surface {
    const layer_shell = client.layer_shell orelse return error.NoLayerShell;
    const surface = try create(gpa, client, gfx, loop, output, delegate);
    errdefer surface.destroy();

    const ls = try layer_shell.getLayerSurface(surface.wl_surface, output.wl_output, config.layer, config.namespace);
    surface.layer_surface = ls;
    ls.setListener(*Surface, layerListener, surface);
    ls.setSize(config.width, config.height);
    ls.setAnchor(config.anchor);
    ls.setMargin(config.margin[0], config.margin[1], config.margin[2], config.margin[3]);
    ls.setExclusiveZone(config.exclusive_zone);
    ls.setKeyboardInteractivity(.none);
    surface.wl_surface.commit();
    return surface;
}

pub fn createLock(
    gpa: std.mem.Allocator,
    client: *Client,
    gfx: *const Context,
    loop: *Loop,
    output: *Client.Output,
    lock: *ext.SessionLockV1,
    delegate: Delegate,
) !*Surface {
    const surface = try create(gpa, client, gfx, loop, output, delegate);
    errdefer surface.destroy();
    const ls = try lock.getLockSurface(surface.wl_surface, output.wl_output);
    surface.lock_surface = ls;
    ls.setListener(*Surface, lockListener, surface);
    return surface;
}

fn lockListener(ls: *ext.SessionLockSurfaceV1, event: ext.SessionLockSurfaceV1.Event, surface: *Surface) void {
    switch (event) {
        .configure => |c| {
            ls.ackConfigure(c.serial);
            surface.logical_width = c.width;
            surface.logical_height = c.height;
            surface.configured = true;
            surface.requestDraw();
        },
    }
}

fn create(gpa: std.mem.Allocator, client: *Client, gfx: *const Context, loop: *Loop, output: *Client.Output, delegate: Delegate) !*Surface {
    const compositor = client.compositor orelse return error.NoCompositor;
    const viewporter = client.viewporter orelse return error.NoViewporter;
    const color_manager = client.color_manager orelse return error.NoColorManager;

    const surface = try gpa.create(Surface);
    errdefer gpa.destroy(surface);

    const wl_surface = try compositor.createSurface();
    errdefer wl_surface.destroy();

    surface.* = .{
        .gpa = gpa,
        .client = client,
        .gfx = gfx,
        .loop = loop,
        .output = output,
        .delegate = delegate,
        .wl_surface = wl_surface,
        .viewport = try viewporter.getViewport(wl_surface),
        .vk_surface = try gfx.instance.createWaylandSurfaceKHR(&.{
            .display = @ptrCast(client.display),
            .surface = @ptrCast(wl_surface),
        }, null),
        .scale120 = @intFromFloat(@round(output.fractionalScale() * 120)),
    };

    if (client.fractional_scale) |fsm| {
        const fs = try fsm.getFractionalScale(wl_surface);
        fs.setListener(*Surface, fractionalListener, surface);
        surface.fractional = fs;
    } else {
        surface.scale_known = true;
    }

    try surface.color.init(color_manager, wl_surface, .{ .ctx = surface, .changed = colorChanged });
    try surface.scale_timer.init(loop, scaleTimeout);
    surface.scale_timer.arm(100 * std.time.ns_per_ms, 0);
    return surface;
}

pub fn destroy(surface: *Surface) void {
    surface.scale_timer.deinit(surface.loop);
    if (surface.swapchain) |*sc| sc.deinit(surface.gfx);
    surface.gfx.instance.destroySurfaceKHR(surface.vk_surface, null);
    if (surface.frame_callback) |cb| cb.destroy();
    surface.color.deinit();
    if (surface.fractional) |fs| fs.destroy();
    surface.viewport.destroy();
    if (surface.layer_surface) |ls| ls.destroy();
    if (surface.lock_surface) |ls| ls.destroy();
    surface.wl_surface.destroy();
    surface.gpa.destroy(surface);
}

pub fn requestDraw(surface: *Surface) void {
    surface.needs_draw = true;
    surface.maybeDraw();
}

pub fn setAnimating(surface: *Surface, on: bool) void {
    surface.animating = on;
    if (on) surface.requestDraw();
}

pub fn setInputRects(surface: *Surface, rects: []const [4]i32) void {
    const region = surface.client.compositor.?.createRegion() catch return;
    defer region.destroy();
    for (rects) |r| if (r[2] > 0 and r[3] > 0) region.add(r[0], r[1], r[2], r[3]);
    surface.wl_surface.setInputRegion(region);
}

pub fn setOpaqueRects(surface: *Surface, rects: []const [4]i32) void {
    const region = surface.client.compositor.?.createRegion() catch return;
    defer region.destroy();
    for (rects) |r| if (r[2] > 0 and r[3] > 0) region.add(r[0], r[1], r[2], r[3]);
    surface.wl_surface.setOpaqueRegion(region);
}

pub fn setOpaqueRect(surface: *Surface, rect: ?[4]i32) void {
    const r = rect orelse {
        surface.wl_surface.setOpaqueRegion(null);
        return;
    };
    const region = surface.client.compositor.?.createRegion() catch return;
    defer region.destroy();
    region.add(r[0], r[1], r[2], r[3]);
    surface.wl_surface.setOpaqueRegion(region);
}

fn readyToDraw(surface: *const Surface) bool {
    return surface.configured and surface.scale_known and surface.color.ready() and
        surface.logical_width > 0 and surface.logical_height > 0;
}

fn maybeDraw(surface: *Surface) void {
    var attempts: u8 = 0;
    while (attempts < 3 and !surface.drawing and surface.needs_draw and surface.frame_callback == null and surface.readyToDraw()) : (attempts += 1) {
        surface.draw() catch |err| {
            std.log.err("surface draw failed: {}", .{err});
            return;
        };
    }
}

fn bufferExtent(surface: *const Surface) vk.Extent2D {
    return .{
        .width = @intCast((surface.logical_width * surface.scale120 + 60) / 120),
        .height = @intCast((surface.logical_height * surface.scale120 + 60) / 120),
    };
}

fn draw(surface: *Surface) !void {
    surface.drawing = true;
    defer surface.drawing = false;
    const extent = surface.bufferExtent();
    var sc = try surface.ensureSwapchain(extent);
    const before = monotonicNs();
    const frame = (try sc.begin(surface.gfx)) orelse {
        try surface.recreateSwapchain(extent);
        surface.needs_draw = true;
        return;
    };

    surface.needs_draw = false;
    surface.delegate.draw(surface.delegate.ctx, surface, .{
        .frame = frame,
        .logical_width = surface.logical_width,
        .logical_height = surface.logical_height,
        .scale = @as(f32, @floatFromInt(surface.scale120)) / 120.0,
        .color = surface.colorParams(),
        .now_ns = monotonicNs(),
        .wait_ns = monotonicNs() - before,
    });

    const dest: [2]i32 = .{ @intCast(surface.logical_width), @intCast(surface.logical_height) };
    if (!std.mem.eql(i32, &dest, &surface.destination)) {
        surface.viewport.setDestination(dest[0], dest[1]);
        surface.destination = dest;
    }

    const cb = try surface.wl_surface.frame();
    cb.setListener(*Surface, frameListener, surface);
    surface.frame_callback = cb;

    if (try sc.end(surface.gfx, frame) == .recreate) try surface.recreateSwapchain(extent);
}

fn colorParams(surface: *const Surface) Color.Params {
    var params = surface.color.applied.?;
    if (params.peak_nits > params.ref_nits) params.sdr_white_nits = surface.output.sdr_white_nits;
    return params;
}

fn ensureSwapchain(surface: *Surface, extent: vk.Extent2D) !*Swapchain {
    if (surface.swapchain) |*sc| {
        if (sc.config.extent.width == extent.width and sc.config.extent.height == extent.height) return sc;
    }
    try surface.recreateSwapchain(extent);
    return &surface.swapchain.?;
}

fn recreateSwapchain(surface: *Surface, extent: vk.Extent2D) !void {
    const old = if (surface.swapchain) |sc| sc.handle else vk.SwapchainKHR.null;
    const next = try Swapchain.init(surface.gfx, surface.vk_surface, .{
        .extent = extent,
        .format = format,
        .color_space = .pass_through_ext,
    }, old);
    if (surface.swapchain) |*sc| sc.deinit(surface.gfx);
    surface.swapchain = next;
}

fn frameListener(cb: *wl.Callback, event: wl.Callback.Event, surface: *Surface) void {
    switch (event) {
        .done => {
            cb.destroy();
            surface.frame_callback = null;
            if (surface.animating) surface.needs_draw = true;
            surface.maybeDraw();
        },
    }
}

fn layerListener(ls: *zwlr.LayerSurfaceV1, event: zwlr.LayerSurfaceV1.Event, surface: *Surface) void {
    switch (event) {
        .configure => |c| {
            ls.ackConfigure(c.serial);
            surface.logical_width = c.width;
            surface.logical_height = c.height;
            surface.configured = true;
            surface.requestDraw();
        },
        .closed => surface.delegate.closed(surface.delegate.ctx, surface),
    }
}

fn fractionalListener(_: *wp.FractionalScaleV1, event: wp.FractionalScaleV1.Event, surface: *Surface) void {
    switch (event) {
        .preferred_scale => |s| {
            const changed = s.scale != surface.scale120;
            surface.scale120 = s.scale;
            surface.scale_known = true;
            surface.scale_timer.disarm();
            if (changed or surface.needs_draw) surface.requestDraw();
        },
    }
}

fn scaleTimeout(timer: *Loop.Timer) void {
    const surface: *Surface = @fieldParentPtr("scale_timer", timer);
    if (!surface.scale_known) {
        std.log.warn("no fractional scale from compositor, using {d}/120", .{surface.scale120});
        surface.scale_known = true;
        surface.maybeDraw();
    }
}

fn colorChanged(ctx: *anyopaque) void {
    const surface: *Surface = @ptrCast(@alignCast(ctx));
    surface.requestDraw();
}

pub fn monotonicNs() u64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) * std.time.ns_per_s + @as(u64, @intCast(ts.nsec));
}
