// A bag that fills. `slosh` is how much it was moved, from 0 to 1.
struct Params { float time; float level; float slosh; float4 ink; float4 rim; };

float surface(float x, float t, float high) {
    return high * (0.6 * sin(x * 0.055 + t * 2.3) + 0.4 * sin(x * 0.12 - t * 1.7));
}

float bag(float2 at, float2 middle, float2 half_size, float r) {
    float2 q = abs(at - middle) - half_size + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

float bubbles(float2 at, float t) {
    float all = 0.0;
    for (int i = 0; i < 7; i++) {
        float n = float(i);
        float x = frac(sin(n * 12.9898) * 43758.5453);
        float y = 90.0 - frac(t * (0.10 + 0.08 * x) + x * 7.0) * 180.0;
        float2 to = at - float2((x - 0.5) * 100.0 + 3.0 * sin(t * 1.5 + n), y);
        all += saturate(2.0 + 2.0 * x - length(to));
    }
    return all;
}

float4 shade(Pixel p, Params u) {
    // In points from the middle
    float2 at = (p.at - 0.5 * p.size) / p.scale;
    float2 room = float2(64.0, 80.0);
    float shell = bag(at, float2(0.0, 4.0), room, 24.0);
    float neck = bag(at, float2(0.0, -82.0), float2(9.0, 14.0), 4.0);
    float outside = min(shell, neck);
    float inside = bag(at, float2(0.0, 4.0), room - 5.0, 19.0);

    float top = lerp(80.0, -72.0, u.level);
    float high = (2.0 + 12.0 * u.slosh) * saturate(u.level * 12.0) * saturate((1.0 - u.level) * 12.0);
    float front = at.y - top - surface(at.x, u.time, high);
    float back = at.y - top - surface(-at.x + 40.0, u.time * 0.8 + 2.0, high);
    float in_front = saturate(front * p.scale + 0.5), in_back = saturate(back * p.scale + 0.5);

    float3 ink = u.ink.rgb * lerp(1.15, 0.5, saturate(front / 150.0));
    ink += 0.22 * bubbles(at, u.time) * in_front;
    ink = lerp(ink, ink * 1.5 + 0.06, saturate(1.0 - abs(front) / 2.0));
    float4 c = float4(u.ink.rgb * 0.62, 1.0) * in_back * 0.8;
    c = lerp(c, float4(ink, 1.0), in_front);
    c *= saturate(0.5 - inside * p.scale);

    // The bag itself: a rim, a little of its own color, and light from the left
    float4 film = u.rim * (saturate(0.5 - outside * p.scale) * (0.12 + 0.88 * saturate(0.5 + (outside + 1.5) * p.scale)));
    c = film + c * (1.0 - film.a);
    float light = saturate(1.0 - max(bag(at, float2(-46.0, -6.0), float2(2.5, 46.0), 2.5), 0.0) / 5.0);
    return c + float4(1.0, 1.0, 1.0, 1.0) * 0.16 * light * saturate(0.5 - shell * p.scale) * (1.0 - 0.5 * c.a);
}
