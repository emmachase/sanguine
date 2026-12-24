// A round glass that enlarges what's under it and bends it at the rim, where the colors come apart a little.
struct Params { float2 middle; float radius; float zoom; };   // In points

float4 shade(Pixel p, Params u) {
    float2 middle = u.middle * p.scale, away = p.at - middle;
    float d = length(away), r = u.radius * p.scale;
    float inside = saturate(r - d + 0.5);
    if (inside <= 0.0) return float4(0.0, 0.0, 0.0, 0.0);
    float t = saturate(d / r);
    // Even in the middle, and back to where it is at the rim
    float2 from = away * lerp(1.0 / u.zoom, 1.0, t * t * t * t);
    float2 apart = away / max(d, 1.0) * 3.0 * p.scale * t * t * t * t * t * t;
    float3 c = float3(behind(p, middle + from - apart).r, behind(p, middle + from).g, behind(p, middle + from + apart).b);
    // Light from the top left, a shade at the bottom, and a thin rim
    float2 to = away / r;
    float edge = smoothstep(0.75, 1.0, t);
    c = lerp(c, float3(1.0, 1.0, 1.0), 0.45 * edge * saturate(-(to.x + to.y) * 0.7));
    c *= 1.0 - 0.35 * edge * saturate((to.x + to.y) * 0.7);
    c = lerp(c, float3(1.0, 1.0, 1.0), 0.35 * saturate(1.5 - abs(r - p.scale - d) / p.scale));
    return float4(c, 1.0) * inside;
}
