// One level of an image from the one above it, the port of shaders/mips.hlsl, averaged in linear light. The image is
// bound by itself, and `first` is the level above.
//   gamma.xy: size of that level   gamma.zw: that size / the size of this level
float4 smaller(float2 at, texture2d<float> from) {
    float2 lo = floor(at) * f->gamma.zw, hi = min(lo + f->gamma.zw, f->gamma.xy);
    float4 sum = float4(0.0);
    float all_of_it = 0.0;
    for (float y = floor(lo.y); y < hi.y - 1e-3; y++) {
        for (float x = floor(lo.x); x < hi.x - 1e-3; x++) {
            float2 part = min(float2(x, y) + 1.0, hi) - max(float2(x, y), lo);
            float w = max(part.x, 0.0) * max(part.y, 0.0);
            float4 c = from.read(uint2(uint(x), uint(y)), f->first);
            sum += float4(to_linear(c.rgb / max(c.a, 1e-5)) * c.a, c.a) * w;
            all_of_it += w;
        }
    }
    sum /= max(all_of_it, 1e-5);
    return float4(to_srgb(sum.rgb / max(sum.a, 1e-5)) * sum.a, sum.a);
}
};

struct Pass { float4 at [[position]]; };

vertex Pass pass_vs(uint v [[vertex_id]]) {
    Pass o;
    o.at = float4(v == 1 ? 3.0 : -1.0, v == 2 ? -3.0 : 1.0, 0.0, 1.0);
    return o;
}

fragment float4 mips_ps(Pass v [[stage_in]], constant Frame& f [[buffer(0)]], texture2d<float> from [[texture(0)]]) {
    Shader s;
    s.f = &f;
    return s.smaller(v.at.xy, from);
}
