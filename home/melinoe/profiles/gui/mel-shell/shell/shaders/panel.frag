#version 450

layout(location = 0) in vec2 uv;
layout(location = 0) out vec4 color;

layout(push_constant) uniform Push {
    vec2 size;
    float alpha;
    float out_scale;
    float headroom;
    float radius;
} pc;

vec3 srgbToLinear(vec3 c) {
    return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(0.04045, c));
}

float roundedBox(vec2 p, vec2 half_size, float r) {
    vec2 q = abs(p) - half_size + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

void main() {
    vec2 p = (uv - 0.5) * pc.size;
    float d = roundedBox(p, pc.size * 0.5, pc.radius);
    float coverage = clamp(0.5 - d, 0.0, 1.0);

    vec3 top = srgbToLinear(vec3(0x2c, 0x0d, 0x52) / 255.0);
    vec3 bottom = srgbToLinear(vec3(0x24, 0x08, 0x44) / 255.0);
    vec3 base = mix(top, bottom, uv.y);
    float edge = smoothstep(1.5, 0.0, abs(d + 0.75));
    vec3 rim = srgbToLinear(vec3(0x4a, 0x2a, 0x78) / 255.0);
    vec3 rgb = mix(base, rim, edge * 0.6);

    float a = coverage * pc.alpha;
    const mat3 to2020 = mat3(0.6274, 0.0691, 0.0164, 0.3293, 0.9195, 0.0880, 0.0433, 0.0114, 0.8956);
    color = vec4(to2020 * rgb * pc.out_scale * a, a);
}
