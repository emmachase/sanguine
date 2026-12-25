// What every shader of spectrin shares: the records of core/src/scene.blood, where they are bound, and the formulas.
// Formulas and their errors: docs/research/rendering.md, section 2.
//
// Bindings
//
// | What                         | D3D12                             | Vulkan                                        |
// |------------------------------|-----------------------------------|-----------------------------------------------|
// | Constants, 64 bytes          | root parameter 0, b0              | push constants at offset 0, vertex + fragment |
// | Scene.quads                  | root parameter 1, SRV t0          | set 0, binding 0, storage buffer              |
// | Scene.data                   | root parameter 2, SRV t1          | set 0, binding 1, storage buffer              |
// | Scene.clips                  | root parameter 3, SRV t2          | set 0, binding 2, storage buffer              |
// | Scene.xforms                 | root parameter 4, SRV t3          | set 0, binding 3, storage buffer              |
// | Samplers, linear with mips:  | static samplers s0, s1, s2        | set 0, bindings 4, 5, 6, samplers             |
// | clamp, repeat, mirror        |                                   |                                               |
// | All textures                 | root parameter 5, table, t0 space1| set 1, binding 0, unbounded sampled images    |
//
// - The buffers have the layout of the records (std430), the texture table needs `runtimeDescriptorArray`,
//   `shaderSampledImageArrayNonUniformIndexing` and `descriptorBindingPartiallyBound`.
// - Slots of the table: 0 nothing (transparent), GRAY_PAGES + page the glyph atlas, COLOR_PAGES + page the one with
//   colors, OWN to IMAGES the renderer's layers, IMAGES + ImageId the pictures. All of them have to be described, at
//   least as nothing.
// - `SV_InstanceID` includes the first instance in Vulkan and not in D3D12. So always draw with first instance 0 and
//   put the first quad into `f.first`.
// - Vertex shaders are compiled with -fvk-invert-y, so both use the same constants and an ordinary viewport.
// - Draw 4 vertices as a triangle strip per quad. Blend ONE, INV_SRC_ALPHA for color and alpha, into a format that is
//   not _SRGB. Colors come out premultiplied.

#ifdef __spirv__
#define BIND(b, s) [[vk::binding(b, s)]]
#define PUSH [[vk::push_constant]]
#else
#define BIND(b, s)
#define PUSH
#endif

#define ROOT "RootConstants(num32BitConstants=16, b0), SRV(t0), SRV(t1), SRV(t2), SRV(t3), " \
    "DescriptorTable(SRV(t0, space=1, numDescriptors=unbounded, flags=DESCRIPTORS_VOLATILE)), " \
    "StaticSampler(s0, filter=FILTER_MIN_MAG_MIP_LINEAR, addressU=TEXTURE_ADDRESS_CLAMP, " \
    "addressV=TEXTURE_ADDRESS_CLAMP, addressW=TEXTURE_ADDRESS_CLAMP), " \
    "StaticSampler(s1, filter=FILTER_MIN_MAG_MIP_LINEAR), " \
    "StaticSampler(s2, filter=FILTER_MIN_MAG_MIP_LINEAR, addressU=TEXTURE_ADDRESS_MIRROR, " \
    "addressV=TEXTURE_ADDRESS_MIRROR, addressW=TEXTURE_ADDRESS_MIRROR)"

static const uint GRAY_PAGES = 1, COLOR_PAGES = 65, OWN = 129, IMAGES = 1024;
static const float ATLAS = 2048;

static const uint BOX = 0, SHADOW = 1, INNER_SHADOW = 2, IMAGE = 3, GLYPH = 4, COLOR_GLYPH = 5, SEGMENT = 6, ARC = 7,
    PATH = 8, LAYERS = 9;
