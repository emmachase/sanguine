// Around an app's own shader, which `tools/shaders` puts in place of the lines with @. The app writes
//
//   struct Params { float speed; float4 tint; };
//   float4 shade(Pixel p, Params u) { .. }
//
// and returns a premultiplied color. Radii, borders, clips and dithering of the box it fills are done here.
// Bindings are the same as for the main shader, whose vertex shader it's used with. `f.numbers` is where the box's
// 4 entries of numbers begin. The opacity of the box is the alpha of its color.
#include "common.hlsl"

struct Pixel {
    float2 at;       // From the top left of the box, in pixels
    float2 size;     // Of the box, in pixels
    float2 uv;       // at / size
    float2 screen;   // In pixels of the window
    float scale;     // Pixels per point
};

//@ the app's file

Params params_at(uint at) {
    float4 d[4] = { data[at], data[at + 1], data[at + 2], data[at + 3] };
    Params u = (Params)0;
    //@ u.name = d[0].x; ..
    return u;
}

float4 ps(Varying v) : SV_Target {
    Quad q = quads[v.n];
    float2 at = v.at.xy + f.origin;
    Space s = space_of(q.xform, at);
    Pixel p;
    p.at = s.p - q.rect.xy;
    p.size = q.rect.zw;
    p.uv = p.at / max(p.size, 1e-4);
    p.screen = at;
    p.scale = f.px;
    float4 c = box(q, s, shade(p, params_at(f.numbers)) * unpack(q.color).a);
    if (q.clip != 0) c *= clip_cov(q.clip, at);
    return q.flags & NO_DITHER ? c : dithered(c, at);
}
