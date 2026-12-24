// Rings that move outward, the same text as d3d12/pictures/src/rings.hlsl.
struct Params {
    float4 inner;
    float4 outer;
    float2 middle;
    float width;
    float time;
};

float4 shade(Pixel p, Params u) {
    float t = 0.5 + 0.5 * sin((length(p.at - u.middle) / u.width - u.time) * 6.2831853);
    float4 c = lerp(u.inner, u.outer, t);
    return float4(c.rgb * c.a, c.a);
}
