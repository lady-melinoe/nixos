const std = @import("std");
const wayland = @import("wayland");
const Client = @import("Client.zig");

const wl = wayland.client.wl;
const zwlr = wayland.client.zwlr;
const linux = std.os.linux;

const PointerFocus = @This();

pub const TapListener = struct {
    ctx: *anyopaque,
    pressed: ?*const fn (ctx: *anyopaque, surface: *wl.Surface, pos: [2]f64) void = null,
    released: *const fn (ctx: *anyopaque, surface: *wl.Surface, start: [2]f64, pos: [2]f64) void,
    moved: ?*const fn (ctx: *anyopaque) void = null,
    down: ?*const fn (ctx: *anyopaque, id: i32, surface: *wl.Surface, pos: [2]f64) void = null,
    up: ?*const fn (ctx: *anyopaque, id: i32) void = null,
    alt: ?*const fn (ctx: *anyopaque, surface: *wl.Surface, pos: [2]f64, button: u32) void = null,
    scroll: ?*const fn (ctx: *anyopaque, surface: *wl.Surface, pos: [2]f64, amount: f64) void = null,
};

pub const Press = struct {
    surface: *wl.Surface,
    start: [2]f64,
    now: [2]f64,
};

pub fn activePress(pf: *const PointerFocus) ?Press {
    return pf.touch_press orelse pf.button_press;
}

gpa: std.mem.Allocator,
client: *Client,
pointer: ?*wl.Pointer = null,
focus: ?*wl.Surface = null,
x: f64 = 0,
y: f64 = 0,
buffer: ?*wl.Buffer = null,
ping_surface: ?*wl.Surface = null,
ping_layer: ?*zwlr.LayerSurfaceV1 = null,
ping_again: bool = false,
ping_output: ?*wl.Output = null,
touch: ?*wl.Touch = null,
tap_listeners: [4]TapListener = undefined,
tap_listener_count: usize = 0,
button_press: ?Press = null,
touch_press: ?Press = null,
touch_id: i32 = 0,

pub fn create(gpa: std.mem.Allocator, client: *Client) !*PointerFocus {
    const pf = try gpa.create(PointerFocus);
    errdefer gpa.destroy(pf);
    pf.* = .{ .gpa = gpa, .client = client };
    pf.buffer = pf.makeBuffer() catch |err| blk: {
        std.log.warn("pointer focus ping buffer failed: {t}", .{err});
        break :blk null;
    };
    client.addSeatListener(.{ .ctx = pf, .capabilities = seatCaps });
    return pf;
}

pub fn destroy(pf: *PointerFocus) void {
    pf.client.removeSeatListener(pf);
    pf.dropPing();
    if (pf.pointer) |p| p.release();
    if (pf.touch) |t| t.release();
    if (pf.buffer) |b| b.destroy();
    pf.gpa.destroy(pf);
}

pub fn pointerOn(pf: *const PointerFocus, surface: *wl.Surface) ?[2]f64 {
    if (pf.focus != surface) return null;
    return .{ pf.x, pf.y };
}

pub fn requestRefocus(pf: *PointerFocus, output: *wl.Output) void {
    if (pf.buffer == null) return;
    if (pf.ping_layer != null) {
        pf.ping_again = true;
        return;
    }
    const compositor = pf.client.compositor orelse return;
    const layer_shell = pf.client.layer_shell orelse return;
    const surface = compositor.createSurface() catch return;
    const region = compositor.createRegion() catch {
        surface.destroy();
        return;
    };
    surface.setInputRegion(region);
    region.destroy();
    const layer = layer_shell.getLayerSurface(surface, output, .overlay, "melinoe-lock-ping") catch {
        surface.destroy();
        return;
    };
    layer.setListener(*PointerFocus, layerListener, pf);
    layer.setSize(1, 1);
    layer.setAnchor(.{ .top = true, .left = true });
    layer.setExclusiveZone(-1);
    layer.setKeyboardInteractivity(.none);
    surface.commit();
    pf.ping_surface = surface;
    pf.ping_layer = layer;
    pf.ping_output = output;
}

fn dropPing(pf: *PointerFocus) void {
    if (pf.ping_layer) |l| l.destroy();
    if (pf.ping_surface) |s| s.destroy();
    pf.ping_layer = null;
    pf.ping_surface = null;
}

fn layerListener(layer: *zwlr.LayerSurfaceV1, event: zwlr.LayerSurfaceV1.Event, pf: *PointerFocus) void {
    switch (event) {
        .configure => |cfg| {
            layer.ackConfigure(cfg.serial);
            if (pf.ping_surface) |s| {
                s.attach(pf.buffer, 0, 0);
                s.commit();
            }
            pf.dropPing();
            if (pf.ping_again) {
                pf.ping_again = false;
                if (pf.ping_output) |o| pf.requestRefocus(o);
            }
        },
        .closed => pf.dropPing(),
    }
}

fn makeBuffer(pf: *PointerFocus) !*wl.Buffer {
    const shm = pf.client.shm orelse return error.NoShm;
    const rc = linux.memfd_create("mel-ping", linux.MFD.CLOEXEC);
    if (linux.errno(rc) != .SUCCESS) return error.Memfd;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    if (linux.errno(linux.ftruncate(fd, 4)) != .SUCCESS) return error.Truncate;
    const pool = try shm.createPool(fd, 4);
    defer pool.destroy();
    return pool.createBuffer(0, 1, 1, 4, .argb8888);
}

