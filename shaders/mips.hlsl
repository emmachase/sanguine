// One level of an image from the one above it, averaged in linear light. Any size: every texel counts by its area.
//   first: slot of a view of only the level above   gamma.xy: its size   gamma.zw: that size / the size of this level
#include "common.hlsl"

[RootSignature(ROOT)]
float4 vs(uint v : SV_VertexID) : SV_Position { return float4(v == 1 ? 3 : -1, v == 2 ? -3 : 1, 0, 1); }

float4 ps(float4 pos : SV_Position) : SV_Target {
    float2 lo = floor(pos.xy) * f.gamma.zw, hi = min(lo + f.gamma.zw, f.gamma.xy);
    float4 sum = 0;
    float all_of_it = 0;
    [loop] for (float y = floor(lo.y); y < hi.y - 1e-3; y++) {
        [loop] for (float x = floor(lo.x); x < hi.x - 1e-3; x++) {
            float2 part = min(float2(x, y) + 1, hi) - max(float2(x, y), lo);
            float w = max(part.x, 0) * max(part.y, 0);
            float4 c = textures[f.first].Load(int3(x, y, 0));
            sum += float4(to_linear(c.rgb / max(c.a, 1e-5)) * c.a, c.a) * w;
            all_of_it += w;
        }
    }
    sum /= max(all_of_it, 1e-5);
    return float4(to_srgb(sum.rgb / max(sum.a, 1e-5)) * sum.a, sum.a);
}