// The kinds of layers, and the round for the shape itself
static const uint FILL = 0, CAST = 1, CAST_INSIDE = 2, BORDER = 3, FORM = 4;
// Quad.flags. SCREEN is for the renderer: an Image whose texture lies on the screen, see screen_fill.
static const uint NO_DITHER = 1, ONLY_ALPHA = 8, SCREEN = 0x80000000;
// Clip.kind, and what's shown beyond the edge of an image, bits 1 and 2 of Quad.flags
static const uint CLIP_BOX = 0, CLIP_FADE = 1, CLIP_MASK = 2, CLIP_SDF = 3;
static const uint CLEAR = 0, CLAMP = 1, REPEAT = 2, MIRROR = 3;

struct Quad { float4 rect; uint color, shape, clip, xform, a, b, c, flags; };
struct Clip { float4 rect, radii; uint parent, xform, kind, data; };
struct Affine { float4 m; float2 t, pad; float4 inv; };

struct Frame {
    float2 origin;     // Pixel of the scene at the top left of the target
    float2 scale;      // 2 / size of the target, y negative
    uint first;        // The first quad of this draw
    uint numbers;      // Custom shaders: index of their numbers in `data`
    float px;          // Pixels per point
    float contrast;    // Of text
    float4 gamma;      // Of text, the four numbers of DirectWrite's correction
    float4 pad;
};

PUSH ConstantBuffer<Frame> f : register(b0);
BIND(0, 0) StructuredBuffer<Quad> quads : register(t0);
BIND(1, 0) StructuredBuffer<float4> data : register(t1);
BIND(2, 0) StructuredBuffer<Clip> clips : register(t2);
BIND(3, 0) StructuredBuffer<Affine> xforms : register(t3);
BIND(4, 0) SamplerState smooth_clamp : register(s0);
BIND(5, 0) SamplerState smooth_repeat : register(s1);
BIND(6, 0) SamplerState smooth_mirror : register(s2);
BIND(0, 1) Texture2D<float4> textures[] : register(t0, space1);

struct Varying {
    float4 at : SV_Position;
    nointerpolation uint n : N;
};

float4 unpack(uint c) { return float4(c & 255, (c >> 8) & 255, (c >> 16) & 255, c >> 24) / 255; }
float4 premul(float4 c) { return float4(c.rgb * c.a, c.a); }

// ---- Where a pixel is in the space of a shape ----

struct Space {
    float2 p;          // The middle of the pixel
    float2 unit;       // How much p.x and p.y change over one pixel
    float lo, hi;      // The least and the most a distance changes over one pixel, the same without uneven scaling
};

Space space_of(uint xform, float2 at) {
    Space s;
    s.p = at; s.unit = 1; s.lo = 1; s.hi = 1;
    if (xform != 0) {
        Affine x = xforms[xform];
        float2 d = at - x.t;
        s.p = x.inv.xy * d.x + x.inv.zw * d.y;
        s.unit = float2(length(x.inv.xz), length(x.inv.yw));
        // Singular values of the inverse
        float e = 0.5 * dot(x.inv, x.inv), det = abs(x.inv.x * x.inv.w - x.inv.y * x.inv.z);
        float r = sqrt(max(e * e - det * det, 0));
        s.lo = sqrt(max(e - r, 1e-12)); s.hi = sqrt(max(e + r, 1e-12));
        if (s.hi - s.lo < 1e-3 * s.hi) s.lo = s.hi = sqrt(det);
    }
    return s;
}

// How much a distance changes over one pixel. The derivatives are only right away from corners, so they're kept
// between what the transform makes possible.
float per_pixel(Space s, float d) {
    if (s.lo == s.hi) return s.hi;
    return clamp(length(float2(ddx(d), ddy(d))), s.lo, s.hi);
}

float cov(Space s, float d) { return saturate(0.5 - d / per_pixel(s, d)); }

// Exact for rectangles that aren't turned, also below one pixel
float rect_cov(Space s, float2 lo, float2 hi) {
    float2 p = s.p / s.unit;
    float2 c = saturate(min(p + 0.5, hi / s.unit) - max(p - 0.5, lo / s.unit));
    return c.x * c.y;
}

// ---- Rounded boxes ----

// The corner a pixel is in. q is its place from the corner of the box, outside is positive
struct Corner { float r; float2 q; float2 side; };

