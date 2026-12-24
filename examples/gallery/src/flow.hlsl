// Slow warm currents, drawn on the graphics card.
struct Params { float time; float4 dark; float4 bright; };

float wave(float2 p, float t) {
    float v = 0.0;
    float a = 0.5;
    for (int i = 0; i < 5; i++) {
        p = float2(p.x * 1.6 - p.y * 1.2, p.x * 1.2 + p.y * 1.6) + float2(t * 0.35, -t * 0.2);
        v += a * sin(p.x + sin(p.y + t));
        a *= 0.55;
    }
    return v;
}

float4 shade(Pixel p, Params u) {
    float2 at = p.at / p.scale / 90.0;
    float v = wave(at + wave(at * 0.7, u.time), u.time * 0.8);
    float glow = pow(saturate(0.5 + 0.5 * v), 2.5);
    return lerp(u.dark, u.bright, glow);
}
