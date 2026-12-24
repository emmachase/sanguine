// The passes of a blur, the port of shaders/blur.hlsl, see there. The texture is bound by itself, not by its slot, and
// `first` isn't used. The constants are read as there:
//   origin: top left of the area in the source, in its texels   scale: 1 / size of the source
//   numbers: 0 Gaussian, 1 down, 2 up, and for a blur that grows 3 down, 4 wider at the same size, 5 only a copy
//   px: sigma, or the offset of the taps in texels of the source
//   gamma.xy, pad.xy: the least and the most of the area that may be read   gamma.zw: direction of the Gaussian
};

struct Pass { float4 at [[position]]; };

vertex Pass pass_vs(uint v [[vertex_id]]) {
    Pass o;
    o.at = float4(v == 1 ? 3.0 : -1.0, v == 2 ? -3.0 : 1.0, 0.0, 1.0);
    return o;
}

float4 tap(texture2d<float> from, constant Frame& f, float2 at) {
    at = clamp(at, f.gamma.xy + 0.5, f.pad.xy - 0.5) + f.origin;
    return from.sample(smooth_clamp, at * f.scale, level(0.0));
}

fragment float4 blur_ps(Pass v [[stage_in]], constant Frame& f [[buffer(0)]], texture2d<float> from [[texture(0)]]) {
    float2 p = v.at.xy;
    float o = f.px;
    float4 c;
    if (f.numbers == 0) {
        // Two texels per tap, weighted by where between them it is
        c = tap(from, f, p);
        float sum = 1.0, k = -0.5 / max(o * o, 1e-6);
        for (float i = 1.0; i < 3.0 * o + 1.0; i += 2.0) {
            float a = exp(i * i * k), b = exp((i + 1.0) * (i + 1.0) * k), w = a + b;
            if (w < 1e-6) break;
            float2 d = f.gamma.zw * (i + b / w);
            c += (tap(from, f, p + d) + tap(from, f, p - d)) * w;
            sum += 2.0 * w;
        }
        return c / sum;
    }
    if (f.numbers == 1) {
        p *= 2.0;
        return (4.0 * tap(from, f, p) + tap(from, f, p + o) + tap(from, f, p - o) + tap(from, f, p + float2(o, -o))
            + tap(from, f, p + float2(-o, o))) / 8.0;
    }
    if (f.numbers == 5) return tap(from, f, p);
    if (f.numbers >= 3) {
        // [1 7 21 35 35 21 7 1] / 128 or [1 4 6 4 1] / 16 each way, two texels per tap
        bool down = f.numbers == 3;
        float x[4] = { -2.625, -0.875, 0.875, 2.625 }, w[4] = { 0.0625, 0.4375, 0.4375, 0.0625 };
        if (down) p *= 2.0;
        else { x[0] = -1.2; x[1] = 0.0; x[2] = 1.2; w[0] = w[2] = 0.3125; w[1] = 0.375; }
        c = float4(0.0);
        int n = down ? 4 : 3;
        for (int j = 0; j < n; j++) for (int i = 0; i < n; i++) c += tap(from, f, p + float2(x[i], x[j])) * (w[i] * w[j]);
        return c;
    }
    p *= 0.5;
    float h = 0.5 * o;
    c = tap(from, f, p + float2(o, 0.0)) + tap(from, f, p - float2(o, 0.0)) + tap(from, f, p + float2(0.0, o))
        + tap(from, f, p - float2(0.0, o));
    return (c + 2.0 * (tap(from, f, p + h) + tap(from, f, p - h) + tap(from, f, p + float2(h, -h))
        + tap(from, f, p + float2(-h, h)))) / 12.0;
}
