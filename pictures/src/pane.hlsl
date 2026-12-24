// Bars of the values given with the box, over what's behind it, for trying all that a custom shader can read. It has more
// numbers than fit into the 4 entries of most shaders.
struct Params {
    float4 a, b, c, d;
    Color last;
    float mirror;    // 1 to show what's behind the other way round
    float push;      // How far below it's taken from, in pixels
    float bars;      // How much of the bars is seen
};

float4 shade(Pixel p, Params u) {
    float x = lerp(p.at.x, p.size.x - p.at.x, u.mirror);
    float4 under = behind(p, float2(x, p.at.y + u.push));
    uint i = uint(p.uv.x * float(value_count()));
    float4 color = u.a;
    if (i % 5 == 1) color = u.b;
    if (i % 5 == 2) color = u.c;
    if (i % 5 == 3) color = u.d;
    if (i % 5 == 4) color = u.last;
    // The one after the last is 0
    float high = min(value(i), 1.0 - value(i + value_count()));
    return lerp(under, float4(color.rgb * color.a, color.a), u.bars * (p.uv.y > 1.0 - high ? 1.0 : 0.0));
}
