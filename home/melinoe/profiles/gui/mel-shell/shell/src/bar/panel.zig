const std = @import("std");
const Canvas = @import("../gfx/Canvas.zig");
const utf8 = @import("../text/utf8.zig");
const Bar = @import("Bar.zig");
const Layout = @import("Layout.zig");
const theme = @import("theme.zig");
const tooltip = @import("tooltip.zig");

const Rgb = Canvas.Rgb;
const height = Layout.height;

const font_size = 13;
const margin = 3;
const spacing = 4;
const title_margin = 27;
const icon_size = 18;
const icon_gap = 7;
const tray_pad = 7;

const Pill = struct {
    module: Layout.Module,
    text: []const u8,
    color: ?Rgb,
    text_color: Rgb = theme.dark,
    pad: f32 = 7,
};

const Pills = struct {
    items: [5]Pill = undefined,
    count: usize = 0,

    fn add(pills: *Pills, pill: Pill) void {
        pills.items[pills.count] = pill;
        pills.count += 1;
    }

    fn slice(pills: *const Pills) []const Pill {
        return pills.items[0..pills.count];
    }
};

const Text = struct {
    temperature: [32]u8 = undefined,
    cpu: [32]u8 = undefined,
    battery: [48]u8 = undefined,
    network: [128]u8 = undefined,
    ip: [64]u8 = undefined,
    bluetooth: [128]u8 = undefined,
    audio: [64]u8 = undefined,
    backlight: [32]u8 = undefined,
};

fn measure(bar: *Bar, text: []const u8, scale: f32) !f32 {
    return try bar.fonts.measure(bar.gpa, text) / scale;
}

fn drawText(bar: *Bar, canvas: Canvas, x: f32, text: []const u8, color: Rgb) !void {
    try canvas.text(bar.gpa, &bar.fonts, x, 0, height, text, color);
}

fn drawPill(bar: *Bar, canvas: Canvas, pill: Pill, x: f32, w: f32, text_w: f32) !void {
    if (pill.color) |color| canvas.fillRect(x, 0, w, height, color);
    try drawText(bar, canvas, x + (w - text_w) / 2, pill.text, pill.text_color);
    bar.layout.place(pill.module, x, x + w);
}

pub fn draw(bar: *Bar, canvas: Canvas, logical_width: f32, scale: f32) !void {
    canvas.fillRect(0, 0, logical_width + 1, height, theme.bg);
    bar.fonts.setSize(font_size * scale);
    bar.layout.reset();
    var text: Text = .{};

    var right = logical_width - margin;
    const right_pills = try rightPills(bar, &text);
    var i = right_pills.count;
    while (i > 0) {
        i -= 1;
        const pill = right_pills.items[i];
        const text_w = try measure(bar, pill.text, scale);
        const w = @ceil(text_w) + pill.pad * 2;
        right -= w;
        try drawPill(bar, canvas, pill, right, w, text_w);
        right -= spacing;
    }

    right = drawTray(bar, canvas, right) catch right;

    var left: f32 = margin;
    const left_pills = try leftPills(bar, &text);
    for (left_pills.slice()) |pill| {
        const text_w = try measure(bar, pill.text, scale);
        const w = @ceil(text_w) + pill.pad * 2;
        try drawPill(bar, canvas, pill, left, w, text_w);
        left += w + spacing;
    }

    const extent = @max(left - spacing, logical_width - (right + spacing));
    try drawTitle(bar, canvas, logical_width, logical_width - 2 * (extent + 4) - title_margin, scale);
}

fn rightPills(bar: *Bar, text: *Text) !Pills {
    const stats = &bar.stats;
    var pills: Pills = .{};
    const hot = stats.temperature >= 80;
    pills.add(.{ .module = .temperature, .text = try std.fmt.bufPrint(&text.temperature, "{d}°C {s}", .{ stats.temperature, if (hot) "\u{f2c7}" else "\u{f2c8}" }), .color = if (hot) theme.fuchsia else theme.lavender });
    pills.add(.{ .module = .cpu, .text = try std.fmt.bufPrint(&text.cpu, "{d}% \u{f2db}", .{stats.cpu_percent}), .color = theme.lavender });
    if (stats.battery) |b| {
        const icon = b.icon();
        const label = if (!bar.show_time)
            try std.fmt.bufPrint(&text.battery, "{d}% {s}", .{ b.percent, icon })
        else if (b.seconds == 0)
            try std.fmt.bufPrint(&text.battery, "… {s}", .{icon})
        else
            try std.fmt.bufPrint(&text.battery, "{d}h {d}m {s}", .{ b.seconds / 3600, b.seconds % 3600 / 60, icon });
        const color = if (b.charging) theme.teal else if (!stats.batteryCritical()) theme.pale_violet else if (bar.blink_on) theme.fuchsia else theme.light;
        pills.add(.{ .module = .battery, .text = label, .color = color });
    }
    pills.add(.{ .module = .clock, .text = stats.clockText(), .color = theme.lavender });
    pills.add(.{ .module = .power, .text = "\u{f011}", .color = null, .text_color = theme.light, .pad = 3 });
    return pills;
}

