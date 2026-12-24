// The shader for everything ordinary. Bindings and formulas are in common.hlsl.
#include "common.hlsl"

[RootSignature(ROOT)]
Varying vs(uint v : SV_VertexID, uint i : SV_InstanceID) { return corner(v, f.first + i); }

// ---- Strokes ----

// Where a pixel is from the line through the middle of the joint b. The piece after it has what's at 0 or more, the
// piece before it the rest. Both get the same number from the same points, so no pixel is painted twice or not at all.
// Going straight back there's no middle, so both paint their round end and get `none`.
float beyond_joint(float2 p, float2 a, float2 b, float2 c, float none) {
    float2 m = normalize(b - a) + normalize(c - b);
    return dot(m, m) < 1e-4 ? none : dot(p - b, m);
}

float segment(Quad q, Space s) {
    float4 ends = data[q.a], around = data[q.a + 1], how = data[q.a + 2];
    float2 a = ends.xy, b = ends.zw, ab = b - a, pa = s.p - a;
    float len = length(ab);
    float2 dir = len > 1e-6 ? ab / len : float2(1, 0);
    bool first = all(around.xy == a), last = all(around.zw == b), flat = how.y < 0.5, square = how.y > 1.5;
    if (len > 1e-6) {
        if (!first && beyond_joint(s.p, around.xy, a, b, 0) < 0) return 0;
        if (!last && beyond_joint(s.p, a, b, around.zw, -1) >= 0) return 0;
    }
    float along = dot(pa, dir), across = abs(dir.x * pa.y - dir.y * pa.x);
    // Thinner than a pixel gets paler instead
    float w = max(how.x, 0.5 * s.hi), pale = how.x / w;
    float over = max(-along, along - len);
    float d = length(float2(max(over, 0), across)) - w;
    if ((first && along < 0.5 * len) || (last && along >= 0.5 * len)) {
        if (flat) d = max(across - w, over);
        if (square) d = max(across - w, over - how.x);
    }
    if (how.z > 0) {
        // How far outside the nearest dash
        float at = how.w + clamp(along, 0, len), period = 2 * how.z;
        float m = abs(frac((at + 0.5 * how.z) / period) - 0.5) * period - 0.5 * how.z;
        d = max(d, flat ? m : square ? m - how.x : length(float2(max(m, 0), across)) - w);
    }
    return cov(s, d) * pale;
}

float arc(Quad q, Space s) {
    float4 how = data[q.a];
    float caps = data[q.a + 1].x;
    float2 p = s.p - q.rect.xy - q.rect.zw * 0.5;
    float r = how.x, sweep = min(abs(how.w), 1), pale = 1, w = how.y;
    float middle = how.z + how.w * 0.5;
    float2 sc;
    sincos(middle * TAU, sc.x, sc.y);
    // Turned so that its middle points down, then mirrored
    p = float2(abs(p.y * sc.y - p.x * sc.x), p.x * sc.y + p.y * sc.x);
    float2 half_sweep;
    sincos(sweep * 0.5 * TAU, half_sweep.x, half_sweep.y);
    float wedge = dot(p, float2(half_sweep.y, -half_sweep.x));
    float d;
    if (w <= 0) {
        d = length(p) - r;
        if (sweep < 1) d = max(d, wedge);
    } else {
        w = max(w, 0.5 * s.hi); pale = how.y / w;
        d = abs(length(p) - r) - w;
        if (sweep < 1) {
            if (caps > 0.5) { if (wedge > 0) d = length(p - r * half_sweep) - w; }
            else d = max(d, wedge);
        }
    }
    return cov(s, d) * pale;
}

// ---- Outlines ----

// Where a curve that is monotone in y reaches height y
float curve_x(float2 p0, float2 p1, float2 p2, float y) {
    float a = p0.y - 2 * p1.y + p2.y, b = p1.y - p0.y, c = p0.y - y;
    float root = sqrt(max(b * b - a * c, 0));
    float t = saturate(-c / (abs(b) + root < 1e-9 ? 1e-9 : b + (p2.y > p0.y ? root : -root)));
    return lerp(lerp(p0.x, p1.x, t), lerp(p1.x, p2.x, t), t);
}

// The area to the right of a line from x0 to x1 in a pixel from -0.5 to 0.5, for a height of 1
float area_right(float x0, float x1) {
    float lo = min(x0, x1) + 0.5, hi = max(x0, x1) + 0.5;
    if (hi <= 0) return 1;
    if (lo >= 1) return 0;
    if (hi - lo < 1e-4) return saturate(1 - 0.5 * (lo + hi));
    // The integral of 1 - x over the part inside, plus all of the part left of the pixel
    float a = max(lo, 0), b = min(hi, 1);
    return ((a - lo) + (b - a) * (1 - 0.5 * (a + b))) / (hi - lo);
}

