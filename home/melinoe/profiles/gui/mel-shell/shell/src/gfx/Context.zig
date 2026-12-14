const std = @import("std");
const vk = @import("vulkan");

const Context = @This();

extern fn vkGetInstanceProcAddr(instance: ?vk.Instance, name: [*:0]const u8) callconv(vk.vulkan_call_conv) vk.PfnVoidFunction;

const DeviceWrapperStorage = []align(@alignOf(vk.DeviceWrapper)) [@sizeOf(vk.DeviceWrapper)]u8;

pub const Options = struct {
    validation: bool = false,
};

gpa: std.mem.Allocator,
vkb: vk.BaseWrapper,
instance: vk.InstanceProxy,
pdev: vk.PhysicalDevice,
props: vk.PhysicalDeviceProperties,
mem_props: vk.PhysicalDeviceMemoryProperties,
device: vk.DeviceProxy,
device_storage: DeviceWrapperStorage,
queue_family: u32,
queue: vk.Queue,

pub fn init(gpa: std.mem.Allocator, options: Options) !Context {
    const vkb = vk.BaseWrapper.load(vkGetInstanceProcAddr);

    const instance_exts = [_][*:0]const u8{
        vk.instance_extensions.khr_surface.name,
        vk.instance_extensions.khr_wayland_surface.name,
        vk.instance_extensions.ext_swapchain_colorspace.name,
    };
    const layers = [_][*:0]const u8{"VK_LAYER_KHRONOS_validation"};

    const instance_handle = try vkb.createInstance(&.{
        .p_application_info = &.{
            .p_application_name = "mel-shell",
            .application_version = 0,
            .p_engine_name = "mel-shell",
            .engine_version = 0,
            .api_version = @bitCast(vk.API_VERSION_1_3),
        },
        .enabled_layer_count = if (options.validation) layers.len else 0,
        .pp_enabled_layer_names = &layers,
        .enabled_extension_count = if (std.c.getenv("MEL_NO_COLORSPACE_EXT") != null) instance_exts.len - 1 else instance_exts.len,
        .pp_enabled_extension_names = &instance_exts,
    }, null);

    const vki = try gpa.create(vk.InstanceWrapper);
    errdefer gpa.destroy(vki);
    vki.* = vk.InstanceWrapper.load(instance_handle, vkb.dispatch.vkGetInstanceProcAddr.?);
    const instance = vk.InstanceProxy.init(instance_handle, vki);
    errdefer instance.destroyInstance(null);

    const picked = try pickDevice(gpa, instance);

    const priority = [_]f32{1.0};
    const queue_info = [_]vk.DeviceQueueCreateInfo{.{
        .queue_family_index = picked.queue_family,
        .queue_count = 1,
        .p_queue_priorities = &priority,
    }};
    const device_exts = [_][*:0]const u8{ vk.device_extensions.khr_swapchain.name, vk.device_extensions.khr_push_descriptor.name };
    var features13: vk.PhysicalDeviceVulkan13Features = .{
        .dynamic_rendering = .true,
        .synchronization_2 = .true,
    };
    const device_handle = try instance.createDevice(picked.pdev, &.{
        .p_next = &features13,
        .queue_create_info_count = queue_info.len,
        .p_queue_create_infos = &queue_info,
        .enabled_extension_count = device_exts.len,
        .pp_enabled_extension_names = &device_exts,
    }, null);

    const storage: DeviceWrapperStorage = try gpa.alignedAlloc(
        [@sizeOf(vk.DeviceWrapper)]u8,
        .fromByteUnits(@alignOf(vk.DeviceWrapper)),
        1,
    );
    const vkd: *vk.DeviceWrapper = @ptrCast(&storage[0]);
    vkd.* = vk.DeviceWrapper.load(device_handle, vki.dispatch.vkGetDeviceProcAddr.?);
    const device = vk.DeviceProxy.init(device_handle, vkd);

    return .{
        .gpa = gpa,
        .vkb = vkb,
        .instance = instance,
        .pdev = picked.pdev,
        .props = instance.getPhysicalDeviceProperties(picked.pdev),
        .mem_props = instance.getPhysicalDeviceMemoryProperties(picked.pdev),
        .device = device,
        .device_storage = storage,
        .queue_family = picked.queue_family,
        .queue = device.getDeviceQueue(picked.queue_family, 0),
    };
}

pub fn deinit(ctx: *Context) void {
    ctx.device.deviceWaitIdle() catch {};
    ctx.device.destroyDevice(null);
    ctx.gpa.free(ctx.device_storage);
    ctx.instance.destroyInstance(null);
    ctx.gpa.destroy(@constCast(ctx.instance.wrapper));
}

pub fn deviceName(ctx: *const Context) []const u8 {
    return std.mem.sliceTo(&ctx.props.device_name, 0);
}

pub fn findMemoryType(ctx: *const Context, type_bits: u32, flags: vk.MemoryPropertyFlags) !u32 {
    const wanted: u32 = @bitCast(flags);
    for (ctx.mem_props.memory_types[0..ctx.mem_props.memory_type_count], 0..) |mem_type, i| {
        const have: u32 = @bitCast(mem_type.property_flags);
        if (type_bits & (@as(u32, 1) << @intCast(i)) != 0 and have & wanted == wanted) return @intCast(i);
    }
    return error.NoSuitableMemoryType;
}

pub fn allocate(ctx: *const Context, reqs: vk.MemoryRequirements, flags: vk.MemoryPropertyFlags) !vk.DeviceMemory {
    return ctx.device.allocateMemory(&.{
        .allocation_size = reqs.size,
        .memory_type_index = try ctx.findMemoryType(reqs.memory_type_bits, flags),
    }, null);
}

fn hasExtension(gpa: std.mem.Allocator, instance: vk.InstanceProxy, pdev: vk.PhysicalDevice, name: [*:0]const u8) !bool {
    const exts = try instance.enumerateDeviceExtensionPropertiesAlloc(pdev, null, gpa);
    defer gpa.free(exts);
    for (exts) |ext| {
        if (std.mem.eql(u8, std.mem.sliceTo(&ext.extension_name, 0), std.mem.span(name))) return true;
    }
    return false;
}

const Picked = struct { pdev: vk.PhysicalDevice, queue_family: u32 };

fn pickDevice(gpa: std.mem.Allocator, instance: vk.InstanceProxy) !Picked {
    const pdevs = try instance.enumeratePhysicalDevicesAlloc(gpa);
    defer gpa.free(pdevs);
    var best: ?Picked = null;
    var best_rank: u8 = 0;
    for (pdevs) |pdev| {
        const props = instance.getPhysicalDeviceProperties(pdev);
        if (props.api_version < @as(u32, @bitCast(vk.API_VERSION_1_3))) continue;
        if (props.limits.max_push_constants_size < 256) continue;
        if (!try hasExtension(gpa, instance, pdev, vk.device_extensions.khr_push_descriptor.name)) continue;
        const rank: u8 = switch (props.device_type) {
            .discrete_gpu => 4,
            .integrated_gpu => 3,
            .virtual_gpu => 2,
            .cpu => 1,
            else => 1,
        };
        if (rank <= best_rank) continue;
        const families = try instance.getPhysicalDeviceQueueFamilyPropertiesAlloc(pdev, gpa);
        defer gpa.free(families);
        for (families, 0..) |family, i| {
            if (family.queue_flags.graphics) {
                best = .{ .pdev = pdev, .queue_family = @intCast(i) };
                best_rank = rank;
                break;
            }
        }
    }
    return best orelse error.NoVulkanDevice;
}
