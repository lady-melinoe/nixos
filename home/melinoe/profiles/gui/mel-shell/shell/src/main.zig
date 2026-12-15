const std = @import("std");
const Args = @import("args.zig");
const Shell = @import("shell/Shell.zig");
const Service = @import("shell/Service.zig");
const tools = @import("tools/commands.zig");

const usage =
    \\usage: mel-shell <command>
    \\
    \\  run [wallpaper.png] [--locked]       run the shell; wallpaper defaults to $MEL_WALLPAPER
    \\  lock                                 ask the running shell to lock (starts it through D-Bus activation if installed)
    \\  lockImmediate                        lock with the doors already closed (no animation)
    \\  osk                                  toggle the on-screen keyboard
    \\
    \\development tools:
    \\
++ tools.usage;

pub fn main(init: std.process.Init) !void {
    const args: Args = .{ .init = init, .list = try init.minimal.args.toSlice(init.arena.allocator()) };
    if (!args.has(1)) return fail();
    const cmd = args.list[1];
    const eql = std.mem.eql;
    if (eql(u8, cmd, "run")) {
        try run(args);
    } else if (eql(u8, cmd, "lock")) {
        try Service.call("Lock");
    } else if (eql(u8, cmd, "lockImmediate")) {
        try Service.call("LockImmediate");
    } else if (eql(u8, cmd, "osk")) {
        try Service.call("ToggleKeyboard");
    } else {
        const known = tools.run(cmd, args) catch |err| switch (err) {
            error.MissingArgument, error.BadSize => return fail(),
            else => return err,
        };
        if (!known) return fail();
    }
}

fn run(args: Args) !void {
    var wallpaper: ?[]const u8 = null;
    var start_locked = false;
    for (args.list[2..]) |a| {
        if (std.mem.eql(u8, a, "--locked")) start_locked = true else wallpaper = a;
    }
    try Shell.run(args.init.gpa, args.init.io, .{
        .wallpaper = wallpaper orelse args.env("MEL_WALLPAPER") orelse return fail(),
        .glyph_dir = args.glyphDir(),
        .environ = args.init.environ_map,
        .start_locked = start_locked,
        .test_unlock_seconds = try args.envFloat("MEL_TEST_UNLOCK_SECONDS"),
        .validation = args.validation(),
    });
}

fn fail() error{InvalidArguments} {
    std.debug.print("{s}", .{usage});
    return error.InvalidArguments;
}