float path(Quad q, Space s) {
    float4 head = data[q.a];
    int bands = (int)head.z;
    if (bands <= 0) return 0;
    uint table = q.a + 1, list = table + bands;
    float4 last = data[table + bands - 1];
    uint curves = list + ((uint)(last.x + last.y) + 3) / 4;
    float y0 = s.p.y - 0.5 * s.unit.y, y1 = s.p.y + 0.5 * s.unit.y;
    int from = clamp((int)floor((y0 - head.x) / head.y), 0, bands - 1);
    int to = clamp((int)floor((y1 - head.x) / head.y), 0, bands - 1);
    float wind = 0;
    for (int b = from; b <= to; b++) {
        float4 band = data[table + b];
        // The first and last band reach outside, for curves that stick out by rounding
        float top = b == 0 ? y0 : max(y0, head.x + b * head.y);
        float bottom = b == bands - 1 ? y1 : min(y1, head.x + (b + 1) * head.y);
        uint first = (uint)band.x, count = (uint)band.y;
        for (uint k = first; k < first + count; k++) {
            uint c = curves + 2 * (uint)data[list + (k >> 2)][k & 3];
            float4 p01 = data[c];
            float2 p2 = data[c + 1].xy;
            float lo = max(min(p01.y, p2.y), top), hi = min(max(p01.y, p2.y), bottom);
            if (hi <= lo) continue;
            if (min(p01.x, min(p01.z, p2.x)) >= s.p.x + 0.5 * s.unit.x) continue;
            float x0 = (curve_x(p01.xy, p01.zw, p2, lo) - s.p.x) / s.unit.x;
            float x1 = (curve_x(p01.xy, p01.zw, p2, hi) - s.p.x) / s.unit.x;
            wind += (p2.y > p01.y ? 1 : -1) * (hi - lo) / s.unit.y * area_right(x0, x1);
        }
    }
    wind = abs(wind);
    return q.c == 1 ? 1 - abs(1 - 2 * frac(wind * 0.5)) : saturate(wind);
}

// ---- Shapes from operations ----

float sd_op(uint shape, float2 p, float4 a, float4 b) {
    if (shape == 0) return length(p - a.xy) - a.z;
    if (shape == 1) {
        float2 q = abs(p - a.xy) - a.zw + b.x;
        return min(max(q.x, q.y), 0) + length(max(q, 0)) - b.x;
    }
    if (shape == 2) {
        float2 pa = p - a.xy, ba = a.zw - a.xy;
        return length(pa - ba * saturate(dot(pa, ba) / max(dot(ba, ba), 1e-6))) - b.x;
    }
    if (shape == 3) return sd_ellipse(p - a.xy, a.zw);
    if (shape == 4) {
        // Folded into half a point, then the distance to the edge from its tip to the notch beside it
        float2 d = p - a.xy;
        float half_point = 0.5 * TAU / max(b.x, 2);
        float t = atan2(d.y, d.x) - b.y * TAU;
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

float sdf(Quad q, Space s) {
    float d = 1e6;
    for (uint i = 0; i < min(q.b, 64); i++) {
        float4 head = data[q.a + 3 * i];
        float e = sd_op((uint)head.x, s.p, data[q.a + 3 * i + 1], data[q.a + 3 * i + 2]) - head.w;
        uint how = (uint)head.y;
        if (how == 0) d = smooth_min(d, e, head.z);
        else if (how == 1) d = -smooth_min(-d, e, head.z);
        else if (how == 2) d = -smooth_min(-d, -e, head.z);
        else d = max(min(d, e), -max(d, e));
    }
    return cov(s, d);
}

// ---- All of it ----

float4 ps(Varying v) : SV_Target {
    Quad q = quads[v.n];
    float2 at = v.at.xy + f.origin;
    Space s = space_of(q.xform, at);
    float4 color = unpack(q.color), c;
    float4 paint = premul(color);
    bool noise = false;
    if (q.shape == GLYPH || q.shape == COLOR_GLYPH) {
        uint page = (q.shape == GLYPH ? GRAY_PAGES : COLOR_PAGES) + q.b;
        float4 t = textures[NonUniformResourceIndex(page)].SampleLevel(smooth_clamp, glyph_uv(q, s), 0);
        c = q.shape == GLYPH ? paint * text_cov(t.r, color.rgb) : t * color.a;
    } else if (q.shape == SHADOW || q.shape == INNER_SHADOW) {
        c = paint * shadow(q, s);
        noise = true;
    } else {
        uint g = q.shape == SDF ? q.c : q.shape == IMAGE ? 0 : q.b;
        if (g != 0) paint = gradient(g, s);
        noise = g != 0;
        if (q.shape == IMAGE) {
            noise = (q.flags & SCREEN) != 0;
            paint *= noise ? screen_fill(q, at) : image_fill(q, s);
        }
        if (q.shape == BOX || q.shape == IMAGE) c = box(q, s, paint);
        else if (q.shape == SEGMENT) c = paint * segment(q, s);
        else if (q.shape == ARC) c = paint * arc(q, s);
        else if (q.shape == PATH) c = paint * path(q, s);
        else c = paint * sdf(q, s);
    }
    if (q.clip != 0) c *= clip_cov(q.clip, at);
    if (noise && !(q.flags & NO_DITHER)) c = dithered(c, at);
    return c;
}
