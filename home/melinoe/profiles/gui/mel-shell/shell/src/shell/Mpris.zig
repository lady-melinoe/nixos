const std = @import("std");
const c = @import("c");
const Bus = @import("../dbus/Bus.zig");

pub fn pauseAll(bus: *Bus) void {
    const rc = c.sd_bus_call_method_async(bus.bus, null, "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "ListNames", onNames, bus, null);
    if (rc < 0) std.log.warn("mpris ListNames: {s}", .{c.strerror(-rc)});
}

fn onNames(m: ?*c.sd_bus_message, userdata: ?*anyopaque, _: [*c]c.sd_bus_error) callconv(.c) c_int {
    const bus: *Bus = @ptrCast(@alignCast(userdata));
    if (c.sd_bus_message_is_method_error(m, null) > 0) return 0;
    if (c.sd_bus_message_enter_container(m, 'a', "s") < 0) return 0;
    while (true) {
        var name: [*c]const u8 = null;
        if (c.sd_bus_message_read(m, "s", &name) <= 0) break;
        const n = std.mem.span(name);
        if (!std.mem.startsWith(u8, n, "org.mpris.MediaPlayer2.")) continue;
        _ = c.sd_bus_call_method_async(bus.bus, null, name, "/org/mpris/MediaPlayer2", "org.mpris.MediaPlayer2.Player", "Pause", null, null, null);
    }
    _ = c.sd_bus_message_exit_container(m);
    return 0;
}
