// The values given with the box, `cells` of them across and down, shown as heat with `lines` lines of the same height.
struct Params { float2 cells; float lines; float soft; };

// Those outside are like the nearest at the edge
float number(float2 cell, float2 cells) {
    float2 c = clamp(cell, 0.0, cells - 1.0);
    return value(uint(c.y * cells.x + c.x + 0.5));
}

// A smooth surface through many numbers: a cubic B-spline
float smooth_number(float2 at, float2 cells) {
    float2 b = floor(at - 0.5), t = at - 0.5 - b, u = 1.0 - t;
    float2 w[4];
    w[0] = u * u * u / 6.0;
    w[1] = (4.0 + t * t * (3.0 * t - 6.0)) / 6.0;
    w[3] = t * t * t / 6.0;
    w[2] = 1.0 - w[0] - w[1] - w[3];
    float sum = 0.0;
    for (int y = 0; y < 4; y++) {
        for (int x = 0; x < 4; x++) sum += number(b + float2(float(x) - 1.0, float(y) - 1.0), cells) * w[x].x * w[y].y;
    }
    return sum;
}

float3 heat(float v) {
    float3 c = lerp(float3(0.07, 0.03, 0.10), float3(0.45, 0.04, 0.18), smoothstep(0.0, 0.35, v));
    c = lerp(c, float3(0.90, 0.22, 0.16), smoothstep(0.30, 0.60, v));
    c = lerp(c, float3(1.00, 0.72, 0.30), smoothstep(0.55, 0.82, v));
    return lerp(c, float3(1.00, 0.97, 0.88), smoothstep(0.80, 1.0, v));
}

float4 shade(Pixel p, Params u) {
    float2 at = p.uv * u.cells;
    float v = u.soft > 0.5 ? smooth_number(at, u.cells) : number(floor(at), u.cells);
    float3 c = heat(v);
    if (u.lines > 0.5 && u.soft > 0.5) {
        float h = v * u.lines;
        float off = abs(frac(h - 0.5) - 0.5) / max(length(float2(ddx(h), ddy(h))), 1e-5);
        c = lerp(c, v > 0.6 ? float3(0.2, 0.0, 0.08) : float3(1.0, 0.85, 0.8), 0.55 * saturate(0.5 + 0.6 * p.scale - off));
    }
    return float4(c, 1.0);
}
