// A picture that holds numbers, `cells` of them, shown as heat with `lines` lines of the same height.
struct Params { float2 cells; float numbers; float lines; float soft; };

float number(uint of, float2 at, float2 cells) { return image(of, at / cells, 0.0).r; }

// A smooth surface through many numbers, a cubic B-spline from 4 reads
float smooth_number(uint of, float2 at, float2 cells) {
    float2 b = floor(at - 0.5), t = at - 0.5 - b, u = 1.0 - t;
    float2 w0 = u * u * u / 6.0, w1 = (4.0 + t * t * (3.0 * t - 6.0)) / 6.0, w3 = t * t * t / 6.0, w2 = 1.0 - w0 - w1 - w3;
    float2 g = w0 + w1, lo = b - 0.5 + w1 / g, hi = b + 1.5 + w3 / (w2 + w3);
    return lerp(
        lerp(number(of, hi, cells), number(of, float2(lo.x, hi.y), cells), g.x),
        lerp(number(of, float2(hi.x, lo.y), cells), number(of, lo, cells), g.x), g.y);
}

float3 heat(float v) {
    float3 c = lerp(float3(0.07, 0.03, 0.10), float3(0.45, 0.04, 0.18), smoothstep(0.0, 0.35, v));
    c = lerp(c, float3(0.90, 0.22, 0.16), smoothstep(0.30, 0.60, v));
    c = lerp(c, float3(1.00, 0.72, 0.30), smoothstep(0.55, 0.82, v));
    return lerp(c, float3(1.00, 0.97, 0.88), smoothstep(0.80, 1.0, v));
}

float4 shade(Pixel p, Params u) {
    uint of = uint(u.numbers);
    float2 at = p.uv * u.cells;
    float v = u.soft > 0.5 ? smooth_number(of, at, u.cells) : number(of, floor(at) + 0.5, u.cells);
    float3 c = heat(v);
    if (u.lines > 0.5 && u.soft > 0.5) {
        float h = v * u.lines;
        float off = abs(frac(h - 0.5) - 0.5) / max(length(float2(ddx(h), ddy(h))), 1e-5);
        c = lerp(c, v > 0.6 ? float3(0.2, 0.0, 0.08) : float3(1.0, 0.85, 0.8), 0.55 * saturate(0.5 + 0.6 * p.scale - off));
    }
    return float4(c, 1.0);
}
