#version 450

layout(location = 0) in vec2 uv;
layout(location = 0) out vec4 color;

layout(binding = 0) uniform sampler2D image;

layout(push_constant) uniform Push {
    vec4 rect;
    vec2 target;
    vec2 pad;
    vec4 params;
    float unused;
} pc;

const mat3 to2020 = mat3(0.6274, 0.0691, 0.0164, 0.3293, 0.9195, 0.0880, 0.0433, 0.0114, 0.8956);

vec3 srgbToLinear(vec3 c) {
    return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(0.04045, c));
}

void main() {
    vec4 s = texture(image, uv);
    vec3 lin = srgbToLinear(s.rgb);
    if (pc.params.y > 0.5) lin = to2020 * lin;
    color = vec4(lin * s.a * pc.params.x, s.a);
}
