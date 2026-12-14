const std = @import("std");
const wayland = @import("wayland");
const vk = @import("vulkan");
const wl = wayland.client.wl;
const wp = wayland.client.wp;

const print = std.debug.print;

extern fn vkGetInstanceProcAddr(instance: ?vk.Instance, name: [*:0]const u8) callconv(vk.vulkan_call_conv) vk.PfnVoidFunction;

const interesting = [_][]const u8{
    "wl_compositor",
    "wp_viewporter",
    "wp_fractional_scale_manager_v1",
    "ext_session_lock_manager_v1",
    "zwlr_layer_shell_v1",
    "zwp_virtual_keyboard_manager_v1",
    "zwp_input_method_manager_v2",
    "wp_color_manager_v1",
    "wp_color_representation_manager_v1",
    "wp_presentation",
    "wp_commit_timing_manager_v1",
    "wp_fifo_manager_v1",
    "wp_tearing_control_manager_v1",
    "zwp_linux_dmabuf_v1",
    "wp_linux_drm_syncobj_manager_v1",
    "hyprland_ctm_control_manager_v1",
};

const State = struct {
    compositor: ?*wl.Compositor = null,
    color: ?*wp.ColorManagerV1 = null,
    found: [interesting.len]u32 = @splat(0),
};

fn registryListener(registry: *wl.Registry, event: wl.Registry.Event, state: *State) void {
    switch (event) {
        .global => |g| {
            const name = std.mem.span(g.interface);
            for (interesting, 0..) |want, i| {
                if (std.mem.eql(u8, name, want)) state.found[i] = g.version;
            }
            if (std.mem.eql(u8, name, "wl_compositor")) {
                state.compositor = registry.bind(g.name, wl.Compositor, @min(g.version, 6)) catch null;
            } else if (std.mem.eql(u8, name, "wp_color_manager_v1")) {
                state.color = registry.bind(g.name, wp.ColorManagerV1, 1) catch null;
            }
        },
        .global_remove => {},
    }
}

fn colorListener(_: *wp.ColorManagerV1, event: wp.ColorManagerV1.Event, _: *State) void {
    switch (event) {
        .supported_intent => |e| print("  intent     {s}\n", .{tagName(e.render_intent)}),
        .supported_feature => |e| print("  feature    {s}\n", .{tagName(e.feature)}),
        .supported_tf_named => |e| print("  transfer   {s}\n", .{tagName(e.tf)}),
        .supported_primaries_named => |e| print("  primaries  {s}\n", .{tagName(e.primaries)}),
        .done => {},
    }
}

fn tagName(value: anytype) []const u8 {
    return std.enums.tagName(@TypeOf(value), value) orelse "(unknown)";
}

pub fn run(gpa: std.mem.Allocator) !void {

    const display = try wl.Display.connect(null);
    defer display.disconnect();
    const registry = try display.getRegistry();
    var state: State = .{};
    registry.setListener(*State, registryListener, &state);
    if (display.roundtrip() != .SUCCESS) return error.RoundtripFailed;

    print("Wayland globals:\n", .{});
    for (interesting, state.found) |name, version| {
        if (version == 0) {
            print("  {s:<38} missing\n", .{name});
        } else {
            print("  {s:<38} v{d}\n", .{ name, version });
        }
    }

    if (state.color) |cm| {
        print("\nColor management:\n", .{});
        cm.setListener(*State, colorListener, &state);
        if (display.roundtrip() != .SUCCESS) return error.RoundtripFailed;
    }

    const compositor = state.compositor orelse return error.NoCompositor;
    const surface = try compositor.createSurface();
    defer surface.destroy();

    const vkb = vk.BaseWrapper.load(vkGetInstanceProcAddr);

    const available = try vkb.enumerateInstanceExtensionPropertiesAlloc(null, gpa);
    defer gpa.free(available);
    var has_colorspace = false;
    for (available) |ext| {
        const ext_name = std.mem.sliceTo(&ext.extension_name, 0);
        if (std.mem.eql(u8, ext_name, vk.instance_extensions.ext_swapchain_colorspace.name)) has_colorspace = true;
    }
    print("\nVulkan instance: VK_EXT_swapchain_colorspace {s}\n", .{if (has_colorspace) "available" else "missing"});

    var ext_names: [3][*:0]const u8 = .{
        vk.instance_extensions.khr_surface.name,
        vk.instance_extensions.khr_wayland_surface.name,
        vk.instance_extensions.ext_swapchain_colorspace.name,
    };
    const ext_count: u32 = if (has_colorspace) 3 else 2;

    const instance_handle = try vkb.createInstance(&.{
        .p_application_info = &.{
            .p_application_name = "mel-probe",
            .application_version = 0,
            .p_engine_name = "mel-shell",
            .engine_version = 0,
            .api_version = @bitCast(vk.API_VERSION_1_3),
        },
        .enabled_extension_count = ext_count,
        .pp_enabled_extension_names = &ext_names,
    }, null);
    const vki = try gpa.create(vk.InstanceWrapper);
    defer gpa.destroy(vki);
    vki.* = vk.InstanceWrapper.load(instance_handle, vkb.dispatch.vkGetInstanceProcAddr.?);
    const instance = vk.InstanceProxy.init(instance_handle, vki);
    defer instance.destroyInstance(null);

    const vk_surface = try instance.createWaylandSurfaceKHR(&.{
        .display = @ptrCast(display),
        .surface = @ptrCast(surface),
    }, null);
    defer instance.destroySurfaceKHR(vk_surface, null);

    const pdevs = try instance.enumeratePhysicalDevicesAlloc(gpa);
    defer gpa.free(pdevs);
    for (pdevs) |pdev| {
        const props = instance.getPhysicalDeviceProperties(pdev);
        print("\nDevice: {s}\n", .{std.mem.sliceTo(&props.device_name, 0)});
        const formats = try instance.getPhysicalDeviceSurfaceFormatsAllocKHR(pdev, vk_surface, gpa);
        defer gpa.free(formats);
        for (formats) |f| {
            print("  {s:<32} {s}\n", .{ tagName(f.format), tagName(f.color_space) });
        }
    }
}
