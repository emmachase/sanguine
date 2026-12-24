
Params params() {
    Params u;
    u.inner = numbers(0).xyzw;
    u.outer = numbers(1).xyzw;
    u.middle = numbers(2).xy;
    u.width = numbers(2).z;
    u.time = numbers(2).w;
    return u;
}

float4 ps(Varying v) {
    Quad q = quads[v.n];
    float2 at = v.at.xy + f->origin;
    Space s = space_of(q.xform, at);
    Pixel p;
    p.at = s.p - q.rect.xy;
    p.size = q.rect.zw;
    p.uv = p.at / max(p.size, 1e-4);
    p.screen = at;
    p.scale = f->px;
    p.right = float2(1.0, 0.0);
    p.down = float2(0.0, 1.0);
    if (q.xform != 0) { p.right = xforms[q.xform].m.xy; p.down = xforms[q.xform].m.zw; }
    float4 c = box(q, s, shade(p, params()) * unpack(q.color).a);
    if (q.clip != 0) c *= clip_cov(q.clip, at);
    return (q.flags & NO_DITHER) != 0 ? c : dithered(c, at);
}
};

vertex Varying main_vs(uint v [[vertex_id]], uint i [[instance_id]], BINDINGS) {
    Shader s = BOUND;
    return s.corner(v, f.first + i);
}

fragment float4 custom_ps(Varying v [[stage_in]], BINDINGS) {
    Shader s = BOUND;
    return s.ps(v);
}
