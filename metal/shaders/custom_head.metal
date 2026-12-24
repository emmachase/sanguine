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
};

