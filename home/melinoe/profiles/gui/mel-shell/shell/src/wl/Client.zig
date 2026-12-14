const std = @import("std");
const wayland = @import("wayland");
const Loop = @import("../Loop.zig");

const wl = wayland.client.wl;
const wp = wayland.client.wp;
const ext = wayland.client.ext;
const xdg = wayland.client.xdg;
const zwlr = wayland.client.zwlr;
const zxdg = wayland.client.zxdg;
const zwp = wayland.client.zwp;

const Client = @This();

pub const Output = struct {
    client: *Client,
    global_name: u32,
    wl_output: *wl.Output,
    xdg_output: ?*zxdg.OutputV1 = null,
    logical_width: i32 = 0,
    logical_height: i32 = 0,
    sdr_white_nits: ?f32 = null,
    name: []u8 = &.{},
    description: []u8 = &.{},
    width: i32 = 0,
    height: i32 = 0,
    refresh_mhz: i32 = 0,
    scale: i32 = 1,
    ready: bool = false,

    pub fn fractionalScale(output: *const Output) f32 {
        if (output.logical_width <= 0) return @floatFromInt(output.scale);
        return @as(f32, @floatFromInt(output.width)) / @as(f32, @floatFromInt(output.logical_width));
    }
};

pub const SeatListener = struct {
    ctx: *anyopaque,
    capabilities: *const fn (ctx: *anyopaque, seat: *wl.Seat, caps: wl.Seat.Capability) void,
};

pub const Listener = struct {
    ctx: *anyopaque,
    output_added: *const fn (ctx: *anyopaque, output: *Output) void,
    output_removed: *const fn (ctx: *anyopaque, output: *Output) void,
};

gpa: std.mem.Allocator,
display: *wl.Display,
registry: *wl.Registry,
source: Loop.Source = undefined,
read_prepared: bool = false,

compositor: ?*wl.Compositor = null,
viewporter: ?*wp.Viewporter = null,
fractional_scale: ?*wp.FractionalScaleManagerV1 = null,
session_lock: ?*ext.SessionLockManagerV1 = null,
color_manager: ?*wp.ColorManagerV1 = null,
layer_shell: ?*zwlr.LayerShellV1 = null,
xdg_output_manager: ?*zxdg.OutputManagerV1 = null,
seat: ?*wl.Seat = null,
seat_caps: wl.Seat.Capability = .{},
seat_listeners: [4]SeatListener = undefined,
seat_listener_count: usize = 0,
shm: ?*wl.Shm = null,
virtual_keyboard: ?*zwp.VirtualKeyboardManagerV1 = null,
wm_base: ?*xdg.WmBase = null,

outputs: std.ArrayList(*Output) = .empty,
listener: ?Listener = null,

pub fn create(gpa: std.mem.Allocator) !*Client {
    const display = try wl.Display.connect(null);
    errdefer display.disconnect();
    const client = try gpa.create(Client);
    client.* = .{
        .gpa = gpa,
        .display = display,
        .registry = try display.getRegistry(),
    };
    client.registry.setListener(*Client, registryListener, client);
    if (display.roundtrip() != .SUCCESS) return error.RoundtripFailed;
    for (client.outputs.items) |output| client.watchLogical(output);
    if (display.roundtrip() != .SUCCESS) return error.RoundtripFailed;
    if (client.compositor == null) return error.NoCompositor;
    return client;
}

pub fn destroy(client: *Client) void {
    for (client.outputs.items) |output| client.freeOutput(output);
    client.outputs.deinit(client.gpa);
    client.registry.destroy();
    client.display.disconnect();
    client.gpa.destroy(client);
}

pub fn attach(client: *Client, loop: *Loop) !void {
    client.source = .{ .ctx = client, .func = onReadable };
    try loop.add(client.display.getFd(), Loop.readable, &client.source);
    loop.addHook(.{ .ctx = client, .before_wait = beforeWait, .after_wait = afterWait });
}

