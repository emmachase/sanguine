// Around an app's own shader, which `tools/shaders` puts in place of the lines with @. The app writes
//
//   struct Params { float speed; float4 tint; };
//   float4 shade(Pixel p, Params u) { .. }
//
// Inside, `value(i)` reads the list that's given with the box, `image(id, uv, lod)` a picture and `behind(p, at)` what's
// painted under it.
// It returns a premultiplied color. Radii, borders, clips and dithering of the box it fills are done here.
// Bindings are the same as for the main shader, whose vertex shader it's used with. `f.numbers` is where the box's
// numbers begin and `f.pad.w` how many entries they are. The list begins at `f.pad.x` with `f.pad.y` values. `f.pad.z` is
// where the copy of what's under the box is described, 0 without one: its slot, and where it is, as for screen_fill. The
// opacity of the box is the alpha of its color.
#include "common.hlsl"

struct Pixel {
    float2 at;       // From the top left of the box, in pixels
    float2 size;     // Of the box, in pixels
    float2 uv;       // at / size
    float2 screen;   // In pixels of the window
    float scale;     // Pixels per point
    float2 right;    // Where `at` goes on the window for one to the right, (1, 0) in a box that isn't turned
    float2 down;     // The same for one down
};

// Entry i of the numbers for `struct Params`, 0 for those that weren't given
float4 numbers(uint i) { return i < uint(f.pad.w) ? data[f.numbers + i] : (float4)0; }

// The list that was given with the box
uint value_count() { return uint(f.pad.y); }
float value(uint i) { return i < value_count() ? data[uint(f.pad.x) + i / 4][i % 4] : 0.0; }

// What's painted under the box, premultiplied, at a place counted like `p.at`. Needs `behind: true`, or it's nothing
float4 behind(Pixel p, float2 at) {
    uint of = uint(f.pad.z);
    if (of == 0) return (float4)0;
    float4 to = data[of + 1], within = data[of + 2];
    float2 on = p.screen + p.right * (at.x - p.at.x) + p.down * (at.y - p.at.y);
    return textures[NonUniformResourceIndex((uint)data[of].x)].SampleLevel(smooth_clamp, clamp(on * to.xy + to.zw, within.xy, within.zw), 0);
}

//@ the app's file

Params params() {
    Params u = (Params)0;
    //@ u.name = numbers(0).x; ..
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
    p.right = float2(1, 0);
    p.down = float2(0, 1);
    if (q.xform != 0) { p.right = xforms[q.xform].m.xy; p.down = xforms[q.xform].m.zw; }
    float4 c = box(q, s, shade(p, params()) * unpack(q.color).a);
    if (q.clip != 0) c *= clip_cov(q.clip, at);
    return q.flags & NO_DITHER ? c : dithered(c, at);
}