Corner corner_of(float2 p, float2 h, float4 radii) {
    Corner c;
    uint i = p.x < 0 ? (p.y < 0 ? 0 : 3) : (p.y < 0 ? 1 : 2);
    // A radius over half the box reaches into other quadrants
    if (any(radii > min(h.x, h.y))) {
        [loop] for (uint k = 0; k < 4; k++) {
            float2 sp = float2(k == 1 || k == 2 ? 1 : -1, k >= 2 ? 1 : -1);
            if (all(sp * p - h + radii[k] > 0)) i = k;
        }
    }
    c.side = float2(i == 1 || i == 2 ? 1 : -1, i >= 2 ? 1 : -1);
    c.r = radii[i];
    c.q = c.side * p - h;
    return c;
}

// Radii that don't fit are made smaller together, as CSS does
float4 fit_radii(float4 r, float2 size) {
    float4 sums = float4(r.x + r.y, r.w + r.z, r.x + r.w, r.y + r.z);
    float4 k = size.xxyy / max(sums, 1e-6);
    return r * min(1, min(min(k.x, k.y), min(k.z, k.w)));
}

// The distance to an ellipse, two rounds of Newton's method without trigonometry
float sd_ellipse(float2 p, float2 ab) {
    p = abs(p); ab = max(ab, 1e-3);
    float2 t = 0.70710678;
    float k = ab.x * ab.x - ab.y * ab.y;
    [unroll] for (int i = 0; i < 2; i++) {
        float2 e = float2(k, -k) * t * t * t / ab, r = ab * t - e, q = p - e;
        t = saturate((q * (length(r) / max(length(q), 1e-6)) + e) / ab);
        t /= max(length(t), 1e-6);
    }
    return length(p - ab * t) * sign(dot(p / ab, p / ab) - 1);
}

// About the distance to |x/a|^n + |y/b|^n = 1 for x, y > 0
float sd_super(float2 q, float2 ab, float n) {
    q = max(q / ab, 1e-5);
    float N = pow(pow(q.x, n) + pow(q.y, n), 1 / n);
    return (N - 1) / length(float2(pow(q.x / N, n - 1), pow(q.y / N, n - 1)) / ab);
}

// Smoothing makes a corner begin earlier, with the exponent that keeps the point in its middle
void smooth_corner(inout float r, float2 h, float smoothing, out float n) {
    float R = min(r * (1 + smoothing), min(h.x, h.y));
    n = 0.6931472 / -log(1 - 0.29289322 / max(R / max(r, 1e-4), 1));
    r = R;
}

// How much of the pixel a rounded box covers
float round_cov(Space s, float4 box, float4 radii) {
    float2 h = box.zw * 0.5;
    float c = rect_cov(s, box.xy, box.xy + box.zw);
    if (c == 0 || !any(radii > 0)) return c;
    Corner k = corner_of(s.p - box.xy - h, h, fit_radii(radii, box.zw));
    float2 q = k.q + k.r;
    float d = max(max(k.q.x, k.q.y), length(max(q, 0)) - k.r);
    float round = cov(s, d);
    return k.r > 0 && all(q > 0) ? min(c, round) : c;
}

// ---- Colors ----

float3 to_linear(float3 c) { return select(c <= 0.04045, c / 12.92, pow(max((c + 0.055) / 1.055, 0), 2.4)); }
float3 to_srgb(float3 c) {
    return select(c <= 0.0031308, c * 12.92, 1.055 * pow(max(c, 1e-8), 1 / 2.4) - 0.055);
}

float3 to_oklab(float3 c) {
    c = to_linear(c);
    float3 l = float3(dot(c, float3(0.4122214708, 0.5363325363, 0.0514459929)),
        dot(c, float3(0.2119034982, 0.6806995451, 0.1073969566)),
        dot(c, float3(0.0883024619, 0.2817188376, 0.6299787005)));
    l = pow(max(l, 0), 1.0 / 3);
    return float3(dot(l, float3(0.2104542553, 0.7936177850, -0.0040720468)),
        dot(l, float3(1.9779984951, -2.4285922050, 0.4505937099)),
        dot(l, float3(0.0259040371, 0.7827717662, -0.8086757660)));
}

