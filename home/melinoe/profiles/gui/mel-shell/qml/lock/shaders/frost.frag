#version 440

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec2 viewSize;
    vec2 lightDir;
    float pad;
    float leftX;
    float leftW;
    float rightX;
    float rightW;
    float sheen;
};

layout(binding = 1) uniform sampler2D blurred;
layout(binding = 2) uniform sampler2D offsets;

void main() {
    vec2 p = qt_TexCoord0 * viewSize;
    float leftCover = clamp(min(p.x + 0.5, leftX + leftW) - max(p.x - 0.5, leftX), 0.0, 1.0);
    float rightCover = clamp(min(p.x + 0.5, rightX + rightW) - max(p.x - 0.5, rightX), 0.0, 1.0);
    float cover = min(leftCover + rightCover, 1.0);
    if (cover <= 0.0) {
        fragColor = vec4(0.0);
        return;
    }
    vec2 local = leftCover >= rightCover ? p - vec2(leftX, 0.0) : p - vec2(rightX - leftW, 0.0);

    vec2 n = texture(offsets, local / viewSize).xy;

    vec2 uv = (p + n + pad) / (viewSize + 2.0 * pad);
    vec4 c = texture(blurred, uv);
    c.rgb += dot(n, lightDir) * sheen * c.a;
    fragColor = c * (cover * qt_Opacity);
}
