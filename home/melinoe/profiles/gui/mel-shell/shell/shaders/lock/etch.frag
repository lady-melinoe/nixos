#version 450

layout(location = 0) in vec2 uv;
layout(location = 0) out vec4 color;

layout(binding = 0) uniform sampler2D masks;
layout(binding = 1) uniform sampler2D glyph_masks;

layout(push_constant) uniform Push {
    vec2 view_size;
    float wobble;
    float wobble_scale;
    float depth_variation;
    float depth_scale;
    float grit;
    float line_amount;
} pc;

float hash(vec2 p) {
    p = fract(p * vec2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

float noise(vec2 p) {
    vec2 i = floor(p);
    vec2 f = fract(p);
    vec2 u = f * f * (3.0 - 2.0 * f);
    return mix(mix(hash(i), hash(i + vec2(1.0, 0.0)), u.x),
               mix(hash(i + vec2(0.0, 1.0)), hash(i + vec2(1.0, 1.0)), u.x), u.y);
}

float fbm(vec2 p) {
    return 0.6 * noise(p) + 0.3 * noise(p * 2.1 + 17.0) + 0.1 * noise(p * 4.3 + 31.0);
}

void main() {
    vec2 p = uv * pc.view_size;
    vec2 d = vec2(fbm(p / pc.wobble_scale), fbm(p / pc.wobble_scale + 91.7)) * 2.0 - 1.0;
    vec2 q = (p + d * pc.wobble) / pc.view_size;
    vec4 m = texture(masks, q);
    float lines = m.r * pc.line_amount;
    float ring = m.g;
    float halo = texture(masks, uv).a;
    float glyph = texture(glyph_masks, q).a;
    float depth = mix(1.0, smoothstep(0.15, 0.85, fbm(p / pc.depth_scale + 53.1)), pc.depth_variation);
    float chip = mix(1.0, step(0.25, hash(floor(p / 1.5))) * (0.6 + 0.4 * noise(p / 3.0)), pc.grit);
    float rough = depth * chip;
    color = vec4(ring * rough, halo, lines * rough, max(max(lines, ring), glyph) * rough);
}