float3 from_oklab(float3 c) {
    float3 l = float3(c.x + 0.3963377774 * c.y + 0.2158037573 * c.z, c.x - 0.1055613458 * c.y - 0.0638541728 * c.z,
        c.x - 0.0894841775 * c.y - 1.2914855480 * c.z);
    l = l * l * l;
    return saturate(to_srgb(float3(dot(l, float3(4.0767416621, -3.3077115913, 0.2309699292)),
        dot(l, float3(-1.2684380046, 2.6097574011, -0.3413193965)),
        dot(l, float3(-0.0041960863, -0.7034186147, 1.7076147010)))));
}

static const float TAU = 6.2831853;

float place_in(uint stops, uint i) { return data[stops + (i >> 2)][i & 3]; }

// The color of a gradient at s.p, premultiplied
float4 gradient(uint g, Space s) {
    float4 head = data[g], axis = data[g + 1];
    uint n = clamp((uint)head.y, 1, 8), colors = g + 2, stops = colors + n;
    if (head.x > 3.5) {
        // A color in each corner
        float2 m = saturate((s.p - axis.xy) / max(axis.zw, 1e-4));
        float4 top = lerp(premul(data[colors]), premul(data[colors + 1]), m.x);
        return lerp(top, lerp(premul(data[colors + 2]), premul(data[colors + 3]), m.x), m.y);
    }
    float t;
    if (head.x < 1.5) {
        float2 along = axis.zw - axis.xy;
        t = dot(s.p - axis.xy, along) / max(dot(along, along), 1e-6);
    } else if (head.x < 2.5) {
        t = length((s.p - axis.xy) / max(axis.zw, 1e-4));
    } else {
        float2 d = s.p - axis.xy;
        t = frac(atan2(d.y, d.x) / TAU - axis.z);
        // The seam from the last color back to the first is a pixel wide
        float w = s.hi / max(TAU * length(d), s.hi);
        float back = saturate((t - 1) / w + 1);
        if (back > 0.5 || t < 0.5 * w) {
            float k = back > 0.5 ? back - 0.5 : t / w + 0.5;
            return lerp(premul(data[colors + n - 1]), premul(data[colors]), k);
        }
    }
    uint i = 0;
    [loop] for (uint k = 1; k + 1 < n; k++) if (t >= place_in(stops, k)) i = k;
    float t0 = place_in(stops, i), t1 = place_in(stops, min(i + 1, n - 1));
    float4 a = data[colors + i], b = data[colors + min(i + 1, n - 1)];
    float m = saturate((t - t0) / max(t1 - t0, 1e-5));
    if (head.z != 0) {
        // Mixed premultiplied too, so that a transparent stop doesn't show its color
        float alpha = lerp(a.a, b.a, m);
        float3 lab = lerp(to_oklab(a.rgb) * a.a, to_oklab(b.rgb) * b.a, m) / max(alpha, 1e-5);
        return float4(from_oklab(lab) * alpha, alpha);
    }
    return lerp(premul(a), premul(b), m);
}

float dither(float2 at) { return frac(52.9829189 * frac(dot(at, float2(0.06711056, 0.00583715)))) - 0.5; }

float4 dithered(float4 c, float2 at) {
    c.rgb = clamp(c.rgb + dither(at) / 255, 0, c.a);
    return c;
}

// ---- Shapes from operations ----

