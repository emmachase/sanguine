// A bag that fills, lit like a product shot and drawn with fine grain. `level` is how full it is and `slosh` how much it
// was moved, both from 0 to 1. Lengths are in halves of the box's height, x to the right, y up and z to the viewer.
struct Params { float time; float level; float slosh; float4 ink; float4 night; };

float soft_min(float a, float b, float k) {
    float h = max(k - abs(a - b), 0.0) / k;
    return min(a, b) - h * h * k * 0.25;
}

float rounded(float2 at, float2 half_size, float r) {
    float2 q = abs(at) - half_size + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

// It's looked at a little from above
float3 upright(float3 at) { return float3(at.x, at.y * 0.970 + at.z * 0.243, at.z * 0.970 - at.y * 0.243); }

// Half of it, at a place from its middle
float thickness(float2 q) {
    float2 full = saturate(1.0 - q * q / float2(0.40, 0.60));
    return 0.23 + 0.13 * full.x * full.y;
}

// The bag, `by` smaller on every side. It's thickest in the middle, like a pillow.
float pillow(float3 at, float by) {
    float2 q = at.xy - float2(0.0, -0.06);
    float2 out_by = float2(rounded(q, float2(0.63, 0.77), 0.30), abs(at.z) - thickness(q)) + 0.23;
    return length(max(out_by, 0.0)) + min(max(out_by.x, out_by.y), 0.0) - 0.23 + by;
}

float bag_distance(float3 seen) {
    float3 at = upright(seen);
    float3 up = at - float3(0.0, 0.76, 0.0);
    float2 neck = float2(length(up.xz) - 0.065, abs(up.y) - 0.10);
    return soft_min(pillow(at, 0.0), length(max(neck, 0.0)) + min(max(neck.x, neck.y), 0.0) - 0.035, 0.08);
}

// How high the blood stands, with its waves
float surface(float3 at, Params u) {
    float high = (0.010 + 0.075 * u.slosh) * saturate(u.level * 10.0) * saturate((1.0 - u.level) * 10.0);
    return lerp(-0.90, 0.68, u.level) + high * (0.6 * sin(at.x * 5.5 + u.time * 2.3 + at.z * 2.0) + 0.4 * sin(at.x * 11.0 - u.time * 1.7 - at.z * 5.0));
}

float blood_distance(float3 seen, Params u) {
    float3 at = upright(seen);
    return -soft_min(-pillow(at, 0.045), surface(at, u) - at.y, 0.07);
}

// Bubbles that rise along the front: how close one's edge is, and the light in it, both from 0 to 1
float2 bubbles(float3 at, Params u) {
    float2 all = float2(0.0, 0.0);
    for (int i = 0; i < 7; i++) {
        float n = float(i), x = frac(sin(n * 12.9898 + 4.1) * 43758.5453);
        float2 to = float2((x - 0.5) * 0.80 + 0.03 * sin(u.time * 1.5 + n), -0.80 + frac(u.time * (0.05 + 0.04 * x) + n * 0.618 + 0.25) * 1.6);
        float r = (0.022 + 0.026 * frac(x * 9.0)) * saturate((surface(at, u) - to.y - 0.05) * 12.0);
        if (r < 0.004) continue;
        float2 off = (at.xy - to) / r;
        float d = length(off);
        if (d > 1.0) continue;
        all.x = max(all.x, smoothstep(0.45, 0.95, d) * (0.65 - 0.35 * off.y));
        all.y = max(all.y, 1.0 - smoothstep(0.22, 0.40, length(off - float2(-0.36, 0.40))));
    }
    return all;
}

float random_at(float2 cell) {
    uint x = uint(int(cell.x) + 4096), y = uint(int(cell.y) + 4096);
    uint n = x * 1597334677u ^ y * 3812015801u;
    n = (n ^ (n >> 15)) * 2246822519u;
    n = (n ^ (n >> 13)) * 3266489917u;
    return float((n ^ (n >> 16)) & 0xffffffu) / 16777216.0;
}

// Evenly spread grain from 0 to 1, without the clumps of plain random numbers
float grain(float2 cell) {
    float around = 0.0;
    for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) around += random_at(cell + float2(float(x), float(y)));
    float own = random_at(cell);
    return saturate(0.5 + 0.9 * (own - (around - own) / 8.0));
}

// How much of a rectangular lamp a mirrored ray sees. `wide` is half its size at a distance of 1, and `soft` how far its
// light fades beyond, both along it and across.
float lamp(float3 ray, float3 to, float3 along, float2 wide, float2 soft) {
    float3 l = normalize(to), u = normalize(along - l * dot(along, l)), v = cross(l, u);
    float ahead = dot(ray, l);
    if (ahead <= 0.01) return 0.0;
    float2 off = (abs(float2(dot(ray, u), dot(ray, v))) / ahead - wide) / soft;
    return (1.0 - smoothstep(0.0, 1.0, off.x)) * (1.0 - smoothstep(0.0, 1.0, off.y));
}

