#version 440

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec2 viewSize;
    float glyphPass;
};

layout(binding = 1) uniform sampler2D etch;
layout(binding = 2) uniform sampler2D stars;

vec3 masks(vec2 p) {
    vec2 uv = p / viewSize;
    vec4 t = texture(etch, uv);
    float glyph = max(clamp(t.a - max(t.b, t.r), 0.0, 1.0), texture(stars, uv).a);
    return vec3(t.r, t.b, glyph);
}

void main() {
    vec2 p = qt_TexCoord0 * viewSize;
    vec3 dx = masks(p + vec2(1.0, 0.0)) - masks(p - vec2(1.0, 0.0));
    vec3 dy = masks(p + vec2(0.0, 1.0)) - masks(p - vec2(0.0, 1.0));
    if (glyphPass > 0.5)
        fragColor = vec4(dx.z, dy.z, 0.0, 1.0);
    else
        fragColor = vec4(dx.x, dy.x, dx.y, dy.y);
}
