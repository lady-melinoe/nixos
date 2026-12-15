pub fn prefix(text: []const u8, max: usize) []const u8 {
    if (text.len <= max) return text;
    var end = max;
    while (end > 0 and text[end] & 0xC0 == 0x80) end -= 1;
    return text[0..end];
}

pub fn dropLast(text: []const u8) usize {
    var i = text.len;
    while (i > 0) {
        i -= 1;
        if (text[i] & 0xC0 != 0x80) return i;
    }
    return 0;
}
