const std = @import("std");
const linux = std.os.linux;

const Loop = @This();

pub const Source = struct {
    ctx: *anyopaque,
    func: *const fn (ctx: *anyopaque, events: u32) void,
};

pub const Hook = struct {
    ctx: *anyopaque,
    before_wait: *const fn (ctx: *anyopaque) void,
    after_wait: *const fn (ctx: *anyopaque) void,
};

pub const readable = linux.EPOLL.IN;
pub const writable = linux.EPOLL.OUT;

epfd: i32,
running: bool = true,
hooks: [8]Hook = undefined,
hook_count: usize = 0,

pub fn init() !Loop {
    const rc = linux.epoll_create1(linux.EPOLL.CLOEXEC);
    if (linux.errno(rc) != .SUCCESS) return error.EpollCreateFailed;
    return .{ .epfd = @intCast(rc) };
}

pub fn deinit(loop: *Loop) void {
    _ = linux.close(loop.epfd);
}

pub fn addHook(loop: *Loop, hook: Hook) void {
    loop.hooks[loop.hook_count] = hook;
    loop.hook_count += 1;
}

pub fn add(loop: *Loop, fd: i32, events: u32, source: *const Source) !void {
    var ev: linux.epoll_event = .{ .events = events, .data = .{ .ptr = @intFromPtr(source) } };
    if (linux.errno(linux.epoll_ctl(loop.epfd, linux.EPOLL.CTL_ADD, fd, &ev)) != .SUCCESS) return error.EpollAddFailed;
}

pub fn modify(loop: *Loop, fd: i32, events: u32, source: *const Source) !void {
    var ev: linux.epoll_event = .{ .events = events, .data = .{ .ptr = @intFromPtr(source) } };
    if (linux.errno(linux.epoll_ctl(loop.epfd, linux.EPOLL.CTL_MOD, fd, &ev)) != .SUCCESS) return error.EpollModifyFailed;
}

pub fn remove(loop: *Loop, fd: i32) void {
    _ = linux.epoll_ctl(loop.epfd, linux.EPOLL.CTL_DEL, fd, null);
}

pub fn stop(loop: *Loop) void {
    loop.running = false;
}

pub fn iterate(loop: *Loop, timeout_ms: i32) !void {
    for (loop.hooks[0..loop.hook_count]) |h| h.before_wait(h.ctx);
    var events: [32]linux.epoll_event = undefined;
    const rc = linux.epoll_wait(loop.epfd, &events, events.len, timeout_ms);
    const n: usize = switch (linux.errno(rc)) {
        .SUCCESS => rc,
        .INTR => 0,
        else => return error.EpollWaitFailed,
    };
    for (loop.hooks[0..loop.hook_count]) |h| h.after_wait(h.ctx);
    for (events[0..n]) |ev| {
        const source: *const Source = @ptrFromInt(ev.data.ptr);
        source.func(source.ctx, ev.events);
    }
}

pub fn run(loop: *Loop) !void {
    while (loop.running) try loop.iterate(-1);
}

pub const Timer = struct {
    fd: i32,
    source: Source,
    callback: *const fn (timer: *Timer) void,

    pub fn init(timer: *Timer, loop: *Loop, callback: *const fn (timer: *Timer) void) !void {
        const rc = linux.timerfd_create(.MONOTONIC, .{ .CLOEXEC = true, .NONBLOCK = true });
        if (linux.errno(rc) != .SUCCESS) return error.TimerCreateFailed;
        timer.* = .{
            .fd = @intCast(rc),
            .source = .{ .ctx = timer, .func = fire },
            .callback = callback,
        };
        try loop.add(timer.fd, readable, &timer.source);
    }

    pub fn deinit(timer: *Timer, loop: *Loop) void {
        loop.remove(timer.fd);
        _ = linux.close(timer.fd);
    }

    pub fn arm(timer: *Timer, first_ns: u64, interval_ns: u64) void {
        const spec: linux.itimerspec = .{
            .it_value = toTimespec(@max(first_ns, 1)),
            .it_interval = toTimespec(interval_ns),
        };
        _ = linux.timerfd_settime(timer.fd, .{}, &spec, null);
    }

    pub fn disarm(timer: *Timer) void {
        const spec: linux.itimerspec = .{ .it_value = toTimespec(0), .it_interval = toTimespec(0) };
        _ = linux.timerfd_settime(timer.fd, .{}, &spec, null);
    }

    fn toTimespec(ns: u64) linux.timespec {
        return .{ .sec = @intCast(ns / std.time.ns_per_s), .nsec = @intCast(ns % std.time.ns_per_s) };
    }

    fn fire(ctx: *anyopaque, _: u32) void {
        const timer: *Timer = @ptrCast(@alignCast(ctx));
        var expirations: u64 = 0;
        _ = linux.read(timer.fd, std.mem.asBytes(&expirations), @sizeOf(u64));
        timer.callback(timer);
    }
};
