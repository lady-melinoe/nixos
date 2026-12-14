const std = @import("std");
const c = @import("c");

const Fonts = @This();

const max_faces = 6;

pub const Bitmap = struct {
    width: u32,
    height: u32,
    pixels: []u8,

    pub fn deinit(b: Bitmap, gpa: std.mem.Allocator) void {
        gpa.free(b.pixels);
    }
};

ft: c.FT_Library,
faces: [max_faces]c.FT_Face = undefined,
hb_fonts: [max_faces]*c.hb_font_t = undefined,
count: usize = 0,
px: f32 = 0,
cache: std.StringHashMapUnmanaged(Label) = .empty,

pub const Label = struct {
    mask: []u8,
    width: u32,
    height: u32,
    advance: f32,
};

pub fn init(family: [:0]const u8) !Fonts {
    var lib: c.FT_Library = null;
    if (c.FT_Init_FreeType(&lib) != 0) return error.FreeType;
    var fonts: Fonts = .{ .ft = lib };
    errdefer fonts.deinit();

    if (c.FcInit() == 0) return error.Fontconfig;
    const pattern = c.FcNameParse(family.ptr) orelse return error.Fontconfig;
    defer c.FcPatternDestroy(pattern);
    _ = c.FcConfigSubstitute(null, pattern, c.FcMatchPattern);
    c.FcDefaultSubstitute(pattern);
    var result: c.FcResult = undefined;
    const set = c.FcFontSort(null, pattern, c.FcTrue, null, &result) orelse return error.NoFonts;
    defer c.FcFontSetDestroy(set);

    var i: usize = 0;
    while (i < @as(usize, @intCast(set.*.nfont)) and fonts.count < max_faces) : (i += 1) {
        const font = set.*.fonts[i];
        var file: [*c]c.FcChar8 = null;
        if (c.FcPatternGetString(font, c.FC_FILE, 0, &file) != c.FcResultMatch) continue;
        var index: c_int = 0;
        _ = c.FcPatternGetInteger(font, c.FC_INDEX, 0, &index);
        var face: c.FT_Face = null;
        if (c.FT_New_Face(lib, @ptrCast(file), index, &face) != 0) continue;
        fonts.faces[fonts.count] = face;
        fonts.hb_fonts[fonts.count] = c.hb_ft_font_create_referenced(face) orelse {
            _ = c.FT_Done_Face(face);
            continue;
        };
        fonts.count += 1;
    }
    if (fonts.count == 0) return error.NoFonts;
    return fonts;
}

pub fn label(fonts: *Fonts, gpa: std.mem.Allocator, text: []const u8, height: u32) !Label {
    var key_buf: [96]u8 = undefined;
    const key = try std.fmt.bufPrint(&key_buf, "{d}:{d}:{s}", .{ fonts.px, height, text });
    if (fonts.cache.get(key)) |hit| return hit;
    const advance = try fonts.measure(gpa, text);
    const width: u32 = @as(u32, @intFromFloat(@ceil(advance))) + 8;
    const mask = try gpa.alloc(u8, width * height);
    errdefer gpa.free(mask);
    @memset(mask, 0);
    const baseline = @round((@as(f32, @floatFromInt(height)) - fonts.lineHeight()) / 2 + fonts.ascender());
    try fonts.draw(gpa, .{ .width = width, .height = height, .pixels = mask }, 4, baseline, text);
    const owned = try gpa.dupe(u8, key);
    errdefer gpa.free(owned);
    const entry: Label = .{ .mask = mask, .width = width, .height = height, .advance = advance };
    try fonts.cache.put(gpa, owned, entry);
    return entry;
}

pub fn clearCache(fonts: *Fonts, gpa: std.mem.Allocator) void {
    var it = fonts.cache.iterator();
    while (it.next()) |e| {
        gpa.free(e.value_ptr.mask);
        gpa.free(e.key_ptr.*);
    }
    fonts.cache.clearAndFree(gpa);
}

pub fn deinit(fonts: *Fonts) void {
    for (fonts.hb_fonts[0..fonts.count], fonts.faces[0..fonts.count]) |hb, face| {
        c.hb_font_destroy(hb);
        _ = c.FT_Done_Face(face);
    }
    fonts.count = 0;
    _ = c.FT_Done_FreeType(fonts.ft);
}

pub fn setSize(fonts: *Fonts, px: f32) void {
    if (fonts.px == px) return;
    fonts.px = px;
    const size: c.FT_F26Dot6 = @intFromFloat(@round(px * 64));
    for (fonts.faces[0..fonts.count], fonts.hb_fonts[0..fonts.count]) |face, hb| {
        _ = c.FT_Set_Char_Size(face, 0, size, 72, 72);
        c.hb_ft_font_changed(hb);
    }
}

