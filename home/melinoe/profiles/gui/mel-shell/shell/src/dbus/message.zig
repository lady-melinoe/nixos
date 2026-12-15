const std = @import("std");
const c = @import("c");

pub fn readString(m: *c.sd_bus_message, kind: u8) []const u8 {
    var s: [*c]const u8 = null;
    if (c.sd_bus_message_read_basic(m, kind, @ptrCast(&s)) <= 0) return "";
    return std.mem.span(s);
}

pub fn readBool(m: *c.sd_bus_message) bool {
    var v: c_int = 0;
    _ = c.sd_bus_message_read_basic(m, 'b', &v);
    return v != 0;
}

pub fn readInt(m: *c.sd_bus_message) i32 {
    var v: i32 = 0;
    _ = c.sd_bus_message_read_basic(m, 'i', &v);
    return v;
}

pub fn enter(m: *c.sd_bus_message, kind: u8, contents: [*c]const u8) bool {
    return c.sd_bus_message_enter_container(m, kind, contents) > 0;
}

pub fn leave(m: *c.sd_bus_message) void {
    _ = c.sd_bus_message_exit_container(m);
}
