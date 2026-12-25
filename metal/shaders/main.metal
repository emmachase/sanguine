// The shader for everything ordinary, the port of shaders/main.hlsl. It continues `struct Shader` of common.metal.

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
    float2 dir = len > 1e-6 ? ab / len : float2(1.0, 0.0);
    bool first = all(around.xy == a), last = all(around.zw == b), flat = how.y < 0.5, square = how.y > 1.5;
    if (len > 1e-6) {
        if (!first && beyond_joint(s.p, around.xy, a, b, 0.0) < 0) return 0.0;
        if (!last && beyond_joint(s.p, a, b, around.zw, -1.0) >= 0) return 0.0;
    }
    float along = dot(pa, dir), across = abs(dir.x * pa.y - dir.y * pa.x);
    // Thinner than a pixel gets paler instead
    float w = max(how.x, 0.5 * s.hi), pale = how.x / w;
    float over = max(-along, along - len);
    float d = length(float2(max(over, 0.0), across)) - w;
    if ((first && along < 0.5 * len) || (last && along >= 0.5 * len)) {
        if (flat) d = max(across - w, over);
        if (square) d = max(across - w, over - how.x);
    }
    if (how.z > 0) {
        // How far outside the nearest dash
        float at = how.w + clamp(along, 0.0, len), period = 2.0 * how.z;
        float m = abs(fract((at + 0.5 * how.z) / period) - 0.5) * period - 0.5 * how.z;
        d = max(d, flat ? m : square ? m - how.x : length(float2(max(m, 0.0), across)) - w);
    }
    return cov(s, d) * pale;
}

float arc(Quad q, Space s) {
    float4 how = data[q.a];
    float caps = data[q.a + 1].x;
    float2 p = s.p - q.rect.xy - q.rect.zw * 0.5;
    float r = how.x, sweep = min(abs(how.w), 1.0), pale = 1.0, w = how.y;
    float middle = how.z + how.w * 0.5;
    float2 sc = float2(sin(middle * TAU), cos(middle * TAU));
    // Turned so that its middle points down, then mirrored
    p = float2(abs(p.y * sc.y - p.x * sc.x), p.x * sc.y + p.y * sc.x);
    float2 half_sweep = float2(sin(sweep * 0.5 * TAU), cos(sweep * 0.5 * TAU));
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
    float a = p0.y - 2.0 * p1.y + p2.y, b = p1.y - p0.y, c = p0.y - y;
    float root = sqrt(max(b * b - a * c, 0.0));
    // HLSL turns 0 / 0 into 0 here, but Metal may do anything with it
    float down = b + (p2.y > p0.y ? root : -root);
    float t = saturate(-c / (abs(down) < 1e-9 ? 1e-9 : down));
    return mix(mix(p0.x, p1.x, t), mix(p1.x, p2.x, t), t);
}

// The area to the right of a line from x0 to x1 in a pixel from -0.5 to 0.5, for a height of 1
float area_right(float x0, float x1) {
    float lo = min(x0, x1) + 0.5, hi = max(x0, x1) + 0.5;
    if (hi <= 0) return 1.0;
    if (lo >= 1) return 0.0;
    if (hi - lo < 1e-4) return saturate(1.0 - 0.5 * (lo + hi));
    // The integral of 1 - x over the part inside, plus all of the part left of the pixel
    float a = max(lo, 0.0), b = min(hi, 1.0);
    return ((a - lo) + (b - a) * (1.0 - 0.5 * (a + b))) / (hi - lo);
}

float path(Quad q, Space s) {
    float4 head = data[q.a];
    int bands = int(head.z);
    if (bands <= 0) return 0.0;
    uint table = q.a + 1, list = table + uint(bands);
    float4 last = data[table + uint(bands) - 1];
    uint curves = list + (uint(last.x + last.y) + 3) / 4;
    float y0 = s.p.y - 0.5 * s.unit.y, y1 = s.p.y + 0.5 * s.unit.y;
    int from = clamp(int(floor((y0 - head.x) / head.y)), 0, bands - 1);
    int to = clamp(int(floor((y1 - head.x) / head.y)), 0, bands - 1);
    float wind = 0.0;
    for (int b = from; b <= to; b++) {
        float4 band = data[table + uint(b)];
        // The first and last band reach outside, for curves that stick out by rounding
        float top = b == 0 ? y0 : max(y0, head.x + float(b) * head.y);
        float bottom = b == bands - 1 ? y1 : min(y1, head.x + float(b + 1) * head.y);
        uint first = uint(band.x), count = uint(band.y);
        for (uint k = first; k < first + count; k++) {
            uint c = curves + 2 * uint(data[list + (k >> 2)][k & 3]);
            float4 p01 = data[c];
            float2 p2 = data[c + 1].xy;
            float lo = max(min(p01.y, p2.y), top), hi = min(max(p01.y, p2.y), bottom);
            if (hi <= lo) continue;
            if (min(p01.x, min(p01.z, p2.x)) >= s.p.x + 0.5 * s.unit.x) continue;
            float x0 = (curve_x(p01.xy, p01.zw, p2, lo) - s.p.x) / s.unit.x;
            float x1 = (curve_x(p01.xy, p01.zw, p2, hi) - s.p.x) / s.unit.x;
            wind += (p2.y > p01.y ? 1.0 : -1.0) * (hi - lo) / s.unit.y * area_right(x0, x1);
        }
    }
    wind = abs(wind);
    return q.c == 1 ? 1.0 - abs(1.0 - 2.0 * fract(wind * 0.5)) : saturate(wind);
}

