#version 450

layout(location = 0) in vec2 uv;
layout(location = 0) out vec4 color;

layout(binding = 0) uniform sampler2D etch;
layout(binding = 1) uniform sampler2D masks;

layout(push_constant) uniform Push {
    vec2 view_size;
    float glyph_pass;
} pc;

vec3 sampleMasks(vec2 p) {
    vec2 t_uv = p / pc.view_size;
    vec4 t = texture(etch, t_uv);
    float glyph = max(clamp(t.a - max(t.b, t.r), 0.0, 1.0), texture(masks, t_uv).b);
    return vec3(t.r, t.b, glyph);
}

void main() {
    vec2 p = uv * pc.view_size;
    vec3 dx = sampleMasks(p + vec2(1.0, 0.0)) - sampleMasks(p - vec2(1.0, 0.0));
    vec3 dy = sampleMasks(p + vec2(0.0, 1.0)) - sampleMasks(p - vec2(0.0, 1.0));
    if (pc.glyph_pass > 0.5)
        color = vec4(dx.z, dy.z, 0.0, 1.0);
    else
        color = vec4(dx.x, dy.x, dx.y, dy.y);
}
