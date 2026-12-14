#version 450

layout(location = 0) in vec2 uv;
layout(location = 0) out vec4 color;

layout(binding = 0) uniform sampler2D coverage;

layout(push_constant) uniform Push {
    vec4 rect;
    vec2 target;
    vec2 pad;
    vec4 color;
    float coverage_gamma;
} pc;

void main() {
    float a = pow(texture(coverage, uv).r, pc.coverage_gamma) * pc.color.a;
    color = vec4(pc.color.rgb * a, a);
}
