#version 450

layout(location = 0) in vec2 uv;
layout(location = 0) out vec4 color;

layout(binding = 0) uniform sampler2D source;

layout(push_constant) uniform Push {
    mat4 select;
    vec4 weight[3];
    vec4 sigma[3];
    vec2 dir;
    float scale;
    float saturation;
    int normalize;
} pc;

float gauss(float x, float s) {
    return exp(-0.5 * x * x / (s * s)) / (s * 2.5066283);
}

vec4 fetch(ivec2 at) {
    ivec2 size = textureSize(source, 0);
    vec4 t = texelFetch(source, clamp(at, ivec2(0), size - 1), 0);
    vec4 r;
    for (int i = 0; i < 4; i++) {
        vec4 m = t * pc.select[i];
        r[i] = max(max(m.x, m.y), max(m.z, m.w));
    }
    return r;
}

void main() {
    vec4 total = pc.weight[0] + pc.weight[1] + pc.weight[2];
    vec4 norm = pc.normalize != 0 ? 1.0 / max(total, vec4(1e-6)) : vec4(1.0);
    vec4 sig[3];
    float reach = 0.0;
    for (int k = 0; k < 3; k++) {
        sig[k] = pc.sigma[k] * pc.scale;
        for (int c = 0; c < 4; c++)
            if (pc.weight[k][c] > 0.0 && sig[k][c] >= 0.3)
                reach = max(reach, sig[k][c]);
    }
    int radius = int(ceil(reach * 3.0));
    ivec2 center = ivec2(gl_FragCoord.xy);
    ivec2 step = ivec2(pc.dir);
    vec4 sum = vec4(0.0);
    for (int i = -radius; i <= radius; i++) {
        float x = float(i);
        vec4 w = vec4(0.0);
        for (int k = 0; k < 3; k++) {
            if (all(equal(pc.weight[k], vec4(0.0))))
                continue;
            if (all(equal(sig[k], sig[k].xxxx)) && sig[k].x >= 0.3) {
                w += pc.weight[k] * vec4(gauss(x, sig[k].x));
                continue;
            }
            for (int c = 0; c < 4; c++) {
                float s = sig[k][c];
                w[c] += pc.weight[k][c] * (s < 0.3 ? (i == 0 ? 1.0 : 0.0) : gauss(x, s));
            }
        }
        sum += fetch(center + step * i) * w;
    }
    color = sum * norm;
    if (pc.saturation != 0.0) {
        float grey = dot(color.rgb, vec3(0.299, 0.587, 0.114));
        color.rgb = mix(vec3(grey), color.rgb, 1.0 + pc.saturation);
    }
}
