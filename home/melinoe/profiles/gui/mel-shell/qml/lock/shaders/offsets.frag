#version 440

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec2 viewSize;
    float broadScale;
    float broadRefraction;
    float fineScale;
    float fineRefraction;
};

vec2 hash22(vec2 p) {
    vec3 p3 = fract(vec3(p.xyx) * vec3(0.1031, 0.1030, 0.0973));
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.xx + p3.yz) * p3.zy) * 2.0 - 1.0;
}

float gnoise(vec2 p) {
    vec2 i = floor(p);
    vec2 f = fract(p);
    vec2 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    float a = dot(hash22(i), f);
    float b = dot(hash22(i + vec2(1.0, 0.0)), f - vec2(1.0, 0.0));
    float c = dot(hash22(i + vec2(0.0, 1.0)), f - vec2(0.0, 1.0));
    float d = dot(hash22(i + vec2(1.0, 1.0)), f - vec2(1.0, 1.0));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

float fbm(vec2 p) {
    const mat2 rot = mat2(0.8, 0.6, -0.6, 0.8);
    float v = 0.0;
    float a = 0.5;
    for (int i = 0; i < 3; i++) {
        v += a * gnoise(p);
        p = rot * p * 2.0 + vec2(17.0, 31.0);
        a *= 0.5;
    }
    return v;
}

vec2 slope(vec2 q) {
    const float e = 0.05;
    return vec2(fbm(q + vec2(e, 0.0)) - fbm(q - vec2(e, 0.0)),
                fbm(q + vec2(0.0, e)) - fbm(q - vec2(0.0, e))) / (2.0 * e);
}

void main() {
    vec2 local = qt_TexCoord0 * viewSize;
    vec2 n = slope(local / broadScale) * broadRefraction
           + slope(local / fineScale + vec2(91.0, 47.0)) * fineRefraction;
    fragColor = vec4(n, 0.0, 1.0);
}
