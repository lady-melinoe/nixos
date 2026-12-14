const std = @import("std");

pub const Ease = enum {
    linear,
    in_quad,
    out_quad,
    in_out_quad,
    out_cubic,
    in_out_cubic,
    in_out_sine,

    pub fn apply(e: Ease, t: f32) f32 {
        return switch (e) {
            .linear => t,
            .in_quad => t * t,
            .out_quad => 1 - (1 - t) * (1 - t),
            .in_out_quad => if (t < 0.5) 2 * t * t else 1 - std.math.pow(f32, -2 * t + 2, 2) / 2,
            .out_cubic => 1 - std.math.pow(f32, 1 - t, 3),
            .in_out_cubic => if (t < 0.5) 4 * t * t * t else 1 - std.math.pow(f32, -2 * t + 2, 3) / 2,
            .in_out_sine => -(@cos(std.math.pi * t) - 1) / 2,
        };
    }
};

pub const Step = struct {
    to: f32,
    ms: u32,
    ease: Ease = .linear,
};

pub const Anim = struct {
    value: f32 = 0,
    steps: [3]Step = undefined,
    count: u8 = 0,
    index: u8 = 0,
    from: f32 = 0,
    start_ns: u64 = 0,

    pub fn active(a: *const Anim) bool {
        return a.index < a.count;
    }

    pub fn run(a: *Anim, now: u64, steps: []const Step) void {
        std.debug.assert(steps.len <= a.steps.len);
        @memcpy(a.steps[0..steps.len], steps);
        a.count = @intCast(steps.len);
        a.index = 0;
        a.from = a.value;
        a.start_ns = now;
    }

    pub fn to(a: *Anim, now: u64, target: f32, ms: u32, ease: Ease) void {
        if (a.value == target and !a.active()) return;
        a.run(now, &.{.{ .to = target, .ms = ms, .ease = ease }});
    }

    pub fn set(a: *Anim, value: f32) void {
        a.value = value;
        a.count = 0;
        a.index = 0;
    }

    pub fn stop(a: *Anim) void {
        a.count = 0;
        a.index = 0;
    }

    pub fn update(a: *Anim, now: u64) void {
        while (a.index < a.count) {
            const step = a.steps[a.index];
            const dur: u64 = @as(u64, step.ms) * std.time.ns_per_ms;
            const elapsed = now -| a.start_ns;
            if (dur == 0 or elapsed >= dur) {
                a.value = step.to;
                a.from = step.to;
                a.start_ns += dur;
                a.index += 1;
                continue;
            }
            const t = @as(f32, @floatFromInt(elapsed)) / @as(f32, @floatFromInt(dur));
            a.value = a.from + (step.to - a.from) * step.ease.apply(t);
            return;
        }
    }
};
