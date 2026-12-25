// A window with everything Windows draws around it, for the overlay of d3d12/src/overlay.blood: the shadow, the content cut
// to the window's shape, the title bar and the line along the edge.
//   f.origin: the frame's corner in the target    f.first: slot of the content    f.numbers: slot of the shadow's tile
//   f.px: 0 leaves out the shadow and every pixel it would show through
//   f.gamma: size of the frame, slot of the title bar's picture, width of the text in it
// data, which stays the same for a whole drag:
//   0 from the frame to the content on each side    1 the line's color, premultiplied    2 how far the shadow reaches
//   3 side of the tile, of the square in it, of the shadow's corners, of the corners below
//   4 where icon, its end and text begin from the left, and how far the buttons reach in from the right
//   5 has a title bar, has weights for the top corners
//   6.. weights of a corner, two entries for each pixel: how much of the line and of the content shows, and what's left
#include "common.hlsl"

static const uint CORNERS = 6;

// Where a point of the window is in the tile: as it is in the corners, stretched between them
float along(float p, float len, float margin) {
    float inner = data[3].y, k = min(data[3].z, min(floor(len / 2), floor(inner / 2)));
    if (p < k) return p + margin;
    if (p >= len - k) return margin + inner + p - len;
    return margin + k + (p - k + 0.5) * (inner - 2 * k) / (len - 2 * k) - 0.5;
}

float shadow(float2 p, float2 size) {
    float side = data[3].x;
    float2 at = float2(along(p.x, size.x, data[2].x), along(p.y, size.y, data[2].y));
    if (any(at < 0) || any(at > side - 1)) return 0;
    int2 lo = int2(at), hi = min(lo + 1, int(side) - 1);
    float2 t = at - lo;
    Texture2D<float4> tile = textures[f.numbers];
    return lerp(lerp(tile.Load(int3(lo, 0)).r, tile.Load(int3(hi.x, lo.y, 0)).r, t.x),
        lerp(tile.Load(int3(lo.x, hi.y, 0)).r, tile.Load(int3(hi, 0)).r, t.x), t.y);
}

// The picture is a column with the bar's own color, the icon, the buttons and the text
float3 title_bar(int2 p, int2 size) {
    Texture2D<float4> bar = textures[(uint)f.gamma.z];
    int icon = (int)data[4].x, icon_end = (int)data[4].y, text = (int)data[4].z, buttons = (int)data[4].w;
    float3 c = bar.Load(int3(0, p.y, 0)).rgb;
    int from = 1 + icon_end - icon;
    float4 over = 0;
    if (size.x - p.x <= buttons) over = bar.Load(int3(from + buttons - (size.x - p.x), p.y, 0));
    else if (p.x >= text && p.x < text + (int)f.gamma.w) over = bar.Load(int3(from + buttons + p.x - text, p.y, 0));
    if (over.a > 0) c = over.rgb;
    if (p.x >= icon && p.x < icon_end) {
        over = bar.Load(int3(1 + p.x - icon, p.y, 0));
        if (over.a > 0) c = over.rgb;
    }
    return c;
}

float4 ps(float4 at : SV_Position) : SV_Target {
    int2 p = int2(at.xy) - int2(f.origin), size = int2(f.gamma.xy);
    if (any(p < 0) || any(p >= size)) return float4(0, 0, 0, f.px * shadow(p, size));
    int k = (int)data[3].w;
    int2 c = min(p, size - 1 - p), inside = p - int2(data[0].xy);
    bool bar = data[5].x > 0 && p.y < (int)data[0].y;
    float2 w = float2(0, 1);
    float4 rest = 0;
    if (any(c < k)) {
        uint i = CORNERS + 2 * (min(c.y, k - 1) * k + min(c.x, k - 1));
        if (data[5].y > 0 && p.y < size.y - 1 - p.y) i += 2 * k * k;
        w = data[i].xy;
        rest = data[i + 1];
    }
    float3 under = 0;
    if (bar) under = title_bar(p, size);
    else if (all(inside >= 0) && all(inside < size - int2(data[0].xy) - int2(data[0].zw))) {
        under = textures[f.first].Load(int3(inside, 0)).rgb;
    }
    float a = saturate(data[1].a * w.x + w.y + rest.a);
    if (f.px == 0 && a < 0.999) return 0;
    float3 color = saturate(data[1].rgb * w.x + under * w.y + rest.rgb);
    return float4(color, a + f.px * shadow(p, size) * (1 - a));
}
