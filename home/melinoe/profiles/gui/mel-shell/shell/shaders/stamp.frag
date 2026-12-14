#version 450

layout(location = 0) in vec2 p;
layout(location = 1) flat in vec4 geo;
layout(location = 2) flat in vec4 channels;
layout(location = 3) flat in vec2 params;
layout(location = 0) out vec4 color;

layout(binding = 0) uniform sampler2DArray glyphs;

layout(push_constant) uniform Push {
    vec2 view_size;
    float scale;
} pc;

void main() {
    float coverage;
    if (params.y < 0.5) {
        vec2 a = geo.xy;
        vec2 ab = geo.zw - a;
        float t = clamp(dot(p - a, ab) / max(dot(ab, ab), 1e-6), 0.0, 1.0);
        float d = length(p - a - ab * t);
        coverage = clamp((params.x * 0.5 - d) * pc.scale + 0.5, 0.0, 1.0);
    } else {
        vec2 uv = (p - geo.xy) / geo.z + 0.5;
        bool inside = all(greaterThanEqual(uv, vec2(0.0))) && all(lessThanEqual(uv, vec2(1.0)));
        coverage = inside ? texture(glyphs, vec3(uv, geo.w)).a : 0.0;
    }
    color = channels * coverage;
}
