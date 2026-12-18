//! Runtime configuration, read once at startup from a JSON file written by Home Manager.
//!
//! Lookup order: $MEL_CONFIG, then $XDG_CONFIG_HOME/mel-shell/config.json, then
//! ~/.config/mel-shell/config.json. Every key is optional and falls back to the default below.
//! A missing file is normal. A broken file is logged and ignored, so a typo can never stop the
//! lock screen from starting.
const std = @import("std");
const Timing = @import("lock/Timing.zig");

const Config = @This();

lock: Lock = .{},

pub const Lock = struct {
    timing: Timing = .{},
};

const max_bytes = 1 << 20;

pub fn load(gpa: std.mem.Allocator, io: std.Io, environ: *const std.process.Environ.Map) Config {
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = locate(&path_buf, environ) orelse return .{};
    const body = std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(max_bytes)) catch |err| {
        if (err == error.FileNotFound) {
            std.log.info("no config at {s}, using defaults", .{path});
        } else {
            std.log.err("cannot read config {s}: {t}, using defaults", .{ path, err });
        }
        return .{};
    };
    defer gpa.free(body);

    const parsed = std.json.parseFromSlice(Config, gpa, body, .{}) catch |err| {
        std.log.err("invalid config {s}: {t}, using defaults", .{ path, err });
        return .{};
    };
    defer parsed.deinit();

    parsed.value.lock.timing.validate() catch |err| {
        std.log.err("invalid config {s}: lock.timing: {t}, using defaults", .{ path, err });
        return .{};
    };
    std.log.info("loaded config {s}", .{path});
    return parsed.value;
}

fn locate(buf: []u8, environ: *const std.process.Environ.Map) ?[]const u8 {
    if (environ.get("MEL_CONFIG")) |p| return p;
    if (environ.get("XDG_CONFIG_HOME")) |dir| {
        return std.fmt.bufPrint(buf, "{s}/mel-shell/config.json", .{dir}) catch null;
    }
    const home = environ.get("HOME") orelse return null;
    return std.fmt.bufPrint(buf, "{s}/.config/mel-shell/config.json", .{home}) catch null;
}
