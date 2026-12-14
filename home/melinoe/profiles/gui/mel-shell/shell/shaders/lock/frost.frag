#version 450

layout(location = 0) in vec2 uv;
layout(location = 0) out vec4 color;

layout(binding = 0) uniform sampler2D blurred;
layout(binding = 1) uniform sampler2D offsets;
layout(binding = 2) uniform sampler2D etch;
layout(binding = 3) uniform sampler2D masks;
layout(binding = 4) uniform sampler2D glyph_masks;
layout(binding = 5) uniform sampler2D grad_lines;
layout(binding = 6) uniform sampler2D grad_glyphs;
layout(binding = 7) uniform sampler2D bloom;

layout(push_constant) uniform Push {
    vec2 view_size;
    vec2 light_dir;
    float pad;
    float left_x;
    float left_w;
    float right_x;
    float right_w;
    float sheen;
    float etch_refraction;
    float etch_brightness;
    float etch_sheen;
    float glint;
    float travel;
    float glow;
    float etch_strength;
    float glyph_relief;
    float star_glow;
    float reveal;
    float key_pulse;
    float clear_glow;
    float lockout;
    float caps;
    float fingerprint;
    float seam;
    float out_scale;
    float blink[5];
    vec4 glow_color;
    vec4 clear_glow_color;
    vec4 key_color;
    vec4 lockout_color;
    vec4 caps_color;
    vec4 fingerprint_color;
    float headroom;
    float hdr_glow;
    float hdr_saturation;
    float bloom_strength;
    float to_bt2020;
} pc;

const mat3 to2020 = mat3(0.6274, 0.0691, 0.0164, 0.3293, 0.9195, 0.0880, 0.0433, 0.0114, 0.8956);
const vec3 luma2020 = vec3(0.2627, 0.6780, 0.0593);

vec3 saturate2020(vec3 c, float s) {
    float y = dot(c, luma2020);
    return max(vec3(y) + (c - vec3(y)) * s, 0.0);
}

