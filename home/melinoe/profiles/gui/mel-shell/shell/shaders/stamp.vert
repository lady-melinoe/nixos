#version 450

layout(location = 0) in vec4 geo;
layout(location = 1) in vec4 channels;
layout(location = 2) in vec2 params;

layout(location = 0) out vec2 p;
layout(location = 1) flat out vec4 v_geo;
layout(location = 2) flat out vec4 v_channels;
layout(location = 3) flat out vec2 v_params;

layout(push_constant) uniform Push {
    vec2 view_size;
    float scale;
} pc;

void main() {
    vec2 lo;
    vec2 hi;
    float margin = 2.0 / pc.scale;
    if (params.y < 0.5) {
        float r = params.x * 0.5 + margin;
        lo = min(geo.xy, geo.zw) - r;
        hi = max(geo.xy, geo.zw) + r;
    } else {
        lo = geo.xy - geo.z * 0.5 - margin;
        hi = geo.xy + geo.z * 0.5 + margin;
    }
    int i = gl_VertexIndex;
    vec2 corner = vec2((i == 1 || i == 2 || i == 4) ? 1.0 : 0.0, (i == 2 || i == 4 || i == 5) ? 1.0 : 0.0);
    p = mix(lo, hi, corner);
    v_geo = geo;
    v_channels = channels;
    v_params = params;
    gl_Position = vec4(p / pc.view_size * 2.0 - 1.0, 0.0, 1.0);
}
