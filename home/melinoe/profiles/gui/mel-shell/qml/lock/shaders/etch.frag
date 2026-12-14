#version 440

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec2 viewSize;
    float wobble;
    float wobbleScale;
    float depthVariation;
    float depthScale;
    float grit;
    float lineAmount;
};

layout(binding = 1) uniform sampler2D source;
layout(binding = 2) uniform sampler2D ringSource;
layout(binding = 3) uniform sampler2D haloSource;
layout(binding = 4) uniform sampler2D glyphSource;

float hash(vec2 p) {
    p = fract(p * vec2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

float noise(vec2 p) {
    vec2 i = floor(p);
    vec2 f = fract(p);
    vec2 u = f * f * (3.0 - 2.0 * f);
    return mix(mix(hash(i), hash(i + vec2(1.0, 0.0)), u.x),
               mix(hash(i + vec2(0.0, 1.0)), hash(i + vec2(1.0, 1.0)), u.x), u.y);
}

float fbm(vec2 p) {
    return 0.6 * noise(p) + 0.3 * noise(p * 2.1 + 17.0) + 0.1 * noise(p * 4.3 + 31.0);
}

void main() {
    vec2 p = qt_TexCoord0 * viewSize;
    vec2 d = vec2(fbm(p / wobbleScale), fbm(p / wobbleScale + 91.7)) * 2.0 - 1.0;
    vec2 q = (p + d * wobble) / viewSize;
    float lines = texture(source, q).a * lineAmount;
    float ring = texture(ringSource, q).a;
    float halo = texture(haloSource, qt_TexCoord0).a;
    float glyph = texture(glyphSource, q).a;
    float depth = mix(1.0, smoothstep(0.15, 0.85, fbm(p / depthScale + 53.1)), depthVariation);
    float chip = mix(1.0, step(0.25, hash(floor(p / 1.5))) * (0.6 + 0.4 * noise(p / 3.0)), grit);
    float rough = depth * chip;
    fragColor = vec4(ring * rough, halo, lines * rough, max(max(lines, ring), glyph) * rough) * qt_Opacity;
}
