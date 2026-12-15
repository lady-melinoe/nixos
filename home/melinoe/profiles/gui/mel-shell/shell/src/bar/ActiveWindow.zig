const std = @import("std");
const Loop = @import("../Loop.zig");
const hyprland = @import("../compositor/hyprland.zig");
const utf8 = @import("../text/utf8.zig");

const linux = std.os.linux;
const ActiveWindow = @This();

const idle_title = "Trans Lives Matter <3";

const icons = [_][2][]const u8{
    .{ "librewolf", "\u{f269}" },
    .{ "krita", "\u{f1fc}" },
    .{ "com.mitchellh.ghostty", "\u{e795}" },
    .{ "emacs", "\u{e632}" },
    .{ "vesktop", "\u{f392}" },
    .{ "GitKraken", "\u{f3a6}" },
    .{ "Spotify", "\u{f1bc}" },
    .{ "org.twosheds.iwgtk", "\u{f1eb}" },
};

pub const Listener = struct {
    ctx: *anyopaque,
    changed: *const fn (ctx: *anyopaque) void,
    focus_moved: *const fn (ctx: *anyopaque) void,
};

gpa: std.mem.Allocator,
loop: *Loop,
environ: *const std.process.Environ.Map,
listener: Listener,
focused: u64 = 0,
fd: i32 = -1,
source: Loop.Source = undefined,
line: [4096]u8 = undefined,
line_len: usize = 0,
line_overflow: bool = false,
class: [128]u8 = undefined,
class_len: usize = 0,
title: [1024]u8 = undefined,
title_len: usize = 0,

pub fn connect(window: *ActiveWindow) !void {
    const fd = try hyprland.connectEvents(window.environ);
    errdefer _ = linux.close(fd);
    window.source = .{ .ctx = window, .func = onEvents };
    try window.loop.add(fd, Loop.readable, &window.source);
    window.fd = fd;

    const body = hyprland.request(window.gpa, window.environ, "j/activewindow") catch return;
    defer window.gpa.free(body);
    const Window = struct { class: []const u8 = "", title: []const u8 = "" };
    const parsed = std.json.parseFromSlice(Window, window.gpa, body, .{ .ignore_unknown_fields = true }) catch return;
    defer parsed.deinit();
    window.set(parsed.value.class, parsed.value.title);
}

pub fn disconnect(window: *ActiveWindow) void {
    if (window.fd < 0) return;
    window.loop.remove(window.fd);
    _ = linux.close(window.fd);
    window.fd = -1;
}

pub fn label(window: *const ActiveWindow, buf: []u8) []const u8 {
    const class = window.class[0..window.class_len];
    const title = window.title[0..window.title_len];
    if (class.len == 0 and title.len == 0) return idle_title;
    for (icons) |entry| {
        if (std.mem.eql(u8, entry[0], class)) return std.fmt.bufPrint(buf, "{s} {s}", .{ entry[1], title }) catch title;
    }
    return if (title.len > 0) title else class;
}

fn onEvents(ctx: *anyopaque, _: u32) void {
    const window: *ActiveWindow = @ptrCast(@alignCast(ctx));
    var buf: [4096]u8 = undefined;
    const n = linux.read(window.fd, &buf, buf.len);
    if (linux.errno(n) != .SUCCESS or n == 0) {
        std.log.warn("bar: hyprland event socket closed", .{});
        window.disconnect();
        return;
    }
    for (buf[0..n]) |byte| {
        if (byte == '\n') {
            if (!window.line_overflow) window.event(window.line[0..window.line_len]);
            window.line_len = 0;
            window.line_overflow = false;
        } else if (window.line_len < window.line.len) {
            window.line[window.line_len] = byte;
            window.line_len += 1;
        } else window.line_overflow = true;
    }
}

fn event(window: *ActiveWindow, text: []const u8) void {
    const split = std.mem.indexOf(u8, text, ">>") orelse return;
    const name = text[0..split];
    const data = std.mem.trim(u8, text[split + 2 ..], " \r");
    if (std.mem.eql(u8, name, "activewindow")) {
        const comma = std.mem.indexOfScalar(u8, data, ',') orelse data.len;
        window.set(data[0..comma], if (comma < data.len) data[comma + 1 ..] else "");
    } else if (std.mem.eql(u8, name, "activewindowv2") and data.len > 0) {
        const address = std.fmt.parseInt(u64, data, 16) catch return;
        if (address == window.focused) return;
        window.focused = address;
        window.listener.focus_moved(window.listener.ctx);
    } else if (std.mem.eql(u8, name, "closewindow") or
        (std.mem.eql(u8, name, "activewindowv2") and data.len == 0) or
        (std.mem.eql(u8, name, "workspace") and (data.len == 0 or std.mem.eql(u8, data, "0"))))
    {
        window.set("", "");
    }
}

fn set(window: *ActiveWindow, class: []const u8, full_title: []const u8) void {
    const cls = utf8.prefix(class, window.class.len);
    const cut = std.mem.indexOf(u8, full_title, " — ") orelse full_title.len;
    const title = utf8.prefix(full_title[0..cut], window.title.len);
    if (std.mem.eql(u8, cls, window.class[0..window.class_len]) and std.mem.eql(u8, title, window.title[0..window.title_len])) return;
    @memcpy(window.class[0..cls.len], cls);
    window.class_len = cls.len;
    @memcpy(window.title[0..title.len], title);
    window.title_len = title.len;
    window.listener.changed(window.listener.ctx);
}
