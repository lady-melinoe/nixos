const std = @import("std");
const c = @import("c");
const Status = @import("../lock/Status.zig");

const RsvgHandle = opaque {};
const RsvgRectangle = extern struct { x: f64, y: f64, width: f64, height: f64 };
extern fn rsvg_handle_new_from_file(filename: [*:0]const u8, err: ?*anyopaque) ?*RsvgHandle;
extern fn rsvg_handle_render_document(handle: *RsvgHandle, cr: *anyopaque, viewport: *const RsvgRectangle, err: ?*anyopaque) c_int;
extern fn g_object_unref(object: *anyopaque) void;

const size = 48;

pub const Image = struct {
    width: u32,
    height: u32,
    pixels: []u8,

    pub fn deinit(img: Image, gpa: std.mem.Allocator) void {
        gpa.free(img.pixels);
    }
};

fn premultiply(v: u8, a: u8) u8 {
    return @intCast((@as(u32, v) * a + 127) / 255);
}

pub fn fromPixmap(gpa: std.mem.Allocator, width: u32, height: u32, argb: []const u8) !Image {
    if (width == 0 or height == 0 or width > 1024 or height > 1024 or argb.len < @as(usize, width) * height * 4) return error.BadPixmap;
    const pixels = try gpa.alloc(u8, @as(usize, width) * height * 4);
    for (0..@as(usize, width) * height) |i| {
        const s = argb[i * 4 ..][0..4];
        pixels[i * 4 ..][0..4].* = .{ premultiply(s[1], s[0]), premultiply(s[2], s[0]), premultiply(s[3], s[0]), s[0] };
    }
    return .{ .width = width, .height = height, .pixels = pixels };
}

fn exists(path: [:0]const u8) bool {
    return c.access(path.ptr, c.R_OK) == 0;
}

fn render(gpa: std.mem.Allocator, path: [:0]const u8) ?Image {
    const surface = c.cairo_image_surface_create(c.CAIRO_FORMAT_ARGB32, size, size) orelse return null;
    defer c.cairo_surface_destroy(surface);
    const cr = c.cairo_create(surface) orelse return null;
    defer c.cairo_destroy(cr);
    if (std.mem.endsWith(u8, path, ".svg")) {
        const handle = rsvg_handle_new_from_file(path.ptr, null) orelse return null;
        defer g_object_unref(handle);
        const viewport: RsvgRectangle = .{ .x = 0, .y = 0, .width = size, .height = size };
        if (rsvg_handle_render_document(handle, cr, &viewport, null) == 0) return null;
    } else {
        const png = c.cairo_image_surface_create_from_png(path.ptr) orelse return null;
        defer c.cairo_surface_destroy(png);
        if (c.cairo_surface_status(png) != c.CAIRO_STATUS_SUCCESS) return null;
        const w: f64 = @floatFromInt(c.cairo_image_surface_get_width(png));
        const h: f64 = @floatFromInt(c.cairo_image_surface_get_height(png));
        if (w < 1 or h < 1) return null;
        const scale = @min(size / w, size / h);
        c.cairo_translate(cr, (size - w * scale) / 2, (size - h * scale) / 2);
        c.cairo_scale(cr, scale, scale);
        c.cairo_set_source_surface(cr, png, 0, 0);
        c.cairo_paint(cr);
    }
    c.cairo_surface_flush(surface);
    const data = c.cairo_image_surface_get_data(surface) orelse return null;
    const stride: usize = @intCast(c.cairo_image_surface_get_stride(surface));
    const pixels = gpa.alloc(u8, size * size * 4) catch return null;
    for (0..size) |y| for (0..size) |x| {
        const s = data[y * stride + x * 4 ..][0..4];
        pixels[(y * size + x) * 4 ..][0..4].* = .{ s[2], s[1], s[0], s[3] };
    };
    return .{ .width = size, .height = size, .pixels = pixels };
}

