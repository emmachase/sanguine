// A blur that grows with the distance from a shape, the port of shaders/grow.hlsl, see there.

// Up to this sigma straight from the sharp picture
#define NEAR 1.25

float4 tap(uint of, float2 at) {
    float4 to = data[of + 1], within = data[of + 2];
    return textures[uint(data[of].x)].t.sample(smooth_clamp, clamp(at * to.xy + to.zw, within.xy, within.zw), level(0.0));
}

float4 near(uint of, float2 at, float sigma) {
    // Two texels per tap, weighted by where between them it is
    float k = -0.5 / max(sigma * sigma, 1e-4);
    float a = exp(k), b = exp(4.0 * k), c = exp(9.0 * k), d = exp(16.0 * k);
    float one = 1.0 + b / max(a + b, 1e-30), three = 3.0 + d / max(c + d, 1e-30);
    float where[5] = { -three, -one, 0.0, one, three };
    float w[5] = { c + d, a + b, 1.0, a + b, c + d };
    float4 sum = float4(0.0);
    float all = 0.0;
    for (int y = 0; y < 5; y++) {
        for (int x = 0; x < 5; x++) {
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
    float2 size = float2(data[of].y, data[of].z);
    float2 per = data[of + 1].xy * size;    // Texels to a pixel
    float2 st = (at * data[of + 1].xy + data[of + 1].zw) * size - 0.5, b = floor(st), t = st - b, u = 1.0 - t;
    float2 w0 = u * u * u / 6.0, w1 = (4.0 + t * t * (3.0 * t - 6.0)) / 6.0, w3 = t * t * t / 6.0, w2 = 1.0 - w0 - w1 - w3;
    float2 g = w0 + w1, lo = (b - 1.0 + w1 / g - st) / per, hi = (b + 1.0 + w3 / (w2 + w3) - st) / per;
    return mix(
        mix(tap(of, at + hi), tap(of, at + float2(lo.x, hi.y)), g.x),
        mix(tap(of, at + float2(hi.x, lo.y)), tap(of, at + lo), g.x), g.y);
}

// The variance of copy k, in pixels, with what enlarging adds
float variance(uint k) {
    float size = float(1u << (k / 2 + 1));
    return ((k & 1) != 0 ? 1.9166667 : 0.9166667) * size * size - 0.5833333;
}

float4 ps(Varying v) {
    Quad q = quads[v.n];
    float2 at = v.at.xy + f->origin;
    float4 how = data[f->numbers], by = data[uint(how.x)];
    float d = sd_ops(uint(by.x), uint(by.y), space_of(uint(by.z), at).p);
    float t = by.w == 0.0 ? (d > 0.0 ? 1.0 : 0.0) : saturate(d / by.w);
    float sigma = how.y * t * t * (3.0 - 2.0 * t);
    // Painted before the test for nothing to do, since the edges need their neighbors
    float cover = box(q, space_of(q.xform, at), float4(1.0)).a;
    if (q.clip != 0) cover *= clip_cov(q.clip, at);
    cover *= unpack(q.color).a;

    uint sharp = f->numbers + 1, copies = sharp + 3, count = uint(how.z);
    if (sigma < 0.05) return how.w != 0.0 ? float4(0.0) : tap(sharp, at) * cover;
    float want = sigma * sigma;
    float4 c;
    if (want <= NEAR * NEAR || count == 0) c = near(sharp, at, min(sigma, NEAR));
    else {
        uint k = 0;
        while (k + 1 < count && variance(k) < want) k++;
        float least = k == 0 ? NEAR * NEAR : variance(k - 1);
        float m = saturate((want - least) / (variance(k) - least));
        c = mix(k == 0 ? near(sharp, at, NEAR) : copy(copies + 3 * (k - 1), at), copy(copies + 3 * k, at), m);
    }
    return dithered(c * cover, at);
}
};

vertex Varying main_vs(uint v [[vertex_id]], uint i [[instance_id]], BINDINGS) {
    Shader s = BOUND;
    return s.corner(v, f.first + i);
}

fragment float4 grow_ps(Varying v [[stage_in]], BINDINGS) {
    Shader s = BOUND;
    return s.ps(v);
}
