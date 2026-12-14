const std = @import("std");
const c = @import("c");
const Loop = @import("../Loop.zig");

const linux = std.os.linux;

const Auth = @This();

pub const Kind = enum { password, fingerprint };
pub const Result = enum(u8) { pending, success, wrong, max_tries, failed };

pub const Listener = struct {
    ctx: *anyopaque,
    finished: *const fn (ctx: *anyopaque, kind: Kind, result: Result) void,
    error_message: *const fn (ctx: *anyopaque, kind: Kind) void,
};

const Job = struct {
    kind: Kind,
    service: [:0]const u8,
    user: [256:0]u8 = @splat(0),
    password: [512:0]u8 = @splat(0),
    responded: bool = false,
    wake_fd: i32,
    errors: std.atomic.Value(u32) = .init(0),
    errors_seen: u32 = 0,
    result: std.atomic.Value(Result) = .init(.pending),
    cancelled: bool = false,
};

gpa: std.mem.Allocator,
loop: *Loop,
listener: Listener,
event_fd: i32,
source: Loop.Source = undefined,
jobs: std.ArrayList(*Job) = .empty,
password_service: [:0]const u8 = "mel-shell",
fingerprint_service: [:0]const u8 = "mel-shell-fprint",

pub fn create(gpa: std.mem.Allocator, loop: *Loop, listener: Listener) !*Auth {
    const auth = try gpa.create(Auth);
    errdefer gpa.destroy(auth);
    const rc = linux.eventfd(0, linux.EFD.CLOEXEC | linux.EFD.NONBLOCK);
    if (linux.errno(rc) != .SUCCESS) return error.EventFd;
    auth.* = .{ .gpa = gpa, .loop = loop, .listener = listener, .event_fd = @intCast(rc) };
    auth.source = .{ .ctx = auth, .func = onEvent };
    try loop.add(auth.event_fd, Loop.readable, &auth.source);
    return auth;
}

pub fn destroy(auth: *Auth) void {
    auth.loop.remove(auth.event_fd);
    for (auth.jobs.items) |job| job.cancelled = true;
    auth.jobs.deinit(auth.gpa);
    _ = linux.close(auth.event_fd);
    auth.gpa.destroy(auth);
}

pub fn busy(auth: *const Auth, kind: Kind) bool {
    for (auth.jobs.items) |job| if (job.kind == kind and !job.cancelled) return true;
    return false;
}

pub fn start(auth: *Auth, kind: Kind, password: []const u8) !void {
    const job = try auth.gpa.create(Job);
    errdefer auth.gpa.destroy(job);
    job.* = .{
        .kind = kind,
        .service = if (kind == .password) auth.password_service else auth.fingerprint_service,
        .wake_fd = auth.event_fd,
    };
    if (password.len > job.password.len) return error.PasswordTooLong;
    @memcpy(job.password[0..password.len], password);
    const pw = c.getpwuid(c.getuid()) orelse return error.NoUser;
    const name = std.mem.span(pw.*.pw_name);
    if (name.len > job.user.len) return error.UserTooLong;
    @memcpy(job.user[0..name.len], name);

    try auth.jobs.append(auth.gpa, job);
    errdefer _ = auth.jobs.pop();
    const thread = try std.Thread.spawn(.{}, worker, .{job});
    thread.detach();
}

pub fn cancel(auth: *Auth, kind: Kind) void {
    for (auth.jobs.items) |job| if (job.kind == kind) {
        job.cancelled = true;
    };
}

fn onEvent(ctx: *anyopaque, _: u32) void {
    const auth: *Auth = @ptrCast(@alignCast(ctx));
    var count: u64 = 0;
    _ = linux.read(auth.event_fd, @ptrCast(&count), 8);
    var i: usize = 0;
    while (i < auth.jobs.items.len) {
        const job = auth.jobs.items[i];
        const errors = job.errors.load(.acquire);
        if (errors != job.errors_seen) {
            job.errors_seen = errors;
            if (!job.cancelled) auth.listener.error_message(auth.listener.ctx, job.kind);
        }
        const result = job.result.load(.acquire);
        if (result == .pending) {
            i += 1;
            continue;
        }
        _ = auth.jobs.orderedRemove(i);
        const kind = job.kind;
        const cancelled = job.cancelled;
        std.crypto.secureZero(u8, &job.password);
        auth.gpa.destroy(job);
        if (!cancelled) auth.listener.finished(auth.listener.ctx, kind, result);
    }
}

fn wake(fd: i32) void {
    const one: u64 = 1;
    _ = linux.write(fd, @ptrCast(&one), 8);
}

fn worker(job: *Job) void {
    const fd = job.wake_fd;
    var conv: c.struct_pam_conv = .{ .conv = converse, .appdata_ptr = job };
    var handle: ?*c.pam_handle_t = null;
    var rc = c.pam_start(job.service.ptr, &job.user, &conv, &handle);
    var result: Result = .failed;
    if (rc == c.PAM_SUCCESS) {
        rc = c.pam_authenticate(handle, 0);
        result = switch (rc) {
            c.PAM_SUCCESS => .success,
            c.PAM_MAXTRIES => .max_tries,
            c.PAM_AUTH_ERR, c.PAM_USER_UNKNOWN, c.PAM_CRED_INSUFFICIENT => .wrong,
            else => .failed,
        };
        if (result != .success) std.log.info("pam {s}: {s}", .{ job.service, c.pam_strerror(handle, rc) });
        _ = c.pam_end(handle, rc);
    }
    std.crypto.secureZero(u8, &job.password);
    job.result.store(result, .release);
    wake(fd);
}

fn converse(num: c_int, messages: [*c][*c]const c.struct_pam_message, responses: [*c][*c]c.struct_pam_response, data: ?*anyopaque) callconv(.c) c_int {
    const job: *Job = @ptrCast(@alignCast(data));
    const n: usize = @intCast(num);
    const out: [*c]c.struct_pam_response = @ptrCast(@alignCast(c.calloc(n, @sizeOf(c.struct_pam_response)) orelse return c.PAM_BUF_ERR));
    for (0..n) |i| {
        const msg = messages[i];
        switch (msg.*.msg_style) {
            c.PAM_PROMPT_ECHO_OFF, c.PAM_PROMPT_ECHO_ON => {
                if (job.responded or job.kind == .fingerprint) {
                    freeResponses(out, n);
                    return c.PAM_CONV_ERR;
                }
                job.responded = true;
                out[i].resp = c.strdup(&job.password);
                if (out[i].resp == null) {
                    freeResponses(out, n);
                    return c.PAM_BUF_ERR;
                }
            },
            c.PAM_ERROR_MSG => {
                _ = job.errors.fetchAdd(1, .release);
                wake(job.wake_fd);
            },
            else => {},
        }
    }
    responses.* = out;
    return c.PAM_SUCCESS;
}

fn freeResponses(out: [*c]c.struct_pam_response, n: usize) void {
    for (0..n) |i| if (out[i].resp) |r| {
        _ = c.memset(r, 0, c.strlen(r));
        c.free(r);
    };
    c.free(out);
}