fn seatCaps(ctx: *anyopaque, seat: *wl.Seat, caps: wl.Seat.Capability) void {
    const pf: *PointerFocus = @ptrCast(@alignCast(ctx));
    if (caps.pointer and pf.pointer == null) {
        const p = seat.getPointer() catch return;
        p.setListener(*PointerFocus, pointerListener, pf);
        pf.pointer = p;
    } else if (!caps.pointer) {
        if (pf.pointer) |p| p.release();
        pf.pointer = null;
        pf.focus = null;
        pf.button_press = null;
    }
    if (caps.touch and pf.touch == null) {
        const t = seat.getTouch() catch return;
        t.setListener(*PointerFocus, touchListener, pf);
        pf.touch = t;
    } else if (!caps.touch) {
        if (pf.touch) |t| t.release();
        pf.touch = null;
        pf.touch_press = null;
    }
}

fn track(press: *Press, pos: [2]f64) void {
    press.now = pos;
}

pub fn addTapListener(pf: *PointerFocus, listener: TapListener) void {
    std.debug.assert(pf.tap_listener_count < pf.tap_listeners.len);
    pf.tap_listeners[pf.tap_listener_count] = listener;
    pf.tap_listener_count += 1;
}

fn hover(pf: *PointerFocus) void {
    for (pf.tap_listeners[0..pf.tap_listener_count]) |l| if (l.moved) |moved| moved(l.ctx);
}

const pointer_id = -1;

fn down(pf: *PointerFocus, id: i32, surface: *wl.Surface, pos: [2]f64) void {
    for (pf.tap_listeners[0..pf.tap_listener_count]) |l| if (l.down) |f| f(l.ctx, id, surface, pos);
}

fn up(pf: *PointerFocus, id: i32) void {
    for (pf.tap_listeners[0..pf.tap_listener_count]) |l| if (l.up) |f| f(l.ctx, id);
}

fn begin(pf: *PointerFocus, press: Press) void {
    for (pf.tap_listeners[0..pf.tap_listener_count]) |l| if (l.pressed) |f| f(l.ctx, press.surface, press.start);
}

fn finish(pf: *PointerFocus, press: ?Press) void {
    const p = press orelse return;
    for (pf.tap_listeners[0..pf.tap_listener_count]) |l| l.released(l.ctx, p.surface, p.start, p.now);
}

fn touchListener(_: *wl.Touch, event: wl.Touch.Event, pf: *PointerFocus) void {
    switch (event) {
        .down => |d| {
            const surface = d.surface orelse return;
            const pos = [2]f64{ d.x.toDouble(), d.y.toDouble() };
            pf.down(d.id, surface, pos);
            if (pf.touch_press != null) return;
            pf.touch_id = d.id;
            pf.touch_press = .{ .surface = surface, .start = pos, .now = pos };
            pf.begin(pf.touch_press.?);
        },
        .motion => |m| if (pf.touch_press) |*p| if (m.id == pf.touch_id) track(p, .{ m.x.toDouble(), m.y.toDouble() }),
        .up => |u| {
            pf.up(u.id);
            if (u.id != pf.touch_id) return;
            const p = pf.touch_press;
            pf.touch_press = null;
            pf.finish(p);
        },
        .cancel => {
            pf.touch_press = null;
            var id: i32 = 0;
            while (id < 16) : (id += 1) pf.up(id);
        },
        else => {},
    }
}

fn pointerListener(_: *wl.Pointer, event: wl.Pointer.Event, pf: *PointerFocus) void {
    switch (event) {
        .enter => |e| {
            pf.focus = e.surface;
            pf.x = e.surface_x.toDouble();
            pf.y = e.surface_y.toDouble();
            pf.hover();
        },
        .leave => {
            pf.focus = null;
            pf.button_press = null;
            pf.up(pointer_id);
            pf.hover();
        },
        .motion => |m| {
            pf.x = m.surface_x.toDouble();
            pf.y = m.surface_y.toDouble();
            if (pf.button_press) |*p| track(p, .{ pf.x, pf.y });
            pf.hover();
        },
        .axis => |a| if (a.axis == .vertical_scroll) {
            const surface = pf.focus orelse return;
            for (pf.tap_listeners[0..pf.tap_listener_count]) |l| if (l.scroll) |f| f(l.ctx, surface, .{ pf.x, pf.y }, a.value.toDouble());
        },
        .button => |b| if (b.button == 0x111 or b.button == 0x112) {
            if (b.state != .released) return;
            const surface = pf.focus orelse return;
            for (pf.tap_listeners[0..pf.tap_listener_count]) |l| if (l.alt) |f| f(l.ctx, surface, .{ pf.x, pf.y }, b.button);
        } else if (b.button == 0x110) {
            if (b.state == .pressed) {
                const surface = pf.focus orelse return;
                pf.button_press = .{ .surface = surface, .start = .{ pf.x, pf.y }, .now = .{ pf.x, pf.y } };
                pf.down(pointer_id, surface, .{ pf.x, pf.y });
                pf.begin(pf.button_press.?);
            } else {
                const p = pf.button_press;
                pf.button_press = null;
                pf.up(pointer_id);
                pf.finish(p);
            }
        },
        else => {},
    }
}
