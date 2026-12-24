// A picture, and right of the split the same one printed: 0 in dots, 1 in two inks, 2 in large pixels.
struct Params { float photo; float split; float how; float shape; float4 ink; float4 paper; };

// Fills the box with a picture that's `shape` times as wide as high
float2 covering(float2 uv, float2 size, float shape) {
    float box = size.x / size.y;
    float2 part = box > shape ? float2(1.0, shape / box) : float2(box / shape, 1.0);
    return 0.5 + (uv - 0.5) * part;
}

float bright(float3 c) { return dot(c, float3(0.299, 0.587, 0.114)); }

float4 shade(Pixel p, Params u) {
    uint photo = uint(u.photo);
    float3 plain = image(photo, covering(p.uv, p.size, u.shape), 0.0).rgb;
    float3 c = plain;
    float edge = p.at.x - u.split * p.size.x;
    if (edge > 0.0) {
        if (u.how < 0.5) {
            // Dots in rows that lean, larger where it's darker
            float cell = 5.0 * p.scale;
            float2 lean = float2(p.at.x * 0.7071 + p.at.y * 0.7071, p.at.y * 0.7071 - p.at.x * 0.7071);
            float2 middle = (floor(lean / cell) + 0.5) * cell;
            float2 back = float2(middle.x * 0.7071 - middle.y * 0.7071, middle.x * 0.7071 + middle.y * 0.7071);
            float light = bright(image(photo, covering(back / p.size, p.size, u.shape), 2.0).rgb);
            // Prints get lighter than the picture, or the dark parts run together
            float dark = 1.0 - 0.95 * pow(saturate(light), 0.45);
            float r = cell * 0.7 * sqrt(dark);
            c = lerp(u.paper.rgb, u.ink.rgb, saturate(r - length(lean - middle) + 0.5));
        } else if (u.how < 1.5) {
            c = lerp(u.ink.rgb, u.paper.rgb, smoothstep(0.02, 0.75, bright(plain)));
        } else {
            float cell = 8.0 * p.scale;
            c = image(photo, covering((floor(p.at / cell) + 0.5) * cell / p.size, p.size, u.shape), 3.0).rgb;
        }
    }
    float seam = saturate(1.5 * p.scale - abs(edge)) * step(0.001, u.split) * step(u.split, 0.999);
    return float4(lerp(c, float3(1.0, 1.0, 1.0), seam), 1.0);
}
