# Rendering research

Windows/D3D12 first; Metal and Vulkan must fit the same design. Date: 2026-12-23.

Evidence tags: **[src]** stated by the linked source, **[measured]** checked for this document (method in §9), **[choice]** our judgement, to be confirmed by a prototype. Nothing here has been timed on a GPU yet.

## 0. Decisions

| Topic | Decision |
|---|---|
| Geometry | Instanced 4-vertex strips, 48-byte instances pulled from a structured buffer, analytic SDF fragment shader |
| Pipelines | One "main" ubershader (rect, border, shadow, glyph, image, arc, segment) plus separate PSOs for paths, layer composite, blur and each custom shader |
| Order | Array order is paint order. Split a draw only on a PSO or target change. Overlap-aware reordering and an opaque depth pre-pass come later, if measured useful |
| Clip | Rect clips trimmed in the vertex shader, rounded clips as a chain walked in the fragment shader. No scissor per element |
| Text | DirectWrite analysis + `CreateAlphaTexture`, 4 horizontal subpixel positions, our own gamma/contrast in the shader, R8 atlas. Large glyphs go through the path pipeline |
| Color | Blend premultiplied, sRGB-encoded, in a `_UNORM` target. Optional Oklab gradient interpolation |
| Present | `FLIP_SEQUENTIAL`, 3 buffers, waitable object, latency 1, no tearing. No frame unless something is dirty |
| Shaders | HLSL, compiled at build time: DXC to DXIL and SPIR-V, SPIRV-Cross to MSL |

## 1. Batching

### What others do

