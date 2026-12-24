// The passes of a blur, each over the whole viewport. Below 3.6 pixels a Gaussian in two passes, above it dual Kawase:
// a few times down to half the size, then up again except for the last time, which the main shader's sampler does.
//
// The constants are read differently here:
//   origin: top left of the area in the source, in its texels   scale: 1 / size of the source   first: its slot
//   numbers: 0 Gaussian, 1 down, 2 up, and for a blur that grows 3 down, 4 wider at the same size, 5 only a copy
//   px: sigma, or the offset of the taps in texels of the source
//   gamma.xy, pad.xy: the least and the most of the area that may be read   gamma.zw: direction of the Gaussian
#include "common.hlsl"

[RootSignature(ROOT)]
float4 vs(uint v : SV_VertexID) : SV_Position { return float4(v == 1 ? 3 : -1, v == 2 ? -3 : 1, 0, 1); }

float4 tap(float2 at) {
    at = clamp(at, f.gamma.xy + 0.5, f.pad.xy - 0.5) + f.origin;
    return textures[f.first].SampleLevel(smooth_clamp, at * f.scale, 0);
}

float4 ps(float4 pos : SV_Position) : SV_Target {
    float2 p = pos.xy;
    float o = f.px;
    float4 c;
    if (f.numbers == 0) {
        // Two texels per tap, weighted by where between them it is
        c = tap(p);
        float sum = 1, k = -0.5 / max(o * o, 1e-6);
        [loop] for (float i = 1; i < 3 * o + 1; i += 2) {
            float a = exp(i * i * k), b = exp((i + 1) * (i + 1) * k), w = a + b;
            if (w < 1e-6) break;
            float2 d = f.gamma.zw * (i + b / w);
            c += (tap(p + d) + tap(p - d)) * w;
            sum += 2 * w;
        }
        return c / sum;
    }
    if (f.numbers == 1) {
        p *= 2;
        return (4 * tap(p) + tap(p + o) + tap(p - o) + tap(p + float2(o, -o)) + tap(p + float2(-o, o))) / 8;
    }
    if (f.numbers == 5) return tap(p);
    if (f.numbers >= 3) {
        // [1 7 21 35 35 21 7 1] / 128 or [1 4 6 4 1] / 16 each way, two texels per tap
        bool down = f.numbers == 3;
        float x[4] = { -2.625, -0.875, 0.875, 2.625 }, w[4] = { 0.0625, 0.4375, 0.4375, 0.0625 };
        if (down) p *= 2;
        else { x[0] = -1.2; x[1] = 0; x[2] = 1.2; w[0] = w[2] = 0.3125; w[1] = 0.375; }
        c = 0;
        int n = down ? 4 : 3;
        [loop] for (int j = 0; j < n; j++) [loop] for (int i = 0; i < n; i++) c += tap(p + float2(x[i], x[j])) * (w[i] * w[j]);
        return c;
    }
    p *= 0.5;
    float h = 0.5 * o;
    c = tap(p + float2(o, 0)) + tap(p - float2(o, 0)) + tap(p + float2(0, o)) + tap(p - float2(0, o));
    return (c + 2 * (tap(p + h) + tap(p - h) + tap(p + float2(h, -h)) + tap(p + float2(-h, h)))) / 12;
}