pub fn ascender(fonts: *const Fonts) f32 {
    return @as(f32, @floatFromInt(fonts.faces[0].*.size.*.metrics.ascender)) / 64;
}

pub fn descender(fonts: *const Fonts) f32 {
    return -@as(f32, @floatFromInt(fonts.faces[0].*.size.*.metrics.descender)) / 64;
}

pub fn lineHeight(fonts: *const Fonts) f32 {
    return fonts.ascender() + fonts.descender();
}

fn faceFor(fonts: *const Fonts, cp: u21) usize {
    for (fonts.faces[0..fonts.count], 0..) |face, i| {
        if (c.FT_Get_Char_Index(face, cp) != 0) return i;
    }
    return 0;
}

const Glyph = struct { face: usize, id: u32, x: f32, y: f32 };

fn shape(fonts: *const Fonts, gpa: std.mem.Allocator, text: []const u8) !struct { glyphs: []Glyph, width: f32 } {
    var glyphs: std.ArrayList(Glyph) = .empty;
    errdefer glyphs.deinit(gpa);
    var pen: f32 = 0;
    var view = try std.unicode.Utf8View.init(text);
    var it = view.iterator();
    var run_start: usize = 0;
    var run_face: ?usize = null;
    while (true) {
        const pos = it.i;
        const cp = it.nextCodepoint();
        const face: ?usize = if (cp) |p| fonts.faceFor(p) else null;
        if (run_face != null and (face == null or face.? != run_face.?)) {
            pen = try fonts.shapeRun(gpa, &glyphs, text[run_start..pos], run_face.?, pen);
            run_start = pos;
        }
        if (cp == null) break;
        if (run_face == null or face.? != run_face.?) {
            run_start = pos;
            run_face = face;
        }
    }
    return .{ .glyphs = try glyphs.toOwnedSlice(gpa), .width = pen };
}

fn shapeRun(fonts: *const Fonts, gpa: std.mem.Allocator, out: *std.ArrayList(Glyph), text: []const u8, face: usize, start: f32) !f32 {
    const buf = c.hb_buffer_create() orelse return error.HarfBuzz;
    defer c.hb_buffer_destroy(buf);
    c.hb_buffer_add_utf8(buf, text.ptr, @intCast(text.len), 0, @intCast(text.len));
    c.hb_buffer_guess_segment_properties(buf);
    c.hb_shape(fonts.hb_fonts[face], buf, null, 0);
    var n: c_uint = 0;
    const infos = c.hb_buffer_get_glyph_infos(buf, &n);
    const positions = c.hb_buffer_get_glyph_positions(buf, &n);
    var pen = start;
    for (0..n) |i| {
        try out.append(gpa, .{
            .face = face,
            .id = infos[i].codepoint,
            .x = pen + @as(f32, @floatFromInt(positions[i].x_offset)) / 64,
            .y = @as(f32, @floatFromInt(positions[i].y_offset)) / 64,
        });
        pen += @as(f32, @floatFromInt(positions[i].x_advance)) / 64;
    }
    return pen;
}

pub fn measure(fonts: *const Fonts, gpa: std.mem.Allocator, text: []const u8) !f32 {
    const shaped = try fonts.shape(gpa, text);
    defer gpa.free(shaped.glyphs);
    return shaped.width;
}

pub fn draw(fonts: *const Fonts, gpa: std.mem.Allocator, canvas: Bitmap, x: f32, baseline: f32, text: []const u8) !void {
    const shaped = try fonts.shape(gpa, text);
    defer gpa.free(shaped.glyphs);
    for (shaped.glyphs) |g| {
        const face = fonts.faces[g.face];
        if (c.FT_Load_Glyph(face, g.id, c.FT_LOAD_TARGET_LIGHT) != 0) continue;
        const slot = face.*.glyph;
        if (c.FT_Render_Glyph(slot, c.FT_RENDER_MODE_LIGHT) != 0) continue;
        const bm = slot.*.bitmap;
        const ox: i32 = @as(i32, @intFromFloat(@round(x + g.x))) + slot.*.bitmap_left;
        const oy: i32 = @as(i32, @intFromFloat(@round(baseline - g.y))) - slot.*.bitmap_top;
        for (0..bm.rows) |row| for (0..bm.width) |col| {
            const px = ox + @as(i32, @intCast(col));
            const py = oy + @as(i32, @intCast(row));
            if (px < 0 or py < 0 or px >= canvas.width or py >= canvas.height) continue;
            const v = bm.buffer[row * @as(usize, @intCast(bm.pitch)) + col];
            const dst = &canvas.pixels[@as(usize, @intCast(py)) * canvas.width + @as(usize, @intCast(px))];
            dst.* = @max(dst.*, v);
        };
    }
}