// ---- Shapes painted in layers ----

// The layers of `q` on each other, see Shape.Layers in core/src/scene.blood. What's inside the form is put together as
// if it had no edge, and so is what's around it. Then the edge divides the pixel between the two, so any number of
// layers has the same clean edge as one.
float4 layered(Quad q, Space s, thread bool& noise) {
    float4 form = data[q.a], rect = data[q.a + 1], radii = data[q.a + 2];
    uint first = uint(form.y), count = uint(form.z);
    float4 inside = float4(0.0), around = float4(0.0);
    float c = 1.0;
    noise = false;
    // Derivatives need all pixels to go the same way, which only matters with uneven scaling
    bool skips = s.lo == s.hi;
    // The first round is for the form itself. One loop, so that the operations are in the compiled shader only once.
    for (uint i = 0; i <= q.c; i++) {
        uint kind = FORM, g = 0;
        float4 color = float4(0.0), how = float4(0.0), sides = float4(0.0);
        if (i > 0) {
            uint at = q.b + 4 * (i - 1);
            kind = uint(data[at].x); g = uint(data[at].y);
            color = data[at + 1]; how = data[at + 2]; sides = data[at + 3];
            if (skips && c == (kind == CAST ? 1.0 : 0.0)) continue;
        }
        // How much of the pixel is in the form, moved, grown and blurred as this layer has it
        float part = 1.0;
        if (kind != FILL) {
            float grow = kind == CAST ? how.w : -how.w;
            bool casts = kind == CAST || kind == CAST_INSIDE;
            if (count != 0) {
                grow -= max(max(sides.x, sides.y), max(sides.z, sides.w));
                float2 d = ops_at(s, first, count, s.p - how.xy, -grow);
                part = how.z * s.lo > 0.1 ? 0.5 - 0.5 * erf7((d.x - grow) / (how.z * 1.41421356)) : ops_cov(d, -grow);
            } else if (casts) {
                float4 r = max(radii - max(sides.xzzx, sides.yyww), 0.0);
                // Sharp corners stay sharp when the shadow is larger
                r = select(float4(0.0), max(r + grow, 0.0), r > float4(0.0));
                part = blurred_box(s, float4(rect.xy + sides.xy + how.xy - grow, rect.zw - sides.xy - sides.zw + 2.0 * grow), r, how.z);
            } else {
                float2 k = box_cov(s, rect, radii, sides, form.x);
                part = kind == FORM ? k.x : k.y;
            }
        }
        if (kind == FORM) { c = part; continue; }
        if (kind == CAST_INSIDE || kind == BORDER) part = 1.0 - part;
        noise = noise || g != 0 || how.z > 0;
        float4 paint = premul(color);
        if (g != 0) paint = gradient(g, s);
        paint *= part;
        if (kind == CAST) around = paint + around * (1.0 - paint.a);
        else inside = paint + inside * (1.0 - paint.a);
    }
    return inside * c + around * (1.0 - c);
}

// ---- All of it ----

float4 ps(Varying v) {
    Quad q = quads[v.n];
    float2 at = v.at.xy + f->origin;
    Space s = space_of(q.xform, at);
    float4 color = unpack(q.color), c;
    float4 paint = premul(color);
    bool noise = false;
    if (q.shape == GLYPH || q.shape == COLOR_GLYPH) {
        uint page = (q.shape == GLYPH ? GRAY_PAGES : COLOR_PAGES) + q.b;
        float4 t = textures[page].t.sample(smooth_clamp, glyph_uv(q, s), level(0.0));
        c = q.shape == GLYPH ? paint * text_cov(t.r, color.rgb) : t * color.a;
    } else if (q.shape == SHADOW || q.shape == INNER_SHADOW) {
        c = paint * shadow(q, s);
        noise = true;
    } else if (q.shape == LAYERS) {
        c = layered(q, s, noise) * color.a;
    } else {
        uint g = q.shape == IMAGE ? 0 : q.b;
        if (g != 0) paint = gradient(g, s);
        noise = g != 0;
        if (q.shape == IMAGE) {
            noise = (q.flags & SCREEN) != 0;
            paint *= noise ? screen_fill(q, at) : image_fill(q, s);
        }
        if (q.shape == BOX || q.shape == IMAGE) c = box(q, s, paint);
        else if (q.shape == SEGMENT) c = paint * segment(q, s);
        else if (q.shape == ARC) c = paint * arc(q, s);
        else c = paint * path(q, s);
    }
    if (q.clip != 0) c *= clip_cov(q.clip, at);
    if (noise && (q.flags & NO_DITHER) == 0) c = dithered(c, at);
    return c;
}
};

vertex Varying main_vs(uint v [[vertex_id]], uint i [[instance_id]], BINDINGS) {
    Shader s = BOUND;
    return s.corner(v, f.first + i);
}

fragment float4 main_ps(Varying v [[stage_in]], BINDINGS) {
    Shader s = BOUND;
    return s.ps(v);
}
