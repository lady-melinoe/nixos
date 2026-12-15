const std = @import("std");

const Layout = @This();

pub const height = 36;

pub const Module = enum { tray, keyboard, network, bluetooth, audio, backlight, temperature, cpu, battery, clock, power, title };

const module_count = @typeInfo(Module).@"enum".field_names.len;

pub const Icon = struct {
    serial: u32,
    x0: f32,
    x1: f32,

    pub fn centre(icon: Icon) f32 {
        return (icon.x0 + icon.x1) / 2;
    }
};

spans: [module_count][2]f32 = @splat(.{ 0, 0 }),
icons: [24]Icon = undefined,
icon_count: usize = 0,

pub fn reset(layout: *Layout) void {
    layout.spans = @splat(.{ 0, 0 });
    layout.icon_count = 0;
}

pub fn place(layout: *Layout, module: Module, x0: f32, x1: f32) void {
    layout.spans[@backingInt(module)] = .{ x0, x1 };
}

pub fn centre(layout: *const Layout, module: Module) f32 {
    const span = layout.spans[@backingInt(module)];
    return (span[0] + span[1]) / 2;
}

pub fn moduleAt(layout: *const Layout, x: f64) ?Module {
    for (layout.spans, 0..) |span, i| {
        if (x >= span[0] and x < span[1]) return @fromBackingInt(@intCast(i));
    }
    return null;
}

pub fn addIcon(layout: *Layout, icon: Icon) void {
    layout.icons[layout.icon_count] = icon;
    layout.icon_count += 1;
}

pub fn iconAt(layout: *const Layout, x: f64) ?Icon {
    for (layout.icons[0..layout.icon_count]) |icon| if (x >= icon.x0 and x < icon.x1) return icon;
    return null;
}

pub fn iconFor(layout: *const Layout, serial: u32) ?Icon {
    for (layout.icons[0..layout.icon_count]) |icon| if (icon.serial == serial) return icon;
    return null;
}
