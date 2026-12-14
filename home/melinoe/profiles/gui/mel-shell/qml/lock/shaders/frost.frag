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
    float etchRefraction;
    float etchBrightness;
    float etchSheen;
    float glint;
    float travel;
    float glow;
    vec4 glowColor;
    float etchStrength;
    float glyphRelief;
    float starGlow;
    float reveal;
    float keyPulse;
    float clearGlow;
    vec4 clearGlowColor;
    vec4 keyColor;
    float lockout;
    vec4 lockoutColor;
    float caps;
    vec4 capsColor;
    float fingerprint;
    vec4 fingerprintColor;
};

layout(binding = 1) uniform sampler2D blurred;
layout(binding = 2) uniform sampler2D offsets;
layout(binding = 3) uniform sampler2D etch;
layout(binding = 4) uniform sampler2D stars;
layout(binding = 5) uniform sampler2D pulse;
layout(binding = 6) uniform sampler2D capsSource;
layout(binding = 7) uniform sampler2D fingerprintSource;
layout(binding = 8) uniform sampler2D gradLines;
layout(binding = 9) uniform sampler2D gradGlyphs;

float hash(vec2 p) {
    p = fract(p * vec2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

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

    vec2 luv = local / viewSize;
    vec4 e = texture(etch, luv);
    float starMask = texture(stars, luv).a;
    float lineScale = etchStrength * reveal;
    float lineMask = e.b * lineScale;
    vec2 em = vec2(max(lineMask, e.r), max(clamp(e.a - max(e.b, e.r), 0.0, 1.0), starMask));
    float m = max(em.x, em.y);
    vec4 gl = texture(gradLines, luv);
    vec2 g = (lineMask > e.r ? gl.zw * lineScale : gl.xy) + glyphRelief * texture(gradGlyphs, luv).xy;
    n += g * etchRefraction;

    vec2 uv = (p + n + pad) / (viewSize + 2.0 * pad);
    vec4 c = texture(blurred, uv);
    c.rgb += dot(n, lightDir) * sheen * c.a;
    c.rgb += (m * etchBrightness + dot(g, lightDir) * etchSheen) * c.a;
    if (glint > 0.0 && m > 0.02) {
        vec2 cell = floor(local / 3.0);
        float r = hash(cell);
        float band = 0.5 + 0.5 * sin(dot(local, lightDir) / 90.0 + travel / 70.0);
        float flash = pow(0.5 + 0.5 * sin(r * 6.2832 + travel / 14.0), 10.0);
        c.rgb += vec3(flash * band * band * m * glint) * c.a;
    }
    if (glow > 0.0)
        c.rgb += glowColor.rgb * (e.r * 1.4 + e.g * 0.9) * glow;
    if (starGlow > 0.0)
        c.rgb += glowColor.rgb * (e.b * reveal * 0.8 + max(starMask, clamp(e.a - max(e.b, e.r), 0.0, 1.0)) * 1.8) * starGlow;
    c.rgb += keyColor.rgb * texture(pulse, local / viewSize).a * keyPulse;
    if (caps > 0.0)
        c.rgb += capsColor.rgb * texture(capsSource, local / viewSize).a * caps;
    if (fingerprint > 0.0) {
        float fp = clamp(e.r * 1.3 + texture(fingerprintSource, local / viewSize).a * 1.2, 0.0, 1.0);
        c.rgb = mix(c.rgb, fingerprintColor.rgb * c.a, fp * fingerprint);
        c.rgb += fingerprintColor.rgb * e.g * 0.35 * fingerprint;
    }
    if (lockout > 0.0)
        c.rgb = mix(c.rgb, lockoutColor.rgb * c.a, clamp(e.a - max(e.b, e.r), 0.0, 1.0) * lockout);
    if (clearGlow > 0.0) {
        float glyphs = clamp(e.a - max(e.b, e.r), 0.0, 1.0);
        c.rgb += clearGlowColor.rgb * (e.r * 1.4 + e.g * 0.9 + glyphs * 1.1) * clearGlow;
    }
    fragColor = c * (cover * qt_Opacity);
}