float4 shade(Pixel p, Params u) {
    float fit = 0.5 * p.size.y;
    float2 at = (p.at - 0.5 * p.size) * float2(1.0, -1.0) / fit;
    float size = max(1.0, floor(p.scale * 0.5 + 0.5));
    float2 cell = floor(p.at / size);
    float3 c = u.night.rgb;
    if (abs(at.x) > 0.70) return float4(c, 1.0);
    float g = grain(cell), g2 = random_at(cell + 1357.0);
    float3 ink = u.ink.rgb, pink = lerp(ink, float3(1.0, 0.86, 0.84), 0.55), cream = float3(0.97, 0.95, 0.90);
    float3 key = float3(-0.42, 0.80, 0.46);
    float2 e = float2(0.004, -0.004);

    // Straight to the bag, and how close it came
    float3 ray = float3(at, 0.6), skin = ray;
    float least = 1.0;
    for (int i = 0; i < 48; i++) {
        float d = bag_distance(ray);
        if (d < least) { least = d; skin = ray; }
        if (d < 0.0008 || ray.z < -0.6) break;
        ray.z -= d * 0.85;
    }
    float cover = saturate(1.0 - (least - 0.0008) * fit);
    if (cover <= 0.0) return float4(c, 1.0);
    float3 n = normalize(e.xyy * bag_distance(skin + e.xyy) + e.yyx * bag_distance(skin + e.yyx)
        + e.yxy * bag_distance(skin + e.yxy) + e.xxx * bag_distance(skin + e.xxx));

    // And on to the blood
    float near = 1.0;
    float3 wet = ray;
    for (int j = 0; j < 48; j++) {
        float d = blood_distance(ray, u);
        if (d < near) { near = d; wet = ray; }
        if (d < 0.0008 || ray.z < -0.6) break;
        ray.z -= d * 0.75;
    }
    float full = saturate(1.0 - (near - 0.0008) * fit);

    // The film is clear in the middle, and its edge catches the light
    float edge = 1.0 - saturate(n.z);
    float sky = smoothstep(0.02, 0.80, dot(n.xy, float2(-0.52, 0.85)));
    float haze = 0.04 + 0.16 * smoothstep(0.25, 1.0, edge) + 0.75 * smoothstep(0.15, 0.85, edge) * sky;
    float3 body = lerp(c, lerp(ink * 0.5, pink, 0.35 + 0.65 * g2), 0.05 + 0.75 * smoothstep(g - 0.10, g + 0.10, haze));

    if (full > 0.0) {
        float3 m = normalize(e.xyy * blood_distance(wet + e.xyy, u) + e.yyx * blood_distance(wet + e.yyx, u)
            + e.yxy * blood_distance(wet + e.yxy, u) + e.xxx * blood_distance(wet + e.xxx, u));
        float3 mirrored = float3(2.0 * m.z * m.xy, 2.0 * m.z * m.z - 1.0);
        float rim = 1.0 - saturate(m.z);
        // Dark in the middle, and red light from below that shines through its edge
        float deep = 0.5 + 0.25 * sin(wet.x * 5.0 + m.y * 3.0) + 0.25 * sin(wet.y * 7.0 - m.x * 4.0);
        float red = 0.27 + 0.13 * deep + 0.26 * rim;
        red += 0.95 * smoothstep(0.15, 0.95, rim) * smoothstep(0.10, 0.85, dot(m.xy, float2(0.36, -0.93)));
        // Nothing shines from the right
        red *= 1.0 - 0.45 * smoothstep(0.45, 1.0, rim) * smoothstep(0.2, 0.9, dot(m.xy, float2(0.95, 0.30)));
        float light = smoothstep(0.02, 0.80, dot(m.xy, float2(-0.52, 0.85)));
        red += 0.7 * smoothstep(0.05, 0.50, rim) * light;
        float white = smoothstep(0.08, 0.72, rim) * light;
        // The surface is dark like a pool, with the lamp in it
        float pool = smoothstep(0.80, 0.96, upright(m).y);
        white = lerp(white, 0.75 * (1.0 - smoothstep(0.0, 0.42, abs(wet.x + 0.22 + 0.9 * m.x))), pool);
        red = lerp(red, 0.62 - 0.45 * wet.x, pool);
        float2 air = bubbles(upright(wet), u) * (1.0 - pool);
        red += 0.8 * air.x;
        white = max(white, 0.9 * air.y);
        white = max(white, 0.8 * (1.0 - pool) * lamp(mirrored, key, float3(1.0, 0.35, 0.0), float2(0.16, 0.20), float2(0.42, 0.10)));
        white = saturate(white + (g - 0.5) * 0.5 * saturate(4.0 * white * (1.0 - white)));
        float3 blood = lerp(ink * 0.13, ink * lerp(0.35 + 0.55 * g2, 1.0, saturate(red * 1.3 - 0.35)), smoothstep(g - 0.10, g + 0.10, red));
        blood = lerp(blood, white < 0.5 ? lerp(blood, pink, white * 2.0) : lerp(pink, cream, white * 2.0 - 1.0), saturate(white * 6.0));
        // The film's edge lies over it
        body = lerp(body, blood, full * (1.0 - 0.55 * smoothstep(0.55, 1.0, edge)));
    }

    // Lamps in the film: a tall one on the left, a window above, and a weak one from below
    float3 back = float3(2.0 * n.z * n.xy, 2.0 * n.z * n.z - 1.0);
    float shine = lamp(back, float3(-0.70, 0.20, 0.66), float3(0.05, 1.0, 0.0), float2(0.70, 0.10), float2(0.70, 0.14));
    shine = max(shine, smoothstep(0.30, 0.90, edge) * sky);
    shine = max(shine, 0.50 * lamp(back, float3(0.70, -0.40, 0.58), float3(0.5, 0.9, 0.0), float2(0.05, 0.02), float2(0.55, 0.20)));
    shine = saturate(shine + (g - 0.5) * 0.5 * saturate(4.0 * shine * (1.0 - shine)));
    body = lerp(body, lerp(pink, cream, saturate(shine * 1.6 - 0.6)), saturate(shine * 1.4));
    return float4(lerp(c, body, cover), 1.0);
}
