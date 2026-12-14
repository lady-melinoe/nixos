#version 450

layout(location = 0) in vec2 uv;
layout(location = 0) out vec4 color;

layout(binding = 0) uniform sampler2D wallpaper;

layout(push_constant) uniform Push {
    vec2 view_size;
    float pad;
    float tint_opacity;
    vec4 tint;
} pc;

vec3 cover(vec2 p, vec2 box) {
    vec2 img = vec2(textureSize(wallpaper, 0));
    float s = max(box.x / img.x, box.y / img.y);
    return texture(wallpaper, ((p - box * 0.5) / s + img * 0.5) / img).rgb;
}

void main() {
    vec2 padded = pc.view_size + 2.0 * pc.pad;
    vec2 p = uv * padded;
    vec2 inner = p - pc.pad;
    vec3 c = all(greaterThanEqual(inner, vec2(0.0))) && all(lessThan(inner, pc.view_size))
        ? cover(inner, pc.view_size)
        : cover(p, padded);
    color = vec4(mix(c, pc.tint.rgb, pc.tint_opacity), 1.0);
}
