const std = @import("std");
const Loop = @import("Loop.zig");

const linux = std.os.linux;
const Signals = @This();

pub const Handler = struct {
    ctx: *anyopaque,
    func: *const fn (ctx: *anyopaque, signal: u32) void,
};

fd: i32 = -1,
source: Loop.Source = undefined,
handler: Handler = undefined,

pub fn set(signals: []const linux.SIG) linux.sigset_t {
    var mask = linux.sigemptyset();
    for (signals) |signal| linux.sigaddset(&mask, signal);
    return mask;
}

pub fn block(mask: *const linux.sigset_t) void {
    _ = linux.sigprocmask(linux.SIG.BLOCK, mask, null);
}

pub fn listen(self: *Signals, loop: *Loop, mask: *const linux.sigset_t, handler: Handler) !void {
    self.fd = @intCast(linux.signalfd(-1, mask, linux.SFD.CLOEXEC | linux.SFD.NONBLOCK));
    self.handler = handler;
    self.source = .{ .ctx = self, .func = onReadable };
    try loop.add(self.fd, Loop.readable, &self.source);
}

pub fn close(self: *Signals) void {
    if (self.fd >= 0) _ = linux.close(self.fd);
    self.fd = -1;
}

fn onReadable(ctx: *anyopaque, _: u32) void {
    const self: *Signals = @ptrCast(@alignCast(ctx));
    var info: linux.signalfd_siginfo = undefined;
    _ = linux.read(self.fd, @ptrCast(&info), @sizeOf(linux.signalfd_siginfo));
    self.handler.func(self.handler.ctx, info.signo);
}
