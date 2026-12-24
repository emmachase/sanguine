// A blur that grows with the distance from a shape. Its copies, each blurred evenly, are made by blur.hlsl half an
// octave apart. Here every pixel mixes the two around the sigma it wants, in step with the variance, and close to the
// shape takes a Gaussian of the sharp picture. Drawn like an app's shader, with the main vertex shader.
//
// data[f.numbers]: the entry that says how it grows (see Step in core/src/scene.blood), sigma at most, how many copies,
//   1 when it's painted over the sharp picture, which then stays as it is where there's no blur
// Then 3 entries for the sharp picture and for every copy: its slot, its size in texels, -, and where it is, as for screen_fill.
#include "common.hlsl"

// Up to this sigma straight from the sharp picture
static const float NEAR = 1.25;

float4 tap(uint of, float2 at) {
    float4 to = data[of + 1], within = data[of + 2];
    return textures[NonUniformResourceIndex((uint)data[of].x)].SampleLevel(smooth_clamp,
        clamp(at * to.xy + to.zw, within.xy, within.zw), 0);
}

float4 near(uint of, float2 at, float sigma) {
    // Two texels per tap, weighted by where between them it is
    float k = -0.5 / max(sigma * sigma, 1e-4);
    float a = exp(k), b = exp(4 * k), c = exp(9 * k), d = exp(16 * k);
    float one = 1 + b / max(a + b, 1e-30), three = 3 + d / max(c + d, 1e-30);
    float where[5] = { -three, -one, 0, one, three };
    float w[5] = { c + d, a + b, 1, a + b, c + d };
    float4 sum = 0;
    float all = 0;
    [loop] for (int y = 0; y < 5; y++) {
        [loop] for (int x = 0; x < 5; x++) {
            float m = w[x] * w[y];
            if (m < 1e-5) continue;
            sum += tap(of, at + float2(where[x], where[y])) * m;
            all += m;
        }
    }
    return sum / all;
}

// A copy enlarged with a cubic B-spline, from 4 taps
float4 copy(uint of, float2 at) {
    // Not asked from the texture: Windows' software renderer loses the device over that here
    float2 size = data[of].yz;
    float2 per = data[of + 1].xy * size;    // Texels to a pixel
    float2 st = (at * data[of + 1].xy + data[of + 1].zw) * size - 0.5, b = floor(st), t = st - b, u = 1 - t;
    float2 w0 = u * u * u / 6, w1 = (4 + t * t * (3 * t - 6)) / 6, w3 = t * t * t / 6, w2 = 1 - w0 - w1 - w3;
    float2 g = w0 + w1, lo = (b - 1 + w1 / g - st) / per, hi = (b + 1 + w3 / (w2 + w3) - st) / per;
    return lerp(
        lerp(tap(of, at + hi), tap(of, at + float2(lo.x, hi.y)), g.x),
        lerp(tap(of, at + float2(hi.x, lo.y)), tap(of, at + lo), g.x), g.y);
}

// The variance of copy k, in pixels, with what enlarging adds
float variance(uint k) {
    float size = float(1u << (k / 2 + 1));
    return (k & 1 ? 1.9166667 : 0.9166667) * size * size - 0.5833333;
}

float4 ps(Varying v) : SV_Target {
    Quad q = quads[v.n];
    float2 at = v.at.xy + f.origin;
    float4 how = data[f.numbers], by = data[(uint)how.x];
    float d = sd_ops((uint)by.x, (uint)by.y, space_of((uint)by.z, at).p);
    float t = by.w == 0 ? (d > 0 ? 1 : 0) : saturate(d / by.w);
    float sigma = how.y * t * t * (3 - 2 * t);
    // Painted before the test for nothing to do, since the edges need their neighbors
    float cover = box(q, space_of(q.xform, at), 1).a;
    if (q.clip != 0) cover *= clip_cov(q.clip, at);
    cover *= unpack(q.color).a;

    uint sharp = f.numbers + 1, copies = sharp + 3, count = (uint)how.z;
    if (sigma < 0.05) return how.w != 0 ? 0 : tap(sharp, at) * cover;
    float want = sigma * sigma;
    float4 c;
    if (want <= NEAR * NEAR || count == 0) c = near(sharp, at, min(sigma, NEAR));
    else {
        uint k = 0;
        [loop] while (k + 1 < count && variance(k) < want) k++;
        float least = k == 0 ? NEAR * NEAR : variance(k - 1);
        float m = saturate((want - least) / (variance(k) - least));
        c = lerp(k == 0 ? near(sharp, at, NEAR) : copy(copies + 3 * (k - 1), at), copy(copies + 3 * k, at), m);
    }
    return dithered(c * cover, at);
}