fn beforeWait(ctx: *anyopaque) void {
    const client: *Client = @ptrCast(@alignCast(ctx));
    while (!client.display.prepareRead()) _ = client.display.dispatchPending();
    client.read_prepared = true;
    _ = client.display.flush();
}

fn onReadable(_: *anyopaque, _: u32) void {}

fn afterWait(ctx: *anyopaque) void {
    const client: *Client = @ptrCast(@alignCast(ctx));
    if (client.read_prepared) {
        client.read_prepared = false;
        var pfd = [_]std.os.linux.pollfd{.{ .fd = client.display.getFd(), .events = std.os.linux.POLL.IN, .revents = 0 }};
        const rc = std.os.linux.poll(&pfd, 1, 0);
        if (std.os.linux.errno(rc) == .SUCCESS and rc > 0 and pfd[0].revents & std.os.linux.POLL.IN != 0) {
            _ = client.display.readEvents();
        } else {
            client.display.cancelRead();
        }
    }
    _ = client.display.dispatchPending();
}

fn registryListener(registry: *wl.Registry, event: wl.Registry.Event, client: *Client) void {
    switch (event) {
        .global => |g| {
            const iface = std.mem.span(g.interface);
            if (eql(iface, wl.Compositor.interface.name)) {
                client.compositor = registry.bind(g.name, wl.Compositor, @min(g.version, 6)) catch return;
            } else if (eql(iface, wp.Viewporter.interface.name)) {
                client.viewporter = registry.bind(g.name, wp.Viewporter, 1) catch return;
            } else if (eql(iface, wp.FractionalScaleManagerV1.interface.name)) {
                client.fractional_scale = registry.bind(g.name, wp.FractionalScaleManagerV1, 1) catch return;
            } else if (eql(iface, ext.SessionLockManagerV1.interface.name)) {
                client.session_lock = registry.bind(g.name, ext.SessionLockManagerV1, 1) catch return;
            } else if (eql(iface, wp.ColorManagerV1.interface.name)) {
                client.color_manager = registry.bind(g.name, wp.ColorManagerV1, 1) catch return;
            } else if (eql(iface, zwlr.LayerShellV1.interface.name)) {
                client.layer_shell = registry.bind(g.name, zwlr.LayerShellV1, @min(g.version, 4)) catch return;
            } else if (eql(iface, wl.Seat.interface.name)) {
                if (client.seat == null) {
                    const seat = registry.bind(g.name, wl.Seat, @min(g.version, 7)) catch return;
                    seat.setListener(*Client, seatListener, client);
                    client.seat = seat;
                }
            } else if (eql(iface, zwp.VirtualKeyboardManagerV1.interface.name)) {
                client.virtual_keyboard = registry.bind(g.name, zwp.VirtualKeyboardManagerV1, 1) catch return;
            } else if (eql(iface, wl.Shm.interface.name)) {
                client.shm = registry.bind(g.name, wl.Shm, 1) catch return;
            } else if (eql(iface, zxdg.OutputManagerV1.interface.name)) {
                client.xdg_output_manager = registry.bind(g.name, zxdg.OutputManagerV1, @min(g.version, 3)) catch return;
            } else if (eql(iface, xdg.WmBase.interface.name)) {
                const wm_base = registry.bind(g.name, xdg.WmBase, 2) catch return;
                wm_base.setListener(?*anyopaque, wmBaseListener, null);
                client.wm_base = wm_base;
            } else if (eql(iface, wl.Output.interface.name)) {
                client.addOutput(g.name, g.version) catch |err| std.log.err("output bind failed: {}", .{err});
            }
        },
        .global_remove => |g| {
            for (client.outputs.items, 0..) |output, i| {
                if (output.global_name != g.name) continue;
                _ = client.outputs.swapRemove(i);
                if (output.ready) if (client.listener) |l| l.output_removed(l.ctx, output);
                client.freeOutput(output);
                break;
            }
        },
    }
}

