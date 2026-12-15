const std = @import("std");
const utf8 = @import("../text/utf8.zig");

const Password = @This();

bytes: [512]u8 = @splat(0),
len: usize = 0,

pub fn slice(password: *const Password) []const u8 {
    return password.bytes[0..password.len];
}

pub fn clear(password: *Password) void {
    std.crypto.secureZero(u8, &password.bytes);
    password.len = 0;
}

pub fn append(password: *Password, text: []const u8) bool {
    if (password.len + text.len > password.bytes.len) return false;
    @memcpy(password.bytes[password.len..][0..text.len], text);
    password.len += text.len;
    return true;
}

pub fn dropLast(password: *Password) void {
    password.len = utf8.dropLast(password.slice());
    std.crypto.secureZero(u8, password.bytes[password.len..]);
}