float sd_op(uint shape, float2 p, float4 a, float4 b) {
    if (shape == 0) return length(p - a.xy) - a.z;
    if (shape == 1) {
        Corner k = corner_of(p - a.xy, a.zw, b);
        float2 q = k.q + k.r;
        return min(max(q.x, q.y), 0) + length(max(q, 0)) - k.r;
    }
    if (shape == 2) {
        float2 pa = p - a.xy, ba = a.zw - a.xy;
        return length(pa - ba * saturate(dot(pa, ba) / max(dot(ba, ba), 1e-6))) - b.x;
    }
    if (shape == 3) return sd_ellipse(p - a.xy, a.zw);
    if (shape == 6) {
        // Turned so that its middle is to the right, then mirrored. Beyond its end only the round end counts.
        float2 d = p - a.xy;
        d = float2(dot(d, b.xy), abs(b.x * d.y - b.y * d.x));
        bool beyond = b.z * d.y > b.w * d.x;
        return (beyond ? length(d - a.z * b.zw) : abs(length(d) - a.z)) - a.w;
    }
    if (shape == 4) {
        // Folded into half a point, then the distance to the edge from its tip to the notch beside it
        float2 d = p - a.xy;
        float half_point = 0.5 * TAU / max(b.x, 2);
        float t = atan2(d.x, -d.y) - b.y * TAU;
        t = abs(t - 2 * half_point * round(t / (2 * half_point)));
        float2 q = length(d) * float2(cos(t), sin(t));
        float2 tip = float2(a.z, 0), notch = a.w * float2(cos(half_point), sin(half_point)), e = notch - tip;
        float2 w = q - tip;
        float2 off = w - e * saturate(dot(w, e) / max(dot(e, e), 1e-6));
        return length(off) * (e.x * w.y - e.y * w.x > 0 ? -1 : 1);
    }
    float2 p0 = a.xy, p1 = a.zw, p2 = b.xy;
    float2 e0 = p1 - p0, e1 = p2 - p1, e2 = p0 - p2, v0 = p - p0, v1 = p - p1, v2 = p - p2;
    float2 q0 = v0 - e0 * saturate(dot(v0, e0) / max(dot(e0, e0), 1e-6));
    float2 q1 = v1 - e1 * saturate(dot(v1, e1) / max(dot(e1, e1), 1e-6));
    float2 q2 = v2 - e2 * saturate(dot(v2, e2) / max(dot(e2, e2), 1e-6));
    float turn = sign(e0.x * e2.y - e0.y * e2.x);
    float2 d = min(min(float2(dot(q0, q0), turn * (v0.x * e0.y - v0.y * e0.x)),
        float2(dot(q1, q1), turn * (v1.x * e1.y - v1.y * e1.x))),
        float2(dot(q2, q2), turn * (v2.x * e2.y - v2.y * e2.x)));
    return -sqrt(d.x) * sign(d.y);
}

float smooth_min(float a, float b, float k) {
    if (k <= 0) return min(a, b);
    float h = max(k - abs(a - b), 0) / k;
    return min(a, b) - h * h * k * 0.25;
}

// All of them, one after the other
float sd_ops(uint first, uint count, float2 p) {
    float d = 1e6;
    [loop] for (uint i = 0; i < min(count, 64); i++) {
        float4 head = data[first + 3 * i];
        float e = sd_op((uint)head.x, p, data[first + 3 * i + 1], data[first + 3 * i + 2]) - head.w;
        uint how = (uint)head.y;
        if (how == 0) d = smooth_min(d, e, head.z);
        else if (how == 1) d = -smooth_min(-d, e, head.z);
        else if (how == 2) d = -smooth_min(-d, -e, head.z);
        else d = max(min(d, e), -max(d, e));
    }
    return d;
}

// Whether any of them melts or cuts softly
bool melts(uint first, uint count) {
    [loop] for (uint i = 1; i < min(count, 64); i++) if (data[first + 3 * i].z > 0) return true;
    return false;
}

