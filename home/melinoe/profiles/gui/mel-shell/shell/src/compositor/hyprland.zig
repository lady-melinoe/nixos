const std = @import("std");
const linux = std.os.linux;

pub const Monitor = struct {
    name: []const u8,
    sdrMaxLuminance: f64 = 0,
    sdrMinLuminance: f64 = 0,
    colorManagementPreset: []const u8 = "",
};

fn connectTo(runtime: []const u8, signature: []const u8, socket: []const u8) !i32 {
    var addr: linux.sockaddr.un = .{ .path = @splat(0) };
    _ = try std.fmt.bufPrint(addr.path[0 .. addr.path.len - 1], "{s}/hypr/{s}/{s}", .{ runtime, signature, socket });
    const rc = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
    if (linux.errno(rc) != .SUCCESS) return error.Socket;
    const fd: i32 = @intCast(rc);
    if (linux.errno(linux.connect(fd, @ptrCast(&addr), @sizeOf(linux.sockaddr.un))) != .SUCCESS) {
        _ = linux.close(fd);
        return error.Connect;
    }
    return fd;
}

fn connect(environ: *const std.process.Environ.Map, socket: []const u8) !i32 {
    const runtime = environ.get("XDG_RUNTIME_DIR") orelse return error.NoRuntimeDir;
    if (environ.get("HYPRLAND_INSTANCE_SIGNATURE")) |sig| {
        if (connectTo(runtime, sig, socket)) |fd| return fd else |_| {}
    }
    var dir_buf: [256]u8 = undefined;
    const dir_len = (try std.fmt.bufPrint(dir_buf[0 .. dir_buf.len - 1], "{s}/hypr", .{runtime})).len;
    dir_buf[dir_len] = 0;
    const dir_path: [*:0]const u8 = @ptrCast(&dir_buf);
    const dir_rc = linux.open(dir_path, .{ .DIRECTORY = true, .CLOEXEC = true }, 0);
    if (linux.errno(dir_rc) != .SUCCESS) return error.NotHyprland;
    const dir_fd: i32 = @intCast(dir_rc);
    defer _ = linux.close(dir_fd);
    var buf: [4096]u8 align(8) = undefined;
    while (true) {
        const n = linux.getdents64(dir_fd, &buf, buf.len);
        if (linux.errno(n) != .SUCCESS or n == 0) break;
        var off: usize = 0;
        while (off < n) {
            const entry: *align(1) const linux.dirent64 = @ptrCast(&buf[off]);
            off += entry.reclen;
            const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&entry.name)), 0);
            if (name[0] == '.') continue;
            if (connectTo(runtime, name, socket)) |fd| return fd else |_| {}
        }
    }
    return error.NotHyprland;
}

pub fn request(gpa: std.mem.Allocator, environ: *const std.process.Environ.Map, command: []const u8) ![]u8 {
    const fd = try connect(environ, ".socket.sock");
    defer _ = linux.close(fd);

    var sent: usize = 0;
    while (sent < command.len) {
        const n = linux.write(fd, command[sent..].ptr, command.len - sent);
        if (linux.errno(n) != .SUCCESS) return error.Write;
        sent += n;
    }

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var buf: [16 * 1024]u8 = undefined;
    while (true) {
        const n = linux.read(fd, &buf, buf.len);
        if (linux.errno(n) != .SUCCESS) return error.Read;
        if (n == 0) break;
        try out.appendSlice(gpa, buf[0..n]);
    }
    return out.toOwnedSlice(gpa);
}

pub fn sdrWhite(gpa: std.mem.Allocator, environ: *const std.process.Environ.Map, output_name: []const u8) ?f32 {
    const body = request(gpa, environ, "j/monitors") catch |err| {
        std.log.warn("hyprland ipc: {t}", .{err});
        return null;
    };
    defer gpa.free(body);
    const parsed = std.json.parseFromSlice([]Monitor, gpa, body, .{ .ignore_unknown_fields = true }) catch |err| {
        std.log.warn("hyprland monitors json: {t} ({d} bytes: {s})", .{ err, body.len, body[0..@min(body.len, 200)] });
        return null;
    };
    defer parsed.deinit();
    for (parsed.value) |m| {
        if (!std.mem.eql(u8, m.name, output_name)) continue;
        if (m.sdrMaxLuminance > 0) return @floatCast(m.sdrMaxLuminance);
    }
    return null;
}

pub fn connectEvents(environ: *const std.process.Environ.Map) !i32 {
    return connect(environ, ".socket2.sock");
}
