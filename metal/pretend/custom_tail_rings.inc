
Params params_at(uint at) {
    float4 d[4] = { data[at], data[at + 1], data[at + 2], data[at + 3] };
    Params u;
    u.inner = d[0].xyzw;
    u.outer = d[1].xyzw;
    u.middle = d[2].xy;
    u.width = d[2].z;
    u.time = d[2].w;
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
    float4 c = box(q, s, shade(p, params_at(f->numbers)) * unpack(q.color).a);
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