fn seatListener(seat: *wl.Seat, event: wl.Seat.Event, client: *Client) void {
    switch (event) {
        .capabilities => |c| {
            client.seat_caps = c.capabilities;
            for (client.seat_listeners[0..client.seat_listener_count]) |l| l.capabilities(l.ctx, seat, c.capabilities);
        },
        .name => {},
    }
}

pub fn addSeatListener(client: *Client, listener: SeatListener) void {
    std.debug.assert(client.seat_listener_count < client.seat_listeners.len);
    client.seat_listeners[client.seat_listener_count] = listener;
    client.seat_listener_count += 1;
    if (client.seat) |seat| listener.capabilities(listener.ctx, seat, client.seat_caps);
}

pub fn removeSeatListener(client: *Client, ctx: *anyopaque) void {
    var i: usize = 0;
    while (i < client.seat_listener_count) {
        if (client.seat_listeners[i].ctx == ctx) {
            client.seat_listener_count -= 1;
            client.seat_listeners[i] = client.seat_listeners[client.seat_listener_count];
        } else i += 1;
    }
}

fn wmBaseListener(wm_base: *xdg.WmBase, event: xdg.WmBase.Event, _: ?*anyopaque) void {
    switch (event) {
        .ping => |p| wm_base.pong(p.serial),
    }
}

pub fn outputFor(client: *Client, wl_output: *wl.Output) ?*Output {
    for (client.outputs.items) |o| if (o.wl_output == wl_output) return o;
    return null;
}

fn addOutput(client: *Client, global_name: u32, version: u32) !void {
    if (version < 4) return error.OutputTooOld;
    const output = try client.gpa.create(Output);
    errdefer client.gpa.destroy(output);
    output.* = .{
        .client = client,
        .global_name = global_name,
        .wl_output = try client.registry.bind(global_name, wl.Output, 4),
    };
    try client.outputs.append(client.gpa, output);
    output.wl_output.setListener(*Output, outputListener, output);
    client.watchLogical(output);
}

fn watchLogical(client: *Client, output: *Output) void {
    if (output.xdg_output != null) return;
    const manager = client.xdg_output_manager orelse return;
    const xo = manager.getXdgOutput(output.wl_output) catch return;
    xo.setListener(*Output, xdgOutputListener, output);
    output.xdg_output = xo;
}

fn xdgOutputListener(_: *zxdg.OutputV1, event: zxdg.OutputV1.Event, output: *Output) void {
    switch (event) {
        .logical_size => |s| {
            output.logical_width = s.width;
            output.logical_height = s.height;
        },
        else => {},
    }
}

fn freeOutput(client: *Client, output: *Output) void {
    if (output.xdg_output) |xo| xo.destroy();
    output.wl_output.release();
    client.gpa.free(output.name);
    client.gpa.free(output.description);
    client.gpa.destroy(output);
}

fn outputListener(_: *wl.Output, event: wl.Output.Event, output: *Output) void {
    const gpa = output.client.gpa;
    switch (event) {
        .geometry => {},
        .mode => |m| if (m.flags.current) {
            output.width = m.width;
            output.height = m.height;
            output.refresh_mhz = m.refresh;
        },
        .scale => |s| output.scale = s.factor,
        .name => |n| {
            gpa.free(output.name);
            output.name = gpa.dupe(u8, std.mem.span(n.name)) catch &.{};
        },
        .description => |d| {
            gpa.free(output.description);
            output.description = gpa.dupe(u8, std.mem.span(d.description)) catch &.{};
        },
        .done => if (!output.ready) {
            output.ready = true;
            if (output.client.listener) |l| l.output_added(l.ctx, output);
        },
    }
}

fn eql(a: []const u8, b: [*:0]const u8) bool {
    return std.mem.eql(u8, a, std.mem.span(b));
}