// What the operations are at `p`, and how much that changes over one pixel, for the edges where they're 0 and -`off`.
// Where shapes melt they change less than the way to the edge does, so the edge would be soft. There it's measured across
// the pixel. In the middle of a neck that's the difference between its sides and its ends.
float2 ops_at(Space s, uint first, uint count, float2 p, float off) {
    float h = 0.5 * s.hi, d = 0, low = 1e6, high = -1e6, change = 1;
    float2 slope = 0;
    // One loop, so that the shapes are in the compiled shader only once
    [loop] for (uint i = 0; i < 5; i++) {
        float2 to = i == 0 ? float2(0, 0) : i < 3 ? float2(h, 0) : float2(0, h);
        float way = (i & 1) != 0 ? 1 : -1;
        float e = sd_ops(first, count, p + to * way);
        if (i == 0) {
            d = e;
            if (min(abs(d), abs(d + off)) >= h || !melts(first, count)) break;
            continue;
        }
        if (i < 3) slope.x += e * way; else slope.y += e * way;
        low = min(low, e);
        high = max(high, e);
        if (i == 4) change = clamp(max(length(slope), high - low) / s.hi, 0.001, 1);
    }
    return float2(d, per_pixel(s, d) * change);
}

float ops_cov(float2 at, float off) { return saturate(0.5 - (at.x + off) / at.y); }

// ---- Clips ----

// How much of a pixel is left, from 0 to 1, after up to 4 clips behind each other
float clip_cov(uint n, float2 at) {
    float c = 1;
    [loop] for (uint i = 0; i < 4 && n != 0 && c > 0; i++) {
        Clip k = clips[n];
        Space s = space_of(k.xform, at);
        if (k.kind == CLIP_BOX) c *= round_cov(s, k.rect, k.radii);
        else if (k.kind == CLIP_FADE) {
            float4 in_by = float4(s.p - k.rect.xy, k.rect.xy + k.rect.zw - s.p);
            float4 left = select(k.radii > 0, saturate(in_by / max(k.radii, 1e-4)), 1);
            c *= left.x * left.y * left.z * left.w * rect_cov(s, k.rect.xy, k.rect.xy + k.rect.zw);
        }
        else if (k.kind == CLIP_MASK) c *= gradient(k.data, s).a;
        else c *= ops_cov(ops_at(s, k.data, (uint)k.radii.x, s.p, k.radii.y), k.radii.y);
        n = k.parent;
    }
    return c;
}

// ---- Images ----

// Picture `id`, premultiplied. `lod` 0 is its full size. Sharper by half a level than the strict one, like browsers.
float4 image(uint id, float2 uv, float lod) {
    return textures[NonUniformResourceIndex(IMAGES + id)].SampleLevel(smooth_clamp, uv, max(lod - 0.5, 0));
}

float4 image_fill(Quad q, Space s) {
    float4 part = q.c != 0 ? data[q.c] : float4(0, 0, 1, 1);
    uint beyond = (q.flags >> 1) & 3, slot = NonUniformResourceIndex(IMAGES + q.b);
    float2 size;
    textures[slot].GetDimensions(size.x, size.y);
    float2 per = part.zw / max(q.rect.zw, 1e-4), uv = part.xy + (s.p - q.rect.xy) * per;
    // How much of the image one pixel is
    float2 step = abs(per) * s.unit, texels = step * size;
    float lod = max(log2(max(max(texels.x, texels.y), 1e-4)) - 0.5, 0);
    float4 c;
    if (beyond == REPEAT) c = textures[slot].SampleLevel(smooth_repeat, uv, lod);
    else if (beyond == MIRROR) c = textures[slot].SampleLevel(smooth_mirror, uv, lod);
    else {
        // Of a part inside the image the neighbors stay out
        float2 a = min(part.xy, part.xy + part.zw), b = max(part.xy, part.xy + part.zw), h = 0.5 / size;
        float2 lo = select(a > 0, min(a + h, 0.5 * (a + b)), 0), hi = select(b < 1, max(b - h, 0.5 * (a + b)), 1);
        c = textures[slot].SampleLevel(smooth_clamp, clamp(uv, lo, hi), lod);
        if (beyond == CLEAR && (any(a < 0) || any(b > 1))) {
            float2 inside = saturate(min(uv, 1 - uv) / max(step, 1e-6) + 0.5);
            c *= inside.x * inside.y;
        }
    }
    return q.flags & ONLY_ALPHA ? c.a : c;
}

