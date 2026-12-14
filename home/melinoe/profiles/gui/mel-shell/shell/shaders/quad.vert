#version 450

layout(location = 0) out vec2 uv;

layout(push_constant) uniform Push {
    vec4 rect;
    vec2 target;
    vec2 pad;
    vec4 color;
    float coverage_gamma;
} pc;

void main() {
    int i = gl_VertexIndex;
    vec2 corner = vec2((i == 1 || i == 2 || i == 4) ? 1.0 : 0.0, (i == 2 || i == 4 || i == 5) ? 1.0 : 0.0);
    uv = corner;
    vec2 p = pc.rect.xy + corner * pc.rect.zw;
    gl_Position = vec4(p / pc.target * 2.0 - 1.0, 0.0, 1.0);
}