const Search = struct {
    gpa: std.mem.Allocator,
    name: []const u8,
    buf: [1024]u8 = undefined,

    fn at(search: *Search, comptime fmt: []const u8, args: anytype) ?Image {
        inline for (.{ ".svg", ".png" }) |ext| {
            if (std.fmt.bufPrintSentinel(&search.buf, fmt ++ "/{s}" ++ ext, args ++ .{search.name}, 0)) |path| {
                if (exists(path)) if (render(search.gpa, path)) |image| return image;
            } else |_| {}
        }
        return null;
    }

    fn theme(search: *Search, base: []const u8, name: []const u8) ?Image {
        const sizes = [_][]const u8{ "scalable", "48x48", "48", "64x64", "64", "32x32", "32", "24x24", "24", "22x22", "22", "128x128", "256x256", "16x16", "16", "symbolic" };
        const categories = [_][]const u8{ "apps", "status", "devices", "panel", "actions" };
        var probe: [512]u8 = undefined;
        const root = std.fmt.bufPrintSentinel(&probe, "{s}/{s}", .{ base, name }, 0) catch return null;
        if (!exists(root)) return null;
        for (sizes) |s| for (categories) |category| {
            if (search.at("{s}/{s}/{s}", .{ root, s, category })) |image| return image;
            if (search.at("{s}/{s}/{s}", .{ root, category, s })) |image| return image;
        };
        return null;
    }
};

fn configuredTheme(environ: *const std.process.Environ.Map, buf: []u8) ?[]const u8 {
    var path_buf: [512]u8 = undefined;
    const path = if (environ.get("XDG_CONFIG_HOME")) |dir|
        std.fmt.bufPrintSentinel(&path_buf, "{s}/gtk-3.0/settings.ini", .{dir}, 0) catch return null
    else
        std.fmt.bufPrintSentinel(&path_buf, "{s}/.config/gtk-3.0/settings.ini", .{environ.get("HOME") orelse return null}, 0) catch return null;
    const data = Status.readSmall(path, buf) orelse return null;
    var lines = std.mem.tokenizeScalar(u8, data, '\n');
    while (lines.next()) |line| {
        const key = "gtk-icon-theme-name=";
        if (std.mem.startsWith(u8, line, key)) return std.mem.trim(u8, line[key.len..], " \r\"");
    }
    return null;
}

pub fn load(gpa: std.mem.Allocator, environ: *const std.process.Environ.Map, name: []const u8, theme_path: []const u8) ?Image {
    if (name.len == 0 or name.len > 512) return null;
    var search: Search = .{ .gpa = gpa, .name = name };
    if (name[0] == '/') {
        const path = std.fmt.bufPrintSentinel(&search.buf, "{s}", .{name}, 0) catch return null;
        return if (exists(path)) render(gpa, path) else null;
    }
    if (std.mem.indexOfScalar(u8, name, '/') != null) return null;
    if (theme_path.len > 0) {
        if (search.at("{s}", .{theme_path})) |image| return image;
        if (search.theme(theme_path, "hicolor")) |image| return image;
    }

    var ini: [1024]u8 = undefined;
    const themes = [_]?[]const u8{ configuredTheme(environ, &ini), "hicolor", "Adwaita" };
    var home_buf: [512]u8 = undefined;
    const home = std.fmt.bufPrint(&home_buf, "{s}/.local/share", .{environ.get("HOME") orelse ""}) catch "";
    const dirs = environ.get("XDG_DATA_DIRS") orelse "/run/current-system/sw/share:/usr/share";
    for (themes) |theme| {
        const wanted = theme orelse continue;
        var base_buf: [768]u8 = undefined;
        var it = std.mem.tokenizeScalar(u8, dirs, ':');
        var next: ?[]const u8 = environ.get("XDG_DATA_HOME") orelse home;
        while (next) |dir| : (next = it.next()) {
            const base = std.fmt.bufPrint(&base_buf, "{s}/icons", .{dir}) catch continue;
            if (search.theme(base, wanted)) |image| return image;
        }
    }
    var it = std.mem.tokenizeScalar(u8, dirs, ':');
    while (it.next()) |dir| {
        if (search.at("{s}/pixmaps", .{dir})) |image| return image;
    }
    return null;
}