// A layer or a blurred backdrop, where b is a slot. data[c]: scale and offset from pixels of the scene to 0..1, [c+1] the least and most of it
float4 screen_fill(Quad q, float2 at) {
    float4 to = data[q.c], within = data[q.c + 1];
    at = clamp(at * to.xy + to.zw, within.xy, within.zw);
    return textures[NonUniformResourceIndex(q.b)].SampleLevel(smooth_clamp, at, 0);
}

// ---- Boxes ----

// How much of the pixel a box covers, and how much of it is inside of the border: widths on the left, top, right, bottom
float2 box_cov(Space s, float4 rect, float4 radii, float4 border, float smoothing) {
    float2 h = rect.zw * 0.5, lo = rect.xy, hi = lo + rect.zw;
    float outer = rect_cov(s, lo, hi);
    float inner = rect_cov(s, lo + border.xy, hi - border.zw);
    if (any(border.xy + border.zw >= rect.zw)) inner = 0;

    if (any(radii > 0)) {
        Corner k = corner_of(s.p - lo - h, h, fit_radii(radii, rect.zw));
        float n = 2;
        if (smoothing > 0) smooth_corner(k.r, h, smoothing, n);
        float2 b = float2(k.side.x < 0 ? border.x : border.z, k.side.y < 0 ? border.y : border.w);
        float2 c = k.q + k.r, ri = k.r - b;
        float d_out = n > 2.001 ? sd_super(c, k.r, n) : length(c) - k.r;
        float d_in = d_out + b.x;
        if (b.x != b.y) d_in = n > 2.001 ? sd_super(c, max(ri, 1e-3), n) : sd_ellipse(c, ri);
        float c_out = cov(s, d_out), c_in = cov(s, d_in);
        if (k.r > 0 && all(c > 0)) {
            outer = min(outer, c_out);
            if (all(ri > 0)) inner = min(inner, c_in);
        }
    }
    return float2(outer, min(inner, outer));
}

// A box with everything in its ext, filled with `fill`
float4 box(Quad q, Space s, float4 fill) {
    if (q.a == 0) return fill * rect_cov(s, q.rect.xy, q.rect.xy + q.rect.zw);
    float2 c = box_cov(s, q.rect, data[q.a], data[q.a + 1], data[q.a + 3].x);
    float4 line_color = premul(data[q.a + 2]);
    // The border lies on the fill, so a transparent one shows it
    return fill * c.y + (line_color + fill * (1 - line_color.a)) * (c.x - c.y);
}

// ---- Shadows ----

float erf7(float x) {
    x = clamp(x, -10, 10) * 1.1283791671;
    float y = x * x;
    x += (0.24295 + (0.03395 + 0.0104 * y) * y) * (x * y);
    return x / sqrt(1 + x * x);
}
float2 normal_cdf(float2 v, float k) { return 0.5 + 0.5 * float2(erf7(v.x * k), erf7(v.y * k)); }

// What the cut-off corner takes from the shadow of a sharp box, by Gauss-Legendre quadrature with 4 or 8 points
float corner_cut(float2 q, float r, float s, float k) {
    static const float X4[2] = { 0.33998104, 0.86113631 }, W4[2] = { 0.65214515, 0.34785485 };
    static const float X8[4] = { 0.18343464, 0.52553241, 0.79666648, 0.96028986 },
        W8[4] = { 0.36268378, 0.31370665, 0.22238103, 0.10122854 };
    bool fine = r > 2.5 * s;
    int pairs = fine ? 4 : 2;
    float2 t = asin(saturate((q.y + float2(-3, 3) * s + r) / r));
    float m = 0.5 * (t.x + t.y), d = 0.5 * (t.y - t.x), a = 0;
    [loop] for (int i = 0; i < pairs; i++) {
        float x = fine ? X8[i] : X4[i & 1], w = fine ? W8[i] : W4[i & 1];
        [loop] for (int j = -1; j <= 1; j += 2) {
            float sn, cs;
            sincos(m + d * x * j, sn, cs);
            float y = q.y + r - r * sn;
            float2 e = normal_cdf(float2(q.x + r - r * cs, q.x), k);
            a += w * cs * exp(-y * y * k * k) * (e.x - e.y);
        }
    }
    return a * d * r * 0.39894228 / s;
}