- **Zed GPUI** (D3D11 on Windows). One instanced pipeline per primitive kind, each reading a `StructuredBuffer` with `SV_InstanceID` plus a batch base index. An R-tree (`BoundsTree`) gives each primitive a draw order from what it overlaps; primitives with equal order are sorted by kind. Making the tree kind-aware cut Zed's startup batches from 20 to 4. Drawing opaque rects front to back with depth cut GPU time 47–70% in three scenes; Slug-style path coverage took Git Graph from 19.7 to 3.8 ms; most measurements were on an Intel HD 4600. [src: [blog](https://zed.dev/blog/this-month-in-gpui-2026-11), [shaders.hlsl](https://github.com/zed-industries/gpui/blob/HEAD/crates/gpui_renderer_d3d11/src/shaders.hlsl), [scene.rs](https://github.com/zed-industries/gpui/blob/HEAD/crates/gpui/src/scene.rs)]
- **Windows Terminal AtlasEngine** (D3D11). One 20-byte `QuadInstance` with a `shadingType` and one pixel shader that switches on it, so background, text, underlines and cursor share draws. [src: [BackendD3D.h](https://github.com/microsoft/terminal/blob/main/src/renderer/atlas/BackendD3D.h)]
- **Warp** (Metal). Rect SDF in the fragment shader with per-rect uniforms: corners, borders, gradients. [src: [blog](https://www.warp.dev/blog/how-to-draw-styled-rectangles-using-the-gpu-and-metal)]
- **WebRender**. Batches by shader; opaque front to back, translucent back to front; CPU-rasterized glyphs in a texture cache; aims for about 100 draws or fewer. [src: [Mozilla Hacks](https://hacks.mozilla.org/2017/10/the-whole-web-at-maximum-fps-how-webrender-gets-rid-of-jank/)]
- **Flutter Impeller**. 4x MSAA everywhere, plus SDFs for standard shapes on desktop by default. All shaders and PSOs are built ahead of time. [src: [antialiasing](https://docs.flutter.dev/perf/antialiasing), [Impeller](https://docs.flutter.dev/perf/impeller)]
- **Makepad**. Retained draw lists that append instances to an existing draw item with the same shader. Read from function names only, not studied in depth. [src: [draw_list.rs](https://github.com/makepad/makepad/blob/HEAD/platform/src/draw_list.rs)]
- **Vello** (ex piet-gpu). Tile-based compute with a per-tile command list. Handles arbitrary vector scenes, but needs several compute stages and buffers sized for the scene. [src: [repo](https://github.com/linebender/vello)]
- **Slug**. Per-pixel winding from quadratic curves in bands. The patent is dedicated to the public domain and the reference shaders are free to use with credit. [src: [README](https://github.com/EricLengyel/Slug)]

### Recommendation

UI is mostly rects, glyphs and shadows, so use instanced quads. Skip tile compute: its strength is dense vector art, which we cover with the path pipeline. Use one ubershader, as AtlasEngine does, instead of one PSO per kind, as GPUI does: a card list alternates shadow, rect, text, rect, text, and with one PSO this is a single draw with exact paint order and no spatial tree. The cost is register pressure and a branch per pixel; `kind` is constant per instance, so pixels in a quad rarely diverge. **Prototype check:** if the ubershader is over 1.3x slower than split PSOs on an Intel iGPU, move shadows out first. [choice]

```c
struct Prim {        // 48 bytes, GPU-visible, one per quad
  f32 rect[4];       // x, y, w, h in the space of xform
  u32 color;         // RGBA8, straight alpha, sRGB-encoded
  u32 kind;          // bits 0-7 kind, 8-15 flags, 16-31 paint index (0 = use color)
  u32 clip;          // index into clips, 0 = none
  u32 xform;         // index into transforms, 0 = identity (device pixels)
  u32 data[4];       // glyph/image: uv origin u16x2, uv size u16x2, texture index, spare
};                   // others: byte offset of an extension record in `blob`, then inline params
struct RectExt {     // 48 bytes in blob; omitted for plain rects
  f32 radii[4];      // tl, tr, br, bl
  f32 border[4];     // l, t, r, b widths
  u32 border_color[4];
};
struct Clip  { f32 rect[4]; f32 radii[4]; u32 parent; u32 xform; u32 pad[2]; };   // 48 bytes
struct Xform { f32 m[4]; f32 t[2]; f32 inv[4]; f32 pad[2]; };                     // 48 bytes
```

- 10,000 instances are 480 KB per frame, about 58 MB/s at 120 Hz. Partial uploads are not needed.
- Every field is 4-byte aligned and each struct is a multiple of 16 bytes, so HLSL, std430 and MSL layouts agree. Assert offsets in all three at build time.
- Draw with `DrawInstanced(4, n, 0, 0)` and pass the first index as a root constant. D3D's `SV_InstanceID` excludes the start instance, while DXC maps it to Vulkan's `InstanceIndex`, which includes it. [src: [DXC SPIR-V](https://github.com/microsoft/DirectXShaderCompiler/blob/main/docs/SPIR-V.rst)]
- Overlapping instances in one draw blend in instance order, so array order is painter order.
- **Later: opaque pre-pass.** Give primitive *i* depth `(i+1)/2^24`, draw opaque unrounded rects (and the inner rect of opaque rounded ones) front to back with depth write, then draw everything back to front with depth test only.
- **Target:** at most 20 draws for an ordinary window, at most 100 with blur and many layers.

## 2. Formulas

Conventions: `p` is relative to the shape center, y down, `h` is the half size, `d < 0` is inside, units are device pixels. The two HLSL blocks below compile together with `dxc -T ps_6_0 -O3` [measured].

```hlsl
float cov(float d) { return saturate(0.5 - d); }                      // 1 px box filter
float pick(float2 p, float4 r) { return p.x < 0 ? (p.y < 0 ? r.x : r.w) : (p.y < 0 ? r.y : r.z); }
float rect_cov(float2 p, float2 lo, float2 hi) {                      // exact for axis-aligned rects, even < 1 px
  float2 c = saturate(min(p + 0.5, hi) - max(p - 0.5, lo)); return c.x * c.y; }
float sd_rrect(float2 p, float2 h, float r) {                         // r = pick(p, radii)
  float2 q = abs(p) - h + r; return min(max(q.x, q.y), 0) + length(max(q, 0)) - r; }
float sd_ellipse(float2 p, float2 ab) {                               // two iterations, no trigonometry
  p = abs(p); ab = max(ab, 1e-3); float2 t = 0.70710678; float k = ab.x*ab.x - ab.y*ab.y;
  [unroll] for (int i = 0; i < 2; i++) {
    float2 e = float2(k, -k) * t*t*t / ab, r = ab*t - e, q = p - e;
    t = saturate((q * (length(r) / max(length(q), 1e-6)) + e) / ab); t /= max(length(t), 1e-6); }
  return length(p - ab*t) * sign(dot(p/ab, p/ab) - 1); }
float sd_squircle(float2 p, float2 h, float r, float xi) {            // xi = smoothing, 0 = circle
  float R = min(r * (1 + xi), min(h.x, h.y)); xi = R / max(r, 1e-4) - 1;
  float n = 0.6931472 / -log(1 - 0.29289322 / (1 + max(xi, 0)));
  float2 q = abs(p) - h + R; if (q.x <= 0 || q.y <= 0) return max(q.x, q.y) - R;
  float N = pow(pow(q.x, n) + pow(q.y, n), 1 / n);
  return (N - R) / length(float2(pow(q.x / N, n - 1), pow(q.y / N, n - 1))); }
```

**Radii.** Scale all four by `f = min(1, w/(tl+tr), w/(bl+br), h/(tl+bl), h/(tr+br))` on the CPU, as CSS does. `pick` is exact while no radius exceeds half of either side; beyond that, choose the quadrant by corner box instead of by center.

**Uneven borders.** The outer edge is `sd_rrect`. The inner edge in a corner is an ellipse with radii `max(r - border.xy, 0)` around the same corner center.
- Mirror into the corner: `q = abs(p) - h`, `b = (px<0 ? left : right, py<0 ? top : bottom)`, `ri = max(r - b, 0)`, `c = q + r`.
- If `ri.x > 0 && ri.y > 0 && all(c > 0)`: `di = b.x == b.y ? do + b.x : sd_ellipse(c, ri)`. Otherwise `di = max(q.x + b.x, q.y + b.y)`.
- Fill coverage is `f = min(cov(do), cov(di))`; border coverage is `cov(do) - f`. The difference stays correct for borders thinner than 1 px. If a side has zero width, treat it as -0.5 so that no antialiased fringe appears (GPUI does this).
- Per-side color: vertical side if `-q.x * b.y < -q.y * b.x`, which gives the CSS miter from outer to inner corner.
- Two iterations of `sd_ellipse` are within 0.06 px near the edge, even for 30:0.5 radii. The cheaper `k0*(k0-1)/k1` form is off by up to 1.2 px for 12:1 radii. [measured; iteration from [ellipse_demo](https://github.com/0xfaded/ellipse_demo/issues/1), background: [iq](https://iquilezles.org/articles/ellipsedist/)]

**Squircle.** The formula extends the corner to `R = r(1+xi)` and picks the superellipse exponent that keeps the circle's 45° point: `n = ln 2 / -ln(1 - 0.29289/(1+xi))`. That gives n = 2 at xi = 0 and 3.43 at xi = 0.6. For n > 2 curvature is zero where the corner meets the side, so highlights do not kink. This is our derivation, an approximation of the Figma/iOS look and not their Bézier construction ([Figma](https://www.figma.com/blog/desperately-seeking-squircles/)).

**Shadow.** `sigma = css_blur / 2`; at sigma 0 use `cov(sd_rrect)`. Inflate the quad by `3*sigma`. A blurred rounded rect is a blurred sharp rect (closed form) minus four blurred corner cut-outs. Each cut-out is a 4-point Gauss-Legendre integral, skipped when the pixel is more than 3 sigma away. This splits exactly for four different radii.

```hlsl
float erf7(float x) { x = clamp(x, -10, 10) * 1.1283791671; float y = x*x;          // |error| < 2.4e-4
  x += (0.24295 + (0.03395 + 0.0104*y)*y) * (x*y); return x / sqrt(1 + x*x); }
float2 Phi(float2 v, float k) { return 0.5 + 0.5 * float2(erf7(v.x*k), erf7(v.y*k)); }
float shadow_box(float2 p, float2 h, float4 radii, float s) {                       // use when max(radii) <= 3*s
  static const float X[2] = { 0.33998104, 0.86113631 }, W[2] = { 0.65214515, 0.34785485 };
  float k = 0.70710678 / s; float2 ax = Phi(float2(p.x + h.x, p.x - h.x), k), ay = Phi(float2(p.y + h.y, p.y - h.y), k);
  float v = (ax.x - ax.y) * (ay.x - ay.y);
  [loop] for (int c = 0; c < 4; c++) {
    float r = radii[c]; float2 sp = float2(c == 1 || c == 2 ? 1 : -1, c >= 2 ? 1 : -1), q = sp*p - h;
    if (r <= 0 || any(abs(q + 0.5*r) > 0.5*r + 3*s)) continue;
    float2 t = asin(saturate((q.y + float2(-3, 3)*s + r) / r)); float m = 0.5*(t.x + t.y), d = 0.5*(t.y - t.x), a = 0;
    [unroll] for (int i = 0; i < 4; i++) {
      float sn, cs; sincos(m + d * (i & 1 ? X[i >> 1] : -X[i >> 1]), sn, cs);
      float y = q.y + r - r*sn; float2 e = Phi(float2(q.x + r - r*cs, q.x), k);
      a += W[i >> 1] * cs * exp(-y*y*k*k) * (e.x - e.y); }
    v -= a * d * r * 0.39894228 / s; }
  return saturate(v); }
float dither(float2 px) { return frac(52.9829189 * frac(dot(px, float2(0.06711056, 0.00583715)))) - 0.5; }
```

Worst error against a numeric reference, in 8-bit levels of a fully opaque black shadow. Sweep: boxes 300×200, 120×32, 64×64, 24×24; radii 2–32; sigma 1–40. [measured]

| Method | r <= 3 sigma | r > 3 sigma |
|---|---|---|
| `shadow_box` above | **1.1** | not suitable |
| [Evan Wallace](https://madebyevan.com/shaders/fast-rounded-rectangle-shadows/), 4 samples | 7.4 | 18 |
| Evan Wallace, 8 samples | 2.5 | **6.0** (12 samples: 2.9) |
| [Raph Levien](https://raphlinus.github.io/graphics/2020/04/21/blurred-rounded-rects.html), current [Vello form](https://github.com/linebender/vello/blob/main/research/vello_shaders/shader/fine.wgsl) | 22 | 13 |

Use `shadow_box` for `max(radii) <= 3*sigma`, which covers normal UI shadows, and Evan's with 8 samples otherwise. Raph's is cheapest (GPUI saw 30% less GPU time than with integration in its shadow example), and its error shrinks with shadow alpha, so keep it as a low-power option. It needs `s = sigma*sqrt(2)`.

**Inset shadow.** `(1 - blurred(hole)) * cov(sd_rrect(element))`, with `hole` = element offset and shrunk by spread, radii reduced by spread. Same function, one flag.

**Arcs.** Rotate so that the bisector points to +y; `A` = half aperture, `R` = mid radius, `w` = width, `q = (|p.x|, p.y)`.
- Ring: `|length(p) - R| - w/2`. Wedge: `dot(q, (cos A, -sin A))`, valid for A in 0..180°.
- Pie: `max(length(p) - R, wedge)`. Butt arc: `max(ring, wedge)`. Round arc: `cos A * q.x > sin A * q.y ? length(q - R*(sin A, cos A)) - w/2 : ring`. [src: [iq 2D distances](https://iquilezles.org/articles/distfunctions2d/)]

**Strokes.**
- Segment a→b: `pa = p-a, ba = b-a, t = saturate(dot(pa,ba)/dot(ba,ba)), d = length(pa - ba*t) - w/2` (round caps). Butt caps: an oriented box.
- Below 1 px, use width 1 and multiply alpha by `w`.
- A translucent polyline drawn as independent segments darkens at joins. Store the previous and next point per segment and output only where this segment is nearest, ties to the lower index. Translucent self-crossings still blend twice; use a path for those.
- Quadratic Bézier: exact distance through a cubic root solve (iq). Prefer flattening on the CPU to 0.1 px, then segments or a path.

**Filled paths, icons, large glyphs.** Follow GPUI: convert to monotone quadratics, bin into tiles on the CPU with a backdrop winding per tile, and compute coverage per pixel with Slug's two-ray estimate. No MSAA, no triangulation. Small static icons can be rasterized once into the atlas.

**Gradients.** Linear: `t = dot(p-a, b-a)/dot(b-a, b-a)`. Radial: `t = length((p-c)/radii)`. Conic: `t = frac(atan2(q.x, -q.y)/(2*pi) - start)`, clockwise from the top.
- Keep up to 8 stops in `blob` and loop: `c = lerp(c, c[i+1], saturate((t - t[i])/max(t[i+1]-t[i], 1e-5)))`. Hard stops stay sharp. Above 8 stops, bake a 256-texel ramp.
- Interpolate premultiplied. Default to sRGB so that CSS and Figma values match; offer Oklab per gradient, with endpoints converted on the CPU.
- The conic seam needs analytic AA: fade across `1/(2*pi*radius)` in `t`.

**Dithering.** Add `dither(px)/255` to premultiplied rgb of gradients, shadows and blur, then clamp rgb to `[0, a]`. Never dither flat colors or text. Uniform ±0.5 LSB noise removes visible bands; triangular noise needs two samples and ±1 LSB.

**AA under a transform.** With `screen = M*local + t` and unit local gradient `n`, screen distance is `d / length(mul(transpose(inverse(M)), n))`; for uniform scale `s` that is `d*s`.
- Avoid `fwidth(d)`: it breaks at corners and where the SDF gradient flips.
- Inflate the quad by one screen pixel: local x by `length(inv row 0)`, local y by `length(inv row 1)`.
- For axis-aligned transforms, move everything to device space on the CPU and use `xform = 0`.

**Pixel snapping.** Snap rect edges, not sizes, to device pixels in layout output: `x0 = round(x*s)`, `x1 = round((x+w)*s)`. Borders: `max(1, floor(w*s))` when `w > 0`. Turn snapping off while an element animates.

## 3. Clips, layers, blur

**Clips.**
1. Axis-aligned rect clips: intersect on the CPU and trim the quad in the vertex shader, adjusting local position and uv. No draw split. GPUI does the same.
2. Rounded clips: `Prim.clip` indexes a chain; the fragment shader multiplies `cov(sd_rrect(...))` per link. On the CPU, drop links whose inner safe rect contains the primitive, so most primitives have `clip = 0`. Cap the chain at 4.
3. Deeper chains or path clips: draw the subtree into a layer and multiply by a mask.
- Multiplying coverages leaves a faint seam where content and clip share the same edge. When a child fills its rounded parent exactly, give the child the parent's radii instead of a clip.

**Offscreen passes are needed only for:** group opacity where children overlap; non-separable or backdrop-dependent blend modes; filters on a subtree; backdrop blur; path masks; cached subtrees. Opacity on one primitive, or on children that do not overlap, just multiplies alpha. CSS isolates in the same cases, while 2D transforms must not isolate. [src: [Compositing](https://www.w3.org/TR/compositing-1/)]

**Blend modes with fixed function** (premultiplied source, opaque destination): normal `ONE, INV_SRC_ALPHA`; multiply `DEST_COLOR, INV_SRC_ALPHA`; screen `ONE, INV_SRC_COLOR`; plus `ONE, ONE`. Everything else copies the backdrop region and blends in the shader: `co = (1-ab)*cs + ab*as*B(Cb,Cs) + (1-as)*cb`.

**Layer pool.** Round sizes up to 64 px, reuse by exact format and nearest size, free after 60 unused frames. Same format as the window, premultiplied. ClearType is not valid inside a transparent layer (§4).

**Backdrop blur: dual Kawase.** Copy the region (inflated by 3 sigma) out of the target, downsample `n` times, upsample `n` times, composite with rounded coverage, tint and dither.
- Down, offsets in *source* texels: `(4*c(0) + c(±o, ±o)) / 8`.
- Up, offsets in *source* texels: `(c(±o,0) + c(0,±o) + 2*c(±o/2, ±o/2)) / 12`. [src: [ARM 2015](https://community.arm.com/cfs-file/__key/communityserver-blogs-components-weblogfiles/00-00-00-20-66/siggraph2015_2D00_mmg_2D00_marius_2D00_notes.pdf), [shader listing](https://blog.frost.kiwi/dual-kawase/)]

Effective sigma in full-resolution pixels [measured in a CPU simulation]:

| n | o = 1.0 | o = 1.5 | o = 2.0 |
|---|---|---|---|
| 1 | 1.7 | 2.1 | 2.8 |
| 2 | 3.8 | 4.9 | 6.4 |
| 3 | 7.7 | 10.1 | 13.2 |
| 4 | 15.5 | 20.2 | 26.6 |
| 5 | 31.1 | 40.5 | 53.3 |

Choose the largest `n` whose `o = 1` value is at most the requested sigma, then interpolate `o`. Sigmas between `o = 2` and the next `n` need `o` up to about 2.6; check those for grid artifacts, which the simulation did not judge. Total cost is about 5/3 of the region's pixels written and 12 texture taps per region pixel. Snap the region origin to `2^n` pixels, otherwise the blur shimmers while scrolling. Reuse the result when nothing behind it changed, and share one blur between siblings at the same depth.

**A blur that grows with the distance from a shape.** `sigma(d) = most * smoothstep(0, reach, d)`, with `d` from the SDF operations. The picture is halved repeatedly with `[1 7 21 35 35 21 7 1] / 128` each way (A), and every half is blurred once more at its size with `[1 4 6 4 1] / 16` (B). Enlarged with a cubic B-spline (4 bilinear taps), copy `l` has a variance of `0.9167 * 4^l - 0.5833` (A) or `1.9167 * 4^l - 0.5833` (B) pixels, so the copies are about half an octave apart. A pixel mixes the two around its variance linearly in variance, which gives the wanted variance exactly. Below sigma 1.25 it reads the sharp picture with 25 taps. Kawase isn't used here, since its steps differ in shape and mixing them shows.

Measured against the exact Gaussian on bars, one sigma per row: at most 5.5 of 255 off, 0.3 on average. Time at 3840x2160 on an RTX 4090, the whole window as a backdrop: 0.31 ms on Direct3D 12 and 0.29 ms on Vulkan at sigma 60, where the uniform blur takes 0.09 and 0.11 ms. A kept layer keeps its copies, so while only the shape or the reach changes just the last pass is drawn.

## 4. Text

**Pipeline per paragraph** (cache by text, font, size, width):
1. `IDWriteTextAnalyzer`: `AnalyzeScript`, `AnalyzeBidi`, `AnalyzeLineBreakpoints`. Blood must implement the COM callbacks `IDWriteTextAnalysisSource` and `IDWriteTextAnalysisSink`.
2. `IDWriteFontFallback::MapCharacters` per run of equal style gives a face and scale; split runs there.
3. `GetGlyphs`, then `GetGlyphPlacements` with natural metrics: advances, offsets, cluster map.
4. Our own line breaking, alignment, caret and hit testing from the cluster map.

Use the analyzer instead of `IDWriteTextLayout`: it maps one to one to HarfBuzz and CoreText runs, so layout and editing code stay shared. The cost is writing bidi reordering and justification ourselves. `CreateTextLayout` with a custom `IDWriteTextRenderer` (GPUI's route) is an acceptable first milestone behind the same `shape(run) -> glyphs` interface. [src: [TextAnalyzer](https://learn.microsoft.com/en-us/windows/win32/api/dwrite/nn-dwrite-idwritetextanalyzer), [FontFallback](https://learn.microsoft.com/en-us/windows/win32/api/dwrite_2/nn-dwrite_2-idwritefontfallback)]

**Rasterize one glyph:** `GetRecommendedRenderingMode` (map `OUTLINE` to `NATURAL_SYMMETRIC`), `CreateGlyphRunAnalysis` with the subpixel origin and `GRAYSCALE` or `CLEARTYPE` antialiasing, `GetAlphaTextureBounds`, `CreateAlphaTexture`. Grayscale returns 1 byte per pixel with `ALIASED_1x1`; ClearType returns 3 bytes with `CLEARTYPE_3x1`. GPUI uses exactly this sequence.

**Subpixel positions:** 4 in x, 1 in y, with baselines snapped to whole pixels (GPUI uses the same 4×1). Snap: `ix = floor(x*4 + 0.5)`, `px = ix >> 2`, `variant = ix & 3`.

**Atlas key:** `{face u32, glyph u16, size in 1/64 px u16, variant u2, mode u2, simulation/axes hash u32}`.

**Gamma and contrast.** `CreateAlphaTexture` output is raw coverage; DirectWrite's look comes from a correction that depends on text color. Port Terminal's MIT-licensed helpers [src: [dwrite_helpers.hlsl](https://github.com/microsoft/terminal/blob/main/src/renderer/atlas/dwrite_helpers.hlsl), [.cpp](https://github.com/microsoft/terminal/blob/main/src/renderer/atlas/dwrite_helpers.cpp)]:

```
k  = contrast * saturate(3 - 4*dot(rgb, (.30,.59,.11)))    // less boost for light text
a1 = a*(k+1) / (a*k+1)
f  = dot(rgb, (.25,.5,.25))                                // per channel for ClearType
a2 = a1 + a1*(1-a1)*((g.x*f + g.y)*a1 + (g.z*f + g.w))
```

- `rgb` is straight, sRGB-encoded. For gamma 1.8, `g = (0.148054421, -0.894594550, 1.47590804, -0.324668258)`. Documented defaults: grayscale contrast 1.0, ClearType contrast 0.5.
- Read the user's values from `IDWriteRenderingParams1` at startup. Chromium now honors the ClearType tuner too and moved to contrast 1.0 in Chrome 132. [src: [Chrome](https://developer.chrome.com/blog/better-text-rendering-in-chromium-based-browsers-on-windows)]

**Grayscale or ClearType?** Follow the system setting at scale below 1.5 on opaque backgrounds; grayscale otherwise and on macOS. [choice]
- ClearType needs per-channel blending. Use dual-source output in the main PSO: `SV_Target0 = premultiplied color`, `SV_Target1 = per-channel alpha`, blend `ONE, INV_SRC1_COLOR` (alpha `ONE, INV_SRC1_ALPHA`). Other kinds output `a.xxxx`, so ClearType text does not split draws. Measure its fill cost; build a plain PSO variant for grayscale mode.
- It is correct only over an opaque destination [src: [WebRender](https://github.com/servo/webrender/blob/main/webrender/doc/text-rendering.md)], so fall back to grayscale in layers and transparent windows, and under rotation.

**Color emoji.** `TranslateColorGlyphRun` splits a glyph into colored layers. Start with COLRv0: rasterize every layer with `CreateAlphaTexture`, composite on the CPU, store premultiplied BGRA. For COLRv1 walk `IDWritePaintReader` and draw its fills and gradients with the path pipeline into the atlas.
- On this machine (Windows 11 build 26300) `DWriteCreateFactory` returns an object supporting `IDWriteFactory8`, and Segoe UI Emoji has 3,487 COLRv0 and 3,487 COLRv1 base glyphs, so v0 is a complete fallback. [measured] Microsoft's reference for the paint API lists only the Windows App SDK as a requirement, so query for it at run time. [src: [color fonts](https://learn.microsoft.com/en-us/windows/win32/directwrite/color-fonts), [IDWritePaintReader](https://learn.microsoft.com/en-us/windows/windows-app-sdk/api/win32/dwrite_3/nn-dwrite_3-idwritepaintreader)]

**Atlas.** 2048×2048 pages: `R8_UNORM` for grayscale (4 MB), `B8G8R8A8_UNORM` for ClearType and color (16 MB).
- Shelf packing with heights rounded up to 4 px and 1 px padding. Glyph heights cluster, so shelves waste little and are easy to evict.
- Stamp each shelf with the last frame used. When full: evict the oldest shelf not used by the current or an in-flight frame, then add a page, up to 4 per format. If the current frame alone overflows, split the frame: submit, wait, continue.
- Upload through the ring with `CopyTextureRegion` before the pass that samples. Row pitch is aligned to 256 bytes, placement to 512.

**Scaling and large text.**
- At rest, rasterize at the exact device size.
- While a scale animates, draw from sizes quantized to steps of `2^(1/4)` with bilinear sampling, then re-rasterize when it settles. Keep shaping unhinted so advances scale linearly.
- Above about 96 device px, or under rotation, use glyph outlines (`GetGlyphRunOutline`) in the path pipeline. One 256 px glyph otherwise takes 1/64 of a page.
- Do not use distance-field fonts for body text: they round corners and lose hinting.

**Other platforms.**
- macOS: `CTFontCreateForString` for fallback, `CTLineCreateWithAttributedString` or `CTTypesetter` for shaping, `CTFontDrawGlyphs` into an 8-bit `CGBitmapContext` (BGRA for emoji) with a subpixel offset.
- Linux: `FcFontSort`/`FcFontMatch`, `hb_shape`, `FT_Load_Glyph` + `FT_Outline_Translate` + `FT_Render_Glyph`, FriBidi or our own bidi; COLRv1 through `FT_Get_Color_Glyph_Paint`. Apply our own contrast curve, since neither platform has DirectWrite's parameters.

## 5. Color

**Blend in sRGB-encoded space.** Use a `B8G8R8A8_UNORM` target and an `_UNORM` view, never `_SRGB`.
- Most software does color math directly on sRGB values; linear blending of white and black is much brighter than users are used to. [src: [Ottosson](https://bottosson.github.io/posts/colorwrong/)] AtlasEngine and GPUI also render to `B8G8R8A8_UNORM`, and WebRender assumes device-space blending.
- Practical effect: "black at 10%" looks as it does in Figma and CSS, and shadows and hover overlays copied from a design match. In linear space the same alpha looks different, and dark text on white gets thinner.
- sRGB blending darkens mixes of saturated opposites (red/green edges). Accept that for alpha; offer Oklab for gradients, where it shows most.
- Image downscaling should be done in linear light, when mipmaps are generated.

**Wide gamut and HDR, later.** Keep public colors as float RGBA with a color-space tag; pack to RGBA8 when in gamut, otherwise use a paint record. For HDR: render the UI to an `R16G16B16A16_FLOAT` layer with extended sRGB encoding, so blending stays the same, then convert in a final pass to a scRGB FP16 swapchain multiplied by `SdrWhiteLevelInNits / 80`. Microsoft recommends FP16 scRGB for general apps; it doubles bandwidth. [src: [Advanced Color](https://learn.microsoft.com/en-us/windows/win32/direct3darticles/high-dynamic-range)] An ordinary 8-bit swapchain stays correct on HDR displays, because DWM converts it.

## 6. D3D12

**Device.** Default adapter, feature level 11_0, Shader Model 6.0, resource binding tier 2 (full-heap SRVs). [src: [tiers](https://learn.microsoft.com/en-us/windows/win32/direct3d12/hardware-support)] On failure use WARP.
- **Risk:** Intel removed D3D12 from 4th-gen (Haswell) graphics drivers starting with 15.40.44.5107. Those machines get WARP. [src: [Intel](https://www.intel.com/content/www/us/en/support/articles/000057520/graphics.html)] GPUI's HD 4600 figures come from D3D11 and do not transfer.

**Root signature.** One for everything:

| Slot | Content |
|---|---|
| 0 | Root constants b0: `2/viewport`, base instance, flags, time (8 DWORDs) |
| 1–4 | Root SRVs: prims, blob, clips, transforms |
| 5 | Descriptor table: unbounded `Texture2D tex[] : register(t0, space1)` |
| static | Linear-clamp and point-clamp samplers |

Root descriptors work for structured buffers but not for textures, so per-frame buffers need no descriptor heap work. [src: [root descriptors](https://learn.microsoft.com/en-us/windows/win32/direct3d12/using-descriptors-directly-in-the-root-signature)] Use one shader-visible heap of 4,096 SRVs with a free list; free a slot only after its fence passes. Index with `NonUniformResourceIndex`. Skip `ResourceDescriptorHeap`: it needs SM 6.6 and tier 3 for no gain here.

**Swapchain.** `CreateSwapChainForHwnd` with `BGRA8_UNORM`, `BufferCount = 3`, `FLIP_SEQUENTIAL`, `SCALING_NONE`, `ALPHA_MODE_IGNORE`, `FRAME_LATENCY_WAITABLE_OBJECT`, `SetMaximumFrameLatency(1)`; also `DXGI_MWA_NO_ALT_ENTER`.
- This is Terminal's configuration. Its comments say 3 buffers keep the rate stable when 2 are locked (window moves, capture), that ignoring alpha allows independent flip, and that the DWM team asked for `FLIP_SEQUENTIAL` with `Present1` for panel self-refresh. [src: [AtlasEngine.r.cpp](https://github.com/microsoft/terminal/blob/main/src/renderer/atlas/AtlasEngine.r.cpp)]
- Transparent or Mica windows use `CreateSwapChainForComposition` with DirectComposition, premultiplied alpha, `SCALING_STRETCH` and `WS_EX_NOREDIRECTIONBITMAP`. Keep it opt-in: it always goes through composition.

**Frame loop.** Block in `MsgWaitForMultipleObjectsEx` on input, timers and cross-thread wakeups. When a window is dirty:
1. Wait on its latency object, *then* sample input and animation time, lay out and record. Waiting first gives the lowest latency. [src: [DXGI 1.3](https://learn.microsoft.com/en-us/windows/uwp/gaming/reduce-latency-with-dxgi-1-3-swap-chains)]
2. Wait for the fence of the frame slot being reused (2 frames in flight), reset its allocator, write the ring, record, execute, `Present1(1, 0)`, signal.
- The latency object is consumed by a wait. Wait only if a `Present` happened since the last wait, and leave it out of the handle array when no frame is wanted, otherwise the loop hangs or spins.
- Each window has its own object, so mixed refresh rates work. `DCompositionWaitForCompositorClock` (Windows 11) is an alternative for one shared clock. [src: [docs](https://learn.microsoft.com/en-us/windows/win32/api/dcomp/nf-dcomp-dcompositionwaitforcompositorclock)]

**Idle at 0%.** No dirty flag, no timer and no animation means no wakeup. The caret blinks with one timer and a small dirty rect. Stop on `DXGI_STATUS_OCCLUDED` or minimize; poll with `DXGI_PRESENT_TEST` every 500 ms while occluded.

**Tearing and VRR.** Leave `ALLOW_TEARING` off: a UI gains little and may tear. VRR displays need it, so expose it as a window option for game-like views, with sync interval 0. The flag must be set at creation and passed again to every `ResizeBuffers`.

**Resize.** Handle it synchronously inside `WM_SIZE` (the modal loop runs there): wait for the GPU, release back-buffer references, `ResizeBuffers` with the same flags, lay out, draw, present, return. Never draw a stale layout. `SCALING_NONE` keeps old content unstretched, so the worst case is a strip in the class background color; set that to the theme background.
- Flip-model content can still go out of sync with the window frame. [src: [Levien](https://raphlinus.github.io/rust/gui/2019/06/21/smooth-resize-test.html)] Reports conflict on `DwmFlush` and on presenting from `WM_NCCALCSIZE` with DirectComposition. Measured here at 240 Hz by reading every composed frame: waiting in `WM_SIZE` leaves a third to more than half of a drag's frames wrong, up to 17 pixels, also on the right edge. Drawing the window with its frame into an overlay leaves none.

**Dirty rects.** Ship full redraw first. Then add a union dirty rect: set it as the scissor and pass it to `Present1`. With `N` buffers, the current back buffer misses the changes of earlier frames; DXGI copies only what lies outside the new dirty rect, and every pixel inside it must be redrawn. Redrawing the whole rect from the display list satisfies this. [src: [dirty rects](https://learn.microsoft.com/en-us/windows/win32/direct3ddxgi/dxgi-1-2-presentation-improvements)] Skip `Present1` when the rect is empty. The gain is power and remote desktop, not frame rate.

**Upload ring.** One persistently mapped `UPLOAD` buffer, 4 MB, with head and tail tagged by fence value. Double it when a frame does not fit and retire the old one after its fence. Write sequentially and never read it back, since it is write-combined. Shaders read instances straight from it.

**Barriers.** `PRESENT -> RENDER_TARGET -> PRESENT` for the back buffer; atlas `PIXEL_SHADER_RESOURCE <-> COPY_DEST`, batched once per frame.

**Device removed.** Check every `Present` and `ResizeBuffers`; on `DEVICE_REMOVED`/`DEVICE_RESET` log `GetDeviceRemovedReason`, drop all GPU objects, recreate, clear the atlas and redraw. Keep CPU sources for images and paths. After 2 losses in 10 s switch to WARP. Test with `ID3D12Device5::RemoveDevice`; use DRED in debug builds. [src: [RemoveDevice](https://learn.microsoft.com/en-us/windows/win32/api/d3d12/nf-d3d12-id3d12device5-removedevice), [DRED](https://learn.microsoft.com/en-us/windows/win32/direct3d12/use-dred)]

**Shaders in the exe.** Embed DXIL as constant byte arrays and pass it to `CreateGraphicsPipelineState`. The main shader's DXIL is around 7 KB with six kinds. [measured] Create the main PSO before showing the window and the rest on first use or on a worker thread. DXIL must carry a validator hash: SDK builds use `dxil.dll`, and newer DXC versions use an internal validator. [src: [DirectX blog](https://devblogs.microsoft.com/directx/open-sourcing-dxil-validator-hash/)]

**Headless.** The same renderer draws to a committed texture, copies to a `READBACK` buffer (256-byte row pitch), waits and returns pixels. For golden tests use `EnumWarpAdapter`, which supports feature level 12_1 since Windows 10 1709. WARP output can change with Windows, so pin the redistributable WARP package (from 1.0.23) and compare with a tolerance of 2 levels. [src: [WARP](https://learn.microsoft.com/en-us/windows/win32/direct3darticles/directx-warp)] Fix the text gamma, contrast and font files in tests.

**Metal and Vulkan mapping.** Root SRVs become `setVertexBuffer`/`setFragmentBuffer` and storage buffers (or buffer device address); the texture table becomes an argument buffer and `descriptorIndexing`; pacing uses `CAMetalDisplayLink` and Wayland `wl_surface.frame` + `wp_presentation`. Dual-source blending exists in Metal and is the optional Vulkan feature `dualSrcBlend`; without it, use grayscale.

## 7. Custom shaders

**One language: HLSL, compiled at build time.** The app ships DXIL, MSL or a metallib, and SPIR-V, never a compiler. The user writes one function and the build tool adds the rest:

```hlsl
struct Params { float speed; float4 tint; };          // reflected into a Blood struct
float4 shade(ShaderIn i, Params u) { ... }            // i: local px, uv, size, scale, time; returns premultiplied sRGB
```

The wrapper adds vertex pulling, clip, AA coverage, group opacity and dithering, so custom shaders respect clips and opacity automatically. Each shader is one PSO and one draw split. `Params` go into `blob`; textures use the bindless table.

| Target | Command |
|---|---|
| Windows | `dxc -T ps_6_0 -O3 -Qstrip_debug -Fo x.dxil` |
| Vulkan | `dxc -spirv -fspv-target-env=vulkan1.2 -fvk-t-shift ...` or `[[vk::binding]]` |
| macOS | `spirv-cross --msl x.spv`, then `xcrun metal` + `metallib` on a Mac, or embed MSL source and call `newLibraryWithSource` when cross-compiling |

- The Windows SDK's `dxc.exe` (1.8.2502) **cannot emit SPIR-V** ("SPIR-V CodeGen not available"). Take DXC from its GitHub releases or the Vulkan SDK. [measured] For the Windows milestone the SDK copy is enough.
- Avoid `-fvk-use-dx-layout`, which requires scalar block layout; pad structs to 16 bytes and check reflected offsets.
- Apple's `metal-shaderconverter` runs on Windows and turns DXIL into a metallib, but the result needs macOS 14 and argument buffers tier 2. Good second option. [src: [Apple](https://developer.apple.com/metal/shader-converter)]
- [Slang](https://shader-slang.org/) targets all three and has modules, but adds a large, fast-moving dependency. Because the user only writes the `shade` body, switching later is cheap.
- In development, watch the file, run `dxc` as a child process and swap the PSO; keep the old one if compilation fails. Release builds contain none of this.

## 8. Order of work and risks

1. Device, swapchain, main PSO with rect, border and shadow, headless golden tests on WARP.
2. Text: analyzer, atlas, gamma, then ClearType.
3. Clips, layers, images, gradients.
4. Paths, backdrop blur, custom shaders.
5. Dirty rects, opaque pre-pass, HDR, only with measurements.

| Risk | How to settle it |
|---|---|
| Ubershader slow on iGPUs or WARP | Compare with split PSOs using timestamp queries at 4K on an Intel iGPU |
| Resize artifacts | Test app with all variants (§6) |
| COM callbacks from Blood (text analysis source/sink) | Spike in week one; the fallback is `IDWriteTextLayout`, which also needs a callback renderer |
| Dual-source fill cost | Same benchmark, with ClearType on and off |

## 9. How the measured values were obtained

Python and numpy on 2026-12-23, with the formulas above in float64, not on a GPU. Shadows: against a 2,000-slice integration of the exact blurred shape, on a 60×60 grid per case, using the same radius at all corners; mixed radii were checked separately on three boxes and stayed within 1.1 levels for r <= 3 sigma. Kawase: standard deviation of the impulse response, averaged over pixel phases. Ellipse: against a 20,000-point curve, up to 0.5 px from the edge. DirectWrite: `QueryInterface` on the system `dwrite.dll` and the `COLR` header of `seguiemj.ttf`. Shader: `dxc` from Windows SDK 10.0.26100.0. Not checked: GPU timings, Metal, Vulkan, resize behavior and the COLRv1 paint calls themselves.