fn leftPills(bar: *Bar, text: *Text) !Pills {
    var pills: Pills = .{};
    pills.add(.{ .module = .keyboard, .text = "\u{f11c}", .color = null, .text_color = theme.light, .pad = 3 });
    pills.add(try networkPill(bar, text));
    pills.add(try bluetoothPill(bar, text));
    if (try audioPill(bar, text)) |pill| pills.add(pill);
    if (bar.backlight.percent) |pct| {
        const icons = [_][]const u8{ "\u{e38d}", "\u{e3c9}", "\u{e3cb}", "\u{e3cd}", "\u{e3ce}", "\u{e3cf}", "\u{e3d1}", "\u{e3d3}", "\u{e39b}" };
        const icon = icons[@min(icons.len - 1, pct * icons.len / 100)];
        pills.add(.{ .module = .backlight, .text = try std.fmt.bufPrint(&text.backlight, "{d}% {s}", .{ pct, icon }), .color = theme.pale_violet });
    }
    return pills;
}

fn networkPill(bar: *Bar, text: *Text) !Pill {
    const net = &bar.stats.network;
    const ip = if (bar.show_ip and net.connected) tooltip.primaryIp(&text.ip) else null;
    const label = if (!net.known)
        "\u{f05a9}"
    else if (!net.connected)
        "Disconnected \u{f05aa}"
    else if (ip) |address|
        try std.fmt.bufPrint(&text.network, "{s} \u{f05a9}", .{address})
    else
        try std.fmt.bufPrint(&text.network, "{s} ({d}%) \u{f05a9}", .{ net.name[0..net.name_len], net.signal });
    return .{ .module = .network, .text = label, .color = if (net.known and !net.connected) theme.fuchsia else theme.lavender };
}

fn bluetoothPill(bar: *Bar, text: *Text) !Pill {
    const bt = &bar.stats.bluetooth;
    const label = if (!bt.known or !bt.powered)
        "\u{f294} Off"
    else if (bt.device_count == 0)
        "\u{f294} On"
    else device: {
        const device = &bt.devices[bar.bt_index % bt.device_count];
        const name = device.name[0..device.name_len];
        break :device if (device.battery) |pct|
            try std.fmt.bufPrint(&text.bluetooth, "\u{f294} {s} {d}%", .{ name, pct })
        else
            try std.fmt.bufPrint(&text.bluetooth, "\u{f294} {s}", .{name});
    };
    return .{ .module = .bluetooth, .text = label, .color = if (bt.powered) theme.lavender else theme.fuchsia };
}

fn percent(volume: f32) u32 {
    return @intFromFloat(@round(volume * 100));
}

fn audioPill(bar: *Bar, text: *Text) !?Pill {
    const audio = bar.audio orelse return null;
    const sink = audio.state.sink;
    const source = audio.state.source;
    if (!sink.present) return null;
    var w = std.Io.Writer.fixed(&text.audio);
    if (sink.muted) try w.writeAll("\u{eee8}") else {
        const icon: []const u8 = if (sink.volume > 0.6) "\u{f028}" else if (sink.volume > 0) "\u{f027}" else "\u{f026}";
        try w.print("{d}% {s}", .{ percent(sink.volume), icon });
    }
    if (source.present) {
        if (source.muted) try w.writeAll("  \u{f131}") else try w.print("  \u{f130} {d}%", .{percent(source.volume)});
    }
    return .{ .module = .audio, .text = w.buffered(), .color = theme.lavender };
}

fn drawTray(bar: *Bar, canvas: Canvas, right: f32) !f32 {
    const tray = bar.tray orelse return right;
    var count: usize = 0;
    for (tray.items.items) |item| if (item.visible() and count < bar.layout.icons.len) {
        count += 1;
    };
    if (count == 0) return right;
    const n: f32 = @floatFromInt(count);
    const w = tray_pad * 2 + n * icon_size + (n - 1) * icon_gap;
    const start = right - w;
    canvas.fillRect(start, 0, w, height, theme.lavender);
    var x = start + tray_pad;
    for (tray.items.items) |item| {
        if (!item.visible() or bar.layout.icon_count == count) continue;
        if (item.icon) |icon| canvas.image(x, (height - icon_size) / 2, icon_size, icon_size, icon) else try drawText(bar, canvas, x + 4, "\u{f128}", theme.dark);
        bar.layout.addIcon(.{ .serial = item.serial, .x0 = x - @as(f32, icon_gap) / 2, .x1 = x + icon_size + @as(f32, icon_gap) / 2 });
        x += icon_size + icon_gap;
    }
    bar.layout.place(.tray, start, right);
    return start - spacing;
}

fn drawTitle(bar: *Bar, canvas: Canvas, logical_width: f32, max_width: f32, scale: f32) !void {
    var label_buf: [1200]u8 = undefined;
    var label = bar.window.label(&label_buf);
    var label_w = try measure(bar, label, scale);
    var elided_buf: [1204]u8 = undefined;
    if (label_w > max_width) {
        var keep = label.len;
        const full = label;
        while (keep > 0 and label_w > max_width) {
            const step = @max(1, keep / 32);
            keep = utf8.prefix(full, keep - step).len;
            label = try std.fmt.bufPrint(&elided_buf, "{s}…", .{full[0..keep]});
            label_w = try measure(bar, label, scale);
        }
    }
    if (max_width > 0 and label.len > 0) {
        const x = (logical_width - label_w) / 2;
        try drawText(bar, canvas, x, label, theme.title);
        bar.layout.place(.title, x - title_margin / 2, x + label_w + title_margin / 2);
    }
}