// A rounded box blurred by a Gaussian. Within 1.5 of 255 levels of the exact one.
float blurred_box(Space sp, float4 box, float4 radii, float s) {
    if (box.z <= 0 || box.w <= 0) return 0;
    if (s < 0.4 * sp.hi) return round_cov(sp, box, radii);
    float2 h = box.zw * 0.5, p = sp.p - box.xy - h;
    radii = fit_radii(radii, box.zw);
    float k = 0.70710678 / s;
    float2 ax = normal_cdf(float2(p.x + h.x, p.x - h.x), k), ay = normal_cdf(float2(p.y + h.y, p.y - h.y), k);
    float v = (ax.x - ax.y) * (ay.x - ay.y);
    [loop] for (int c = 0; c < 4; c++) {
        float r = radii[c];
        float2 q = float2(c == 1 || c == 2 ? 1 : -1, c >= 2 ? 1 : -1) * p - h;
        if (r > 0 && all(abs(q + 0.5 * r) < 0.5 * r + 3 * s)) v -= corner_cut(q, r, s, k);
    }
    return saturate(v);
}

float shadow(Quad q, Space s) {
    bool inner = q.shape == INNER_SHADOW;
    float4 keep = data[q.a + 3];
    float edge = keep.z > 0 && keep.w > 0 ? round_cov(s, keep, data[q.a + 4]) : 0;
    if (edge == (inner ? 0 : 1)) return 0;
    float v = blurred_box(s, data[q.a], data[q.a + 1], data[q.a + 2].x);
    return inner ? (1 - v) * edge : v * (1 - edge);
}

// ---- Text ----

float2 glyph_uv(Quad q, Space s) {
    float2 at = float2(q.a & 0xffff, q.a >> 16), size = float2(q.c & 0xffff, q.c >> 16);
    float2 t = at + (s.p - q.rect.xy) / max(q.rect.zw, 1e-4) * size;
    // Half a texel into the empty pixels around it, for soft edges while it's scaled
    return clamp(t, at - 0.5, at + size + 0.5) / ATLAS;
}

// Makes coverage look like DirectWrite's. From Windows Terminal's dwrite_helpers.hlsl, MIT License, Microsoft.
float text_cov(float a, float3 rgb) {
    float k = f.contrast * saturate(3 - 4 * dot(rgb, float3(0.30, 0.59, 0.11)));
    a = a * (k + 1) / (a * k + 1);
    float l = dot(rgb, float3(0.25, 0.5, 0.25));
    return saturate(a + a * (1 - a) * ((f.gamma.x * l + f.gamma.y) * a + (f.gamma.z * l + f.gamma.w)));
}

// ---- The corners of a quad ----

Varying corner(uint v, uint n) {
    Quad q = quads[n];
    float2 lo = q.rect.xy, hi = lo + q.rect.zw, side = float2(v & 1, v >> 1), at;
    if (q.xform == 0) {
        if (q.clip != 0) {
            Clip c = clips[q.clip];
            if (c.xform == 0 && c.kind <= CLIP_FADE) { lo = max(lo, c.rect.xy); hi = min(hi, c.rect.xy + c.rect.zw); }
        }
        // Every pixel it touches
        lo = floor(lo); hi = max(ceil(hi), lo);
        at = lerp(lo, hi, side);
    } else {
        Affine x = xforms[q.xform];
        float2 grow = float2(length(x.inv.xz), length(x.inv.yw));
        float2 p = lerp(lo - grow, hi + grow, side);
        at = x.m.xy * p.x + x.m.zw * p.y + x.t;
    }
    Varying o;
    o.at = float4((at - f.origin) * f.scale + float2(-1, 1), 0, 1);
    o.n = n;
    return o;
}
