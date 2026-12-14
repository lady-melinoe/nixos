#version 450

layout(location = 0) in vec2 uv;
layout(location = 0) out vec4 color;

layout(push_constant) uniform Push {
    vec2 size;
    float time;
    float peak;
} pc;

void main() {
    vec3 ramp = vec3(uv.x, uv.y, 1.0 - uv.x);
    float band = step(0.75, uv.y);
    vec3 hdr = vec3(uv.x * pc.peak);
    color = vec4(mix(ramp, hdr, band), 1.0);
}
