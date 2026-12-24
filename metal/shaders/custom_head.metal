// Around an app's own shader, the port of shaders/custom.hlsl. The renderer puts the app's file between this and
// custom_tail.metal, and the lines that read its numbers in place of the one with @. The app writes
//
//   struct Params { float speed; float4 tint; };
//   float4 shade(Pixel p, Params u) { .. }
//
// and returns a premultiplied color. Both end up inside `struct Shader`, so `image(id, uv, lod)` is there as in HLSL, and
// `f` is a pointer. The names HLSL has for a few functions work too, so most shaders need no other version.
#define lerp mix
#define frac fract
#define ddx dfdx
#define ddy dfdy
typedef float4 Color;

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
float4 numbers(uint i) { return i < uint(f->pad.w) ? data[f->numbers + i] : float4(0.0); }

// The list that was given with the box
uint value_count() { return uint(f->pad.y); }
float value(uint i) { return i < value_count() ? data[uint(f->pad.x) + i / 4][i % 4] : 0.0; }

// What's painted under the box, premultiplied, at a place counted like `p.at`. Needs `behind: true`, or it's nothing
float4 behind(Pixel p, float2 at) {
    uint of = uint(f->pad.z);
    if (of == 0) return float4(0.0);
    float4 to = data[of + 1], within = data[of + 2];
    float2 on = p.screen + p.right * (at.x - p.at.x) + p.down * (at.y - p.at.y);
    return textures[uint(data[of].x)].t.sample(smooth_clamp, clamp(on * to.xy + to.zw, within.xy, within.zw), level(0.0));
}