float hash(vec2 p) {
    p = fract(p * vec2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

float span(float x, float lo, float w) {
    return clamp(min(x + 0.5, lo + w) - max(x - 0.5, lo), 0.0, 1.0);
}

float elementBlink(vec2 local) {
    vec2 d = vec2(local.x - pc.view_size.x * 0.5, pc.view_size.y * 0.5 - local.y);
    float a = atan(d.y, d.x) - 1.5 * 3.14159265 - 0.2 * 3.14159265;
    int k = int(mod(round(a * 5.0 / 6.2831853), 5.0));
    return pc.blink[k];
}

vec3 srgbToLinear(vec3 c) {
    return mix(c / 12.92, pow((max(c, 0.0) + 0.055) / 1.055, vec3(2.4)), step(0.04045, c));
}

vec3 shoulder(vec3 lin, float peak) {
    float m = max(max(lin.r, lin.g), lin.b);
    if (m <= 1.0 || peak <= 1.0)
        return min(lin, vec3(1.0));
    float room = peak - 1.0;
    float mapped = 1.0 + room * (1.0 - exp(-(m - 1.0) / room));
    return lin * (mapped / m);
}

void main() {
    vec2 p = uv * pc.view_size;
    float left_cover = span(p.x, pc.left_x, pc.left_w);
    float right_cover = span(p.x, pc.right_x, pc.right_w);
    float cover = min(left_cover + right_cover, 1.0);
    if (cover <= 0.0) {
        color = vec4(0.0);
        return;
    }
    vec2 local = left_cover >= right_cover ? p - vec2(pc.left_x, 0.0) : p - vec2(pc.right_x - pc.left_w, 0.0);
    vec2 luv = local / pc.view_size;

    vec2 n = texture(offsets, luv).xy;
    vec4 e = texture(etch, luv);
    vec4 gm = texture(glyph_masks, luv);
    float star_mask = texture(masks, luv).b;
    float glyphs = clamp(e.a - max(e.b, e.r), 0.0, 1.0);
    float line_scale = pc.etch_strength * pc.reveal;
    float line_mask = e.b * line_scale;
    vec2 em = vec2(max(line_mask, e.r), max(glyphs, star_mask));
    float m = max(em.x, em.y);
    vec4 gl = texture(grad_lines, luv);
    vec2 g = (line_mask > e.r ? gl.zw * line_scale : gl.xy) + pc.glyph_relief * texture(grad_glyphs, luv).xy;
    n += g * pc.etch_refraction;

    vec4 c = texture(blurred, (p + n + pc.pad) / (pc.view_size + 2.0 * pc.pad));
    c.rgb += dot(n, pc.light_dir) * pc.sheen * c.a;
    c.rgb += (m * pc.etch_brightness + dot(g, pc.light_dir) * pc.etch_sheen) * c.a;
    if (pc.glint > 0.0 && m > 0.02) {
        float r = hash(floor(local / 3.0));
        float band = 0.5 + 0.5 * sin(dot(local, pc.light_dir) / 90.0 + pc.travel / 70.0);
        float flash = pow(0.5 + 0.5 * sin(r * 6.2832 + pc.travel / 14.0), 10.0);
        c.rgb += vec3(flash * band * band * m * pc.glint) * c.a;
    }
    vec3 base = c.rgb;
    if (pc.glow > 0.0)
        c.rgb += pc.glow_color.rgb * (e.r * 1.4 + e.g * 0.9) * pc.glow;
    if (pc.star_glow > 0.0)
        c.rgb += pc.glow_color.rgb * (e.b * pc.reveal * 0.8 + max(star_mask, glyphs) * 1.8) * pc.star_glow;
    vec3 hdr_added = c.rgb - base;
    float blink = elementBlink(local);
    c.rgb += pc.key_color.rgb * gm.g * blink * pc.key_pulse;
    if (pc.caps > 0.0)
        c.rgb += pc.caps_color.rgb * gm.b * (1.0 - blink) * pc.caps;
    if (pc.fingerprint > 0.0) {
        float fp = clamp(e.r * 1.3 + gm.r * 1.2, 0.0, 1.0);
        c.rgb = mix(c.rgb, pc.fingerprint_color.rgb * c.a, fp * pc.fingerprint);
        c.rgb += pc.fingerprint_color.rgb * e.g * 0.35 * pc.fingerprint;
    }
    if (pc.lockout > 0.0)
        c.rgb = mix(c.rgb, pc.lockout_color.rgb * c.a, glyphs * pc.lockout);
    if (pc.clear_glow > 0.0)
        c.rgb += pc.clear_glow_color.rgb * (e.r * 1.4 + e.g * 0.9 + glyphs * 1.1) * pc.clear_glow;
    c *= cover;

    if (pc.seam > 0.0) {
        float s = max(span(p.x, pc.left_x + pc.left_w - 1.0, 1.0), span(p.x, pc.right_x, 1.0)) * pc.seam;
        c = c * (1.0 - s) + vec4(s);
    }

    vec3 straight = c.a > 0.0 ? max(c.rgb / c.a, 0.0) : vec3(0.0);
    mat3 prim = pc.to_bt2020 > 0.0 ? to2020 : mat3(1.0);
    vec3 lin;
    if (pc.hdr_glow > 0.0 && pc.headroom > 1.0) {
        vec3 base_straight = c.a > 0.0 ? clamp(c.rgb / c.a - hdr_added, 0.0, 1.0) : vec3(0.0);
        vec3 base_lin = srgbToLinear(base_straight);
        vec3 added = max(srgbToLinear(straight) - base_lin, 0.0) * pc.hdr_glow;
        float energy = max(pc.glow, pc.star_glow);
        vec3 bloom_light = srgbToLinear(pc.glow_color.rgb) * texture(bloom, luv).r * energy * pc.bloom_strength;
        vec3 extra = prim * (added + bloom_light);
        if (pc.to_bt2020 > 0.0)
            extra = saturate2020(extra, pc.hdr_saturation);
        lin = shoulder(prim * base_lin + extra, pc.headroom);
    } else {
        lin = prim * srgbToLinear(min(straight, vec3(1.0)));
    }
    color = vec4(lin * c.a * pc.out_scale, c.a);
}
