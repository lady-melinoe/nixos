const std = @import("std");
const c = @import("c");
const Loop = @import("../Loop.zig");

const linux = std.os.linux;
const Audio = @This();

pub const Device = struct {
    volume: f32 = 0,
    muted: bool = false,
    present: bool = false,
    channels: u8 = 0,
};

pub const State = struct {
    sink: Device = .{},
    source: Device = .{},
};

pub const Listener = struct {
    ctx: *anyopaque,
    changed: *const fn (ctx: *anyopaque) void,
};

gpa: std.mem.Allocator,
loop: *Loop,
listener: Listener,
mainloop: *c.pa_threaded_mainloop,
context: *c.pa_context,
wake_fd: i32,
source: Loop.Source = undefined,
shared: State = .{},
state: State = .{},

pub fn create(gpa: std.mem.Allocator, loop: *Loop, listener: Listener) !*Audio {
    const audio = try gpa.create(Audio);
    errdefer gpa.destroy(audio);
    const rc = linux.eventfd(0, linux.EFD.CLOEXEC | linux.EFD.NONBLOCK);
    if (linux.errno(rc) != .SUCCESS) return error.EventFd;
    const fd: i32 = @intCast(rc);
    errdefer _ = linux.close(fd);
    const mainloop = c.pa_threaded_mainloop_new() orelse return error.PulseAudio;
    errdefer c.pa_threaded_mainloop_free(mainloop);
    const context = c.pa_context_new(c.pa_threaded_mainloop_get_api(mainloop), "mel-shell") orelse return error.PulseAudio;
    errdefer c.pa_context_unref(context);
    audio.* = .{ .gpa = gpa, .loop = loop, .listener = listener, .mainloop = mainloop, .context = context, .wake_fd = fd };
    audio.source = .{ .ctx = audio, .func = onWake };
    c.pa_context_set_state_callback(context, onState, audio);
    if (c.pa_context_connect(context, null, c.PA_CONTEXT_NOFAIL, null) < 0) return error.PulseAudio;
    try loop.add(fd, Loop.readable, &audio.source);
    errdefer loop.remove(fd);
    if (c.pa_threaded_mainloop_start(mainloop) < 0) return error.PulseAudio;
    return audio;
}

pub fn destroy(audio: *Audio) void {
    c.pa_threaded_mainloop_stop(audio.mainloop);
    c.pa_context_disconnect(audio.context);
    c.pa_context_unref(audio.context);
    c.pa_threaded_mainloop_free(audio.mainloop);
    audio.loop.remove(audio.wake_fd);
    _ = linux.close(audio.wake_fd);
    audio.gpa.destroy(audio);
}

pub fn step(audio: *Audio, steps: i32) void {
    const unit = 0.01;
    const sink = audio.state.sink;
    if (!sink.present or steps == 0) return;
    const current = @round(sink.volume / unit);
    const next = std.math.clamp((current + @as(f32, @floatFromInt(steps))) * unit, 0, 1);
    var volume: c.pa_cvolume = undefined;
    _ = c.pa_cvolume_set(&volume, sink.channels, @intFromFloat(@round(next * @as(f32, @floatFromInt(c.PA_VOLUME_NORM)))));
    c.pa_threaded_mainloop_lock(audio.mainloop);
    defer c.pa_threaded_mainloop_unlock(audio.mainloop);
    if (c.pa_context_get_state(audio.context) != c.PA_CONTEXT_READY) return;
    if (c.pa_context_set_sink_volume_by_name(audio.context, "@DEFAULT_SINK@", &volume, null, null)) |op| c.pa_operation_unref(op);
    audio.state.sink.volume = next;
}

fn onWake(ctx: *anyopaque, _: u32) void {
    const audio: *Audio = @ptrCast(@alignCast(ctx));
    var count: u64 = 0;
    _ = linux.read(audio.wake_fd, std.mem.asBytes(&count), 8);
    c.pa_threaded_mainloop_lock(audio.mainloop);
    audio.state = audio.shared;
    c.pa_threaded_mainloop_unlock(audio.mainloop);
    audio.listener.changed(audio.listener.ctx);
}

fn wake(audio: *Audio) void {
    const one: u64 = 1;
    _ = linux.write(audio.wake_fd, std.mem.asBytes(&one), 8);
}

fn query(audio: *Audio) void {
    if (c.pa_context_get_sink_info_by_name(audio.context, "@DEFAULT_SINK@", onSink, audio)) |op| c.pa_operation_unref(op);
    if (c.pa_context_get_source_info_by_name(audio.context, "@DEFAULT_SOURCE@", onSource, audio)) |op| c.pa_operation_unref(op);
}

fn onState(context: ?*c.pa_context, userdata: ?*anyopaque) callconv(.c) void {
    const audio: *Audio = @ptrCast(@alignCast(userdata));
    if (c.pa_context_get_state(context) != c.PA_CONTEXT_READY) return;
    c.pa_context_set_subscribe_callback(context, onEvent, audio);
    const mask = c.PA_SUBSCRIPTION_MASK_SINK | c.PA_SUBSCRIPTION_MASK_SOURCE | c.PA_SUBSCRIPTION_MASK_SERVER;
    if (c.pa_context_subscribe(context, mask, null, null)) |op| c.pa_operation_unref(op);
    audio.query();
}

fn onEvent(_: ?*c.pa_context, _: c.pa_subscription_event_type_t, _: u32, userdata: ?*anyopaque) callconv(.c) void {
    const audio: *Audio = @ptrCast(@alignCast(userdata));
    audio.query();
}

fn device(info: anytype) Device {
    return .{
        .volume = @as(f32, @floatFromInt(c.pa_cvolume_avg(&info.volume))) / @as(f32, @floatFromInt(c.PA_VOLUME_NORM)),
        .muted = info.mute != 0,
        .present = true,
        .channels = info.volume.channels,
    };
}

fn onSink(_: ?*c.pa_context, info: [*c]const c.pa_sink_info, eol: c_int, userdata: ?*anyopaque) callconv(.c) void {
    const audio: *Audio = @ptrCast(@alignCast(userdata));
    if (eol != 0 or info == null) return;
    audio.shared.sink = device(info.*);
    audio.wake();
}

fn onSource(_: ?*c.pa_context, info: [*c]const c.pa_source_info, eol: c_int, userdata: ?*anyopaque) callconv(.c) void {
    const audio: *Audio = @ptrCast(@alignCast(userdata));
    if (eol != 0 or info == null) return;
    audio.shared.source = device(info.*);
    audio.wake();
}
