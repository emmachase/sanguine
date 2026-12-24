// A card that shines where the light falls. `light` goes from 0 to 1 over it, `lit` says how much there is.
struct Params { float2 light; float lit; float4 base; };

float dice(float2 cell) { return frac(sin(dot(cell, float2(127.1, 311.7))) * 43758.5453); }

float3 rainbow(float x) { return 0.5 + 0.5 * cos(6.2831853 * (x + float3(0.0, 0.33, 0.67))); }

float4 shade(Pixel p, Params u) {
    float2 at = p.at / p.scale;
    float2 away = p.uv - u.light;
    away.x *= p.size.x / p.size.y;
    float spot = exp(-3.0 * dot(away, away));

    // Bands that wander with the light, bent a little so that it looks pressed
    float bend = 0.05 * sin(at.y * 0.09 + 2.0 * sin(at.x * 0.03));
    float along = dot(p.uv, float2(0.8, 0.6)) + bend + dot(u.light, float2(0.9, 0.7));
    float3 band = rainbow(along * 1.6);
    float stripe = 0.5 + 0.5 * sin((at.x + at.y) * 1.3);

    // Grains that face one way each
    float2 cell = floor(at / 3.0), in_cell = frac(at / 3.0) - 0.5;
    float faces = dice(cell);
    float glint = pow(saturate(cos(6.2831853 * (faces + u.light.x + 0.6 * u.light.y))), 24.0) * step(0.8, dice(cell + 17.0));
    glint *= saturate(1.5 - 3.0 * length(in_cell));

    float3 c = u.base.rgb * (0.75 + 0.35 * (1.0 - p.uv.y));
    c += band * u.lit * (0.10 + 0.34 * spot) * (0.8 + 0.2 * stripe);
    c += u.lit * (0.18 * spot + glint * (0.25 + 0.75 * spot));
    return float4(saturate(c), 1.0);
}
