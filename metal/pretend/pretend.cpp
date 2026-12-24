// A Metal that runs on any PC: just enough of the Objective-C runtime, of Metal and of CAMetalLayer for the renderer in
// metal/src, with the shaders of metal/shaders compiled as C++. It's slow, exact and strict. What a Mac would crash on,
// refuse or draw wrong is written to `trouble`: an unknown method, an object used after its last release, two encoders at
// once, a texture read without `useResources`, a part outside of a texture.
//
// It shows that the renderer does what I understand Metal to want. It can't show that I understand Metal right.

#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include <algorithm>
#include <array>
#include <functional>
#include <map>
#include <set>
#include <string>
#include <vector>

typedef uint64_t u64;
typedef uint32_t u32;
typedef uint8_t u8;

static std::string trouble;
static void complain(const std::string& what) {
    if (trouble.size() < 4000) trouble += what + "\n";
}

// ---- Pixels ----

namespace pretend {

struct Pixels {
    u32 w, h, format;
    std::vector<std::vector<u8>> levels;
    bool shown = true;
    u32 wide(u32 l) const { return w >> l ? w >> l : 1; }
    u32 high(u32 l) const { return h >> l ? h >> l : 1; }
};

static u32 texel_size(u32 format) { return format == 10 ? 1 : format == 115 ? 8 : 4; }

static void load(const Pixels* t, u32 l, u32 x, u32 y, float* o) {
    const u8* p = &t->levels[l][(u64(y) * t->wide(l) + x) * texel_size(t->format)];
    if (t->format == 10) { o[0] = p[0] / 255.0f; o[1] = o[2] = 0; o[3] = 1; }
    else if (t->format == 115) { _Float16 h[4]; memcpy(h, p, 8); for (int i = 0; i < 4; i++) o[i] = h[i]; }
    else {
        for (int i = 0; i < 4; i++) o[i] = p[i] / 255.0f;
        if (t->format == 80) { float r = o[0]; o[0] = o[2]; o[2] = r; }
    }
}

static void store(Pixels* t, u32 l, u32 x, u32 y, const float* c) {
    u8* p = &t->levels[l][(u64(y) * t->wide(l) + x) * texel_size(t->format)];
    if (t->format == 115) { _Float16 h[4]; for (int i = 0; i < 4; i++) h[i] = _Float16(c[i]); memcpy(p, h, 8); return; }
    u8 b[4];
    for (int i = 0; i < 4; i++) b[i] = u8(lrintf(fminf(fmaxf(c[i], 0), 1) * 255));
    if (t->format == 10) { p[0] = b[0]; return; }
    if (t->format == 80) { u8 r = b[0]; b[0] = b[2]; b[2] = r; }
    memcpy(p, b, 4);
}

static u32 beyond_edge(long i, long n, int how) {
    if (how == 1) return u32(((i % n) + n) % n);
    if (how == 2) { long m = ((i % (2 * n)) + 2 * n) % (2 * n); return u32(m < n ? m : 2 * n - 1 - m); }
    return u32(i < 0 ? 0 : i >= n ? n - 1 : i);
}

static void bilinear(const Pixels* t, u32 l, int how, float u, float v, float* o) {
    long w = t->wide(l), h = t->high(l);
    float x = u * w - 0.5f, y = v * h - 0.5f, fx = x - floorf(x), fy = y - floorf(y);
    long ix = long(floorf(x)), iy = long(floorf(y));
    float sum[4] = {};
    for (int j = 0; j < 2; j++) for (int i = 0; i < 2; i++) {
        float c[4], k = (i ? fx : 1 - fx) * (j ? fy : 1 - fy);
        load(t, l, beyond_edge(ix + i, w, how), beyond_edge(iy + j, h, how), c);
        for (int n = 0; n < 4; n++) sum[n] += c[n] * k;
    }
    memcpy(o, sum, 16);
}

static void may_read(Pixels* t);

static void sample(Pixels* t, int how, float u, float v, float lod, float* o) {
    may_read(t);
    float most = float(t->levels.size() - 1);
    lod = fminf(fmaxf(lod, 0), most);
    u32 l = u32(lod);
    float k = lod - l;
    bilinear(t, l, how, u, v, o);
    if (k > 0) {
        float b[4];
        bilinear(t, l + 1, how, u, v, b);
        for (int i = 0; i < 4; i++) o[i] += (b[i] - o[i]) * k;
    }
}

static void read(Pixels* t, u32 x, u32 y, u32 l, float* o) {
    may_read(t);
    if (l >= t->levels.size() || x >= t->wide(l) || y >= t->high(l)) { complain("read outside of a texture"); memset(o, 0, 16); return; }
    load(t, l, x, y, o);
}

static u32 width(Pixels* t) { may_read(t); return t->w; }
static u32 height(Pixels* t) { may_read(t); return t->h; }

// Four pixels run one after the other, several times. A derivative takes what the others had for the same call the time
// before, so after a few rounds nothing changes anymore.
static std::vector<float> before[4], now[4];
static int lane;
static float derivative(float x, int bit) {
    size_t i = now[lane].size();
    now[lane].push_back(x);
    int a = lane & ~bit, b = lane | bit;
    return i < before[a].size() && i < before[b].size() ? before[b][i] - before[a][i] : 0;
}

}  // namespace pretend

// ---- The shaders ----

namespace main_shader {
#include "../shaders/common.metal"
#include "../shaders/main.metal"
}
namespace blur_shader {
#include "../shaders/common.metal"
#include "../shaders/blur.metal"
}
namespace grow_shader {
#include "../shaders/common.metal"
#include "../shaders/grow.metal"
}
#undef NEAR
namespace mips_shader {
#include "../shaders/common.metal"
#include "../shaders/mips.metal"
}
namespace rings_shader {
#include "../shaders/common.metal"
#include "../shaders/custom_head.metal"
#include "../../pictures/src/rings.hlsl"
#include "custom_tail_rings.inc"
}
#undef lerp
#undef frac
#undef ddx
#undef ddy
namespace pane_shader {
#include "../shaders/common.metal"
#include "../shaders/custom_head.metal"
#include "../../pictures/src/pane.hlsl"
#include "custom_tail_pane.inc"
}
#undef lerp
#undef frac
#undef constant
#undef device
#undef thread
#undef vertex
#undef fragment

static const char COMMON[] = {
#embed "../shaders/common.metal"
    , 0 };
static const char MAIN[] = {
#embed "../shaders/main.metal"
    , 0 };
static const char BLUR[] = {
#embed "../shaders/blur.metal"
    , 0 };
static const char GROW[] = {
#embed "../shaders/grow.metal"
    , 0 };
static const char MIPS[] = {
#embed "../shaders/mips.metal"
    , 0 };
static const char HEAD[] = {
#embed "../shaders/custom_head.metal"
    , 0 };
static const char RINGS[] = {
#embed "../../pictures/src/rings.hlsl"
    , 0 };
static const char RINGS_TAIL[] = {
#embed "custom_tail_rings.inc"
    , 0 };
static const char PANE[] = {
#embed "../../pictures/src/pane.hlsl"
    , 0 };
static const char PANE_TAIL[] = {
#embed "custom_tail_pane.inc"
    , 0 };

struct Bound { const u8* buffers[8]; pretend::Pixels* texture; };
struct At { float x, y; u32 n; };
typedef void (*VertexFn)(const Bound&, u32 v, u32 i, float* xy, u32* n);
typedef void (*FragmentFn)(const Bound&, At, float* out);

template <class F, class Q, class D, class C, class X, class S, class V>
static void run_vertex(V (*f)(u32, u32, const F&, const Q*, const D*, const C*, const X*, const S*), const Bound& b, u32 v, u32 i, float* xy, u32* n) {
    V o = f(v, i, *(const F*)b.buffers[0], (const Q*)b.buffers[1], (const D*)b.buffers[2], (const C*)b.buffers[3], (const X*)b.buffers[4], (const S*)b.buffers[5]);
    xy[0] = o.at.x; xy[1] = o.at.y; *n = o.n;
}
template <class O, class F, class Q, class D, class C, class X, class S, class V>
static void run_fragment(O (*f)(V, const F&, const Q*, const D*, const C*, const X*, const S*), const Bound& b, At at, float* out) {
    V v;
    v.at.x = at.x; v.at.y = at.y; v.at.z = 0; v.at.w = 1; v.n = at.n;
    O o = f(v, *(const F*)b.buffers[0], (const Q*)b.buffers[1], (const D*)b.buffers[2], (const C*)b.buffers[3], (const X*)b.buffers[4], (const S*)b.buffers[5]);
    memcpy(out, o.v, 16);
}
template <class V> static void run_pass_vertex(V (*f)(u32), u32 v, float* xy, u32* n) { V o = f(v); xy[0] = o.at.x; xy[1] = o.at.y; *n = 0; }
template <class O, class V, class F, class T>
static void run_pass(O (*f)(V, const F&, T), const Bound& b, At at, float* out) {
    V v;
    v.at.x = at.x; v.at.y = at.y; v.at.z = 0; v.at.w = 1;
    O o = f(v, *(const F*)b.buffers[0], T{ b.texture });
    memcpy(out, o.v, 16);
}

struct Entry { VertexFn vertex; FragmentFn fragment; };
static std::map<std::string, Entry> functions_of(const std::string& source) {
    std::string common = COMMON;
    std::map<std::string, Entry> out;
    if (source == common + MAIN) {
        out["main_vs"].vertex = [](const Bound& b, u32 v, u32 i, float* xy, u32* n) { run_vertex(main_shader::main_vs, b, v, i, xy, n); };
        out["main_ps"].fragment = [](const Bound& b, At at, float* o) { run_fragment(main_shader::main_ps, b, at, o); };
    } else if (source == common + BLUR) {
        out["pass_vs"].vertex = [](const Bound& b, u32 v, u32, float* xy, u32* n) { run_pass_vertex(blur_shader::pass_vs, v, xy, n); };
        out["blur_ps"].fragment = [](const Bound& b, At at, float* o) { run_pass(blur_shader::blur_ps, b, at, o); };
    } else if (source == common + GROW) {
        out["main_vs"].vertex = [](const Bound& b, u32 v, u32 i, float* xy, u32* n) { run_vertex(grow_shader::main_vs, b, v, i, xy, n); };
        out["grow_ps"].fragment = [](const Bound& b, At at, float* o) { run_fragment(grow_shader::grow_ps, b, at, o); };
    } else if (source == common + MIPS) {
        out["pass_vs"].vertex = [](const Bound& b, u32 v, u32, float* xy, u32* n) { run_pass_vertex(mips_shader::pass_vs, v, xy, n); };
        out["mips_ps"].fragment = [](const Bound& b, At at, float* o) { run_pass(mips_shader::mips_ps, b, at, o); };
    } else if (source == common + HEAD + RINGS + RINGS_TAIL) {
        out["main_vs"].vertex = [](const Bound& b, u32 v, u32 i, float* xy, u32* n) { run_vertex(rings_shader::main_vs, b, v, i, xy, n); };
        out["custom_ps"].fragment = [](const Bound& b, At at, float* o) { run_fragment(rings_shader::custom_ps, b, at, o); };
    } else if (source == common + HEAD + PANE + PANE_TAIL) {
        out["main_vs"].vertex = [](const Bound& b, u32 v, u32 i, float* xy, u32* n) { run_vertex(pane_shader::main_vs, b, v, i, xy, n); };
        out["custom_ps"].fragment = [](const Bound& b, At at, float* o) { run_fragment(pane_shader::custom_ps, b, at, o); };
    }
    return out;
}

// ---- Objects ----

struct Object {
    const char* kind;
    int refs = 1;
    explicit Object(const char* k);
    virtual ~Object() {}
    virtual void gone() {}
};
static std::set<Object*> living;
Object::Object(const char* k) : kind(k) { living.insert(this); }

static std::vector<std::vector<Object*>> pools;
static void let_go(Object* o) {
    if (o->refs <= 0) { complain(std::string("released too often: ") + o->kind); return; }
    if (--o->refs == 0) { living.erase(o); o->gone(); }  // The memory stays, so later use is noticed and not a crash
}
static Object* later(Object* o) {
    if (pools.empty()) complain(std::string("no pool for a ") + o->kind);
    else pools.back().push_back(o);
    return o;
}

template <class T> static T* as(Object* o, const char* where) {
    T* t = dynamic_cast<T*>(o);
    if (!t) { complain(std::string(where) + (o ? std::string(" of a ") + o->kind : " of nothing")); fprintf(stderr, "%s", trouble.c_str()); exit(3); }
    if (t->refs <= 0) complain(std::string(where) + " after the last release of a " + t->kind);
    return t;
}

struct Class : Object { std::string name; Class(const char* n) : Object("class"), name(n) {} };
struct Text : Object { std::string s; Text(const std::string& t) : Object("NSString"), s(t) {} };
struct Error : Object { std::string s; Error(const std::string& t) : Object("NSError"), s(t) {} };
struct Device : Object { Device() : Object("device") {} };
struct Queue : Object { Queue() : Object("queue") {} };
struct Buffer : Object { std::vector<u8> bytes; Buffer(u64 n) : Object("buffer"), bytes(n, 0xcd) {} };
struct Texture : Object {
    pretend::Pixels p;
    Texture(u32 w, u32 h, u32 levels, u32 format) : Object("texture") {
        p.w = w; p.h = h; p.format = format;
        // Not empty, as Metal doesn't promise it
        for (u32 l = 0; l < levels; l++) p.levels.push_back(std::vector<u8>(u64(p.wide(l)) * p.high(l) * pretend::texel_size(format), 0x55));
    }
};
struct TextureDesc : Object { u64 w = 1, h = 1, levels = 1, format = 80, storage = 0, usage = 1; TextureDesc() : Object("MTLTextureDescriptor") {} };
struct Attachment : Object {
    u64 format = 0, blend = 0, src = 1, src_a = 1, dst = 0, dst_a = 0, level = 0, load = 0, store = 0;
    Object* texture = nullptr;
    double clear[4] = { 0, 0, 0, 1 };
    Attachment() : Object("attachment") {}
};
struct Attachments : Object { Attachment* first; Attachments(Attachment* a) : Object("attachments"), first(a) {} };
struct PipelineDesc : Object {
    Object *vs = nullptr, *ps = nullptr;
    Attachment* a = new Attachment;
    Attachments* all = new Attachments(a);
    PipelineDesc() : Object("MTLRenderPipelineDescriptor") {}
    void gone() override { let_go(a); let_go(all); }
};
struct PassDesc : Object {
    Attachment* a = new Attachment;
    Attachments* all = new Attachments(a);
    PassDesc() : Object("MTLRenderPassDescriptor") {}
    void gone() override { let_go(a); let_go(all); }
};
struct Library : Object { std::map<std::string, Entry> f; Library() : Object("library") {} };
struct Function : Object { Entry e; Function(Entry x) : Object("function"), e(x) {} };
struct Pipeline : Object { Entry e; bool blend; u32 format; Pipeline() : Object("pipeline") {} };
struct Encoder;
struct Commands : Object {
    std::vector<std::function<void()>> list;
    Object* open = nullptr;
    int state = 0, asked = 0;
    bool present = false;
    Commands() : Object("command buffer") {}
    void gone() override { if (state == 0 && !list.empty()) complain("a command buffer with commands was never committed"); }
};
struct Drawable : Object { Texture* t; Drawable(Texture* x) : Object("drawable"), t(x) {} void gone() override { let_go(t); } };
struct Layer : Object { u64 format = 0; bool only = true; double w = 0, h = 0; int shown = 0; bool empty = false; Layer() : Object("CAMetalLayer") {} };

struct State {
    Bound b[2] = {};
    std::vector<u8> bytes[2];
    Pipeline* pipeline = nullptr;
    u64 scissor[4] = { 0, 0, 0, 0 };
    double view[6] = { 0, 0, 0, 0, 0, 1 };
    std::set<pretend::Pixels*> readable;
};
struct Encoder : Object {
    Commands* c;
    State s;
    Texture* target;
    u32 level;
    std::vector<Texture*> used;
    Encoder(Commands* cc) : Object("render encoder"), c(cc) {}
};
struct Copier : Object { Commands* c; Copier(Commands* cc) : Object("blit encoder"), c(cc) {} };

static std::set<pretend::Pixels*>* allowed = nullptr;
static pretend::Pixels* target_now = nullptr;
static void pretend::may_read(Pixels* t) {
    if (!allowed) return;
    if (!allowed->count(t)) complain("a shader reads a texture that wasn't announced");
}

// ---- Drawing ----

static void shade_quad(const State& s, Texture* target, u32 level, int px, int py, u32 n, const bool* covered) {
    float out[4][4];
    for (auto& r : pretend::before) r.clear();
    for (int round = 0; round < 6; round++) {
        for (int i = 0; i < 4; i++) {
            pretend::lane = i;
            pretend::now[i].clear();
            s.pipeline->e.fragment(s.b[1], At{ px + (i & 1) + 0.5f, py + (i >> 1) + 0.5f, n }, out[i]);
        }
        bool same = true;
        for (int i = 0; i < 4; i++) {
            if (pretend::now[i] != pretend::before[i]) same = false;
            pretend::before[i] = pretend::now[i];
        }
        if (same || pretend::now[0].empty()) break;
    }
    for (int i = 0; i < 4; i++) {
        if (!covered[i]) continue;
        u32 x = px + (i & 1), y = py + (i >> 1);
        for (int k = 0; k < 4; k++) if (!(out[i][k] == out[i][k])) { char b[200]; snprintf(b, 200, "not a number at %u %u, quad %u", x, y, n); complain(b); return; }
        if (s.pipeline->blend) {
            float d[4];
            pretend::load(&target->p, level, x, y, d);
            for (int k = 0; k < 4; k++) out[i][k] = out[i][k] + d[k] * (1 - (k < 3 ? out[i][3] : out[i][3]));
        }
        pretend::store(&target->p, level, x, y, out[i]);
    }
}

// With the rule for shared edges: a pixel whose middle is on one belongs to the triangle it's at the top or left of
static void triangle(const State& s, Texture* target, u32 level, const float (*v)[2], u32 n) {
    long x[3], y[3];
    for (int i = 0; i < 3; i++) {
        x[i] = lrint((v[i][0] + 1) * 0.5 * s.view[2] * 256 + s.view[0] * 256);
        y[i] = lrint((1 - v[i][1]) * 0.5 * s.view[3] * 256 + s.view[1] * 256);
    }
    long long area = (long long)(x[1] - x[0]) * (y[2] - y[0]) - (long long)(y[1] - y[0]) * (x[2] - x[0]);
    if (area == 0) return;
    if (area < 0) { std::swap(x[1], x[2]); std::swap(y[1], y[2]); }
    long l = long(s.scissor[0]), t = long(s.scissor[1]), r = l + long(s.scissor[2]), b = t + long(s.scissor[3]);
    long x0 = std::max(l, std::min({ x[0], x[1], x[2] }) >> 8), x1 = std::min(r - 1, std::max({ x[0], x[1], x[2] }) >> 8);
    long y0 = std::max(t, std::min({ y[0], y[1], y[2] }) >> 8), y1 = std::min(b - 1, std::max({ y[0], y[1], y[2] }) >> 8);
    auto inside = [&](long px, long py) {
        if (px < l || py < t || px >= r || py >= b) return false;
        long cx = px * 256 + 128, cy = py * 256 + 128;
        for (int i = 0; i < 3; i++) {
            int j = (i + 1) % 3;
            long dx = x[j] - x[i], dy = y[j] - y[i];
            long long e = (long long)dx * (cy - y[i]) - (long long)dy * (cx - x[i]);
            bool top_left = dy < 0 || (dy == 0 && dx > 0);
            if (e < 0 || (e == 0 && !top_left)) return false;
        }
        return true;
    };
    for (long py = y0 & ~1L; py <= y1; py += 2) for (long px = x0 & ~1L; px <= x1; px += 2) {
        bool covered[4] = { inside(px, py), inside(px + 1, py), inside(px, py + 1), inside(px + 1, py + 1) };
        if (covered[0] || covered[1] || covered[2] || covered[3]) shade_quad(s, target, level, int(px), int(py), n, covered);
    }
}

static void draw(State s, Texture* target, u32 level, u64 kind, u64 vertices, u64 instances) {
    allowed = &s.readable;
    target_now = &target->p;
    for (int k = 0; k < 2; k++) if (!s.bytes[k].empty()) s.b[k].buffers[0] = s.bytes[k].data();
    for (u64 i = 0; i < instances; i++) {
        std::vector<std::array<float, 2>> v(vertices);
        u32 n = 0;
        for (u64 k = 0; k < vertices; k++) s.pipeline->e.vertex(s.b[0], u32(k), u32(i), v[k].data(), &n);
        for (u64 k = 0; k + 2 < vertices; k += kind == 3 ? 3 : 1) triangle(s, target, level, (const float (*)[2])&v[k], n);
    }
    allowed = nullptr;
}

static void execute(Commands* c) {
    if (c->state != 1) return;
    c->state = 2;
    for (auto& f : c->list) f();
}
static std::vector<Commands*> waiting;
static void execute_until(Commands* c) {
    while (!waiting.empty()) {
        Commands* first = waiting.front();
        waiting.erase(waiting.begin());
        execute(first);
        let_go(first);
        if (first == c) return;
    }
}

// ---- Methods ----

typedef const char* Sel;
struct Extent { u64 x, y, z; };
struct ClearColor { double c[4]; };
struct Viewport { double v[6]; };
struct Scissor { u64 v[4]; };
struct Size { double w, h; };

static std::map<std::string, void*>& methods() { static std::map<std::string, void*> m; return m; }
struct Add { Add(const char* n, void* f) { methods()[n] = f; } };
#define JOIN2(a, b) a##b
#define JOIN(a, b) JOIN2(a, b)
#define METHOD(name, result, ...) \
    static result JOIN(method, __LINE__)(__VA_ARGS__); \
    static Add JOIN(add, __LINE__)(name, (void*)JOIN(method, __LINE__)); \
    static result JOIN(method, __LINE__)(__VA_ARGS__)
#define SELF Object *self, Sel sel

METHOD("new", Object*, SELF) {
    std::string n = as<Class>(self, sel)->name;
    if (n == "MTLTextureDescriptor") return new TextureDesc;
    if (n == "MTLRenderPipelineDescriptor") return new PipelineDesc;
    complain("new " + n);
    return nullptr;
}
METHOD("retain", Object*, SELF) { as<Object>(self, sel)->refs++; return self; }
METHOD("release", void, SELF) { let_go(self); }
METHOD("stringWithUTF8String:", Object*, SELF, const char* s) { return later(new Text(s)); }
METHOD("UTF8String", const char*, SELF) { return as<Text>(self, sel)->s.c_str(); }
METHOD("localizedDescription", Object*, SELF) { return later(new Text(as<Error>(self, sel)->s)); }
METHOD("code", int64_t, SELF) { as<Error>(self, sel); return 3; }

METHOD("newCommandQueue", Object*, SELF) { as<Device>(self, sel); return new Queue; }
METHOD("newBufferWithLength:options:", Object*, SELF, u64 n, u64 options) {
    as<Device>(self, sel);
    if (n == 0 || options != 0) complain("a buffer of no size, or with other options than shared");
    return new Buffer(n);
}
METHOD("contents", void*, SELF) { return as<Buffer>(self, sel)->bytes.data(); }
METHOD("newTextureWithDescriptor:", Object*, SELF, Object* desc) {
    as<Device>(self, sel);
    TextureDesc* d = as<TextureDesc>(desc, sel);
    if (d->w == 0 || d->h == 0 || d->w > 16384 || d->h > 16384 || d->storage != 2 || !(d->usage & 1)) complain("a texture that can't be");
    if (d->format != 10 && d->format != 70 && d->format != 80 && d->format != 115) complain("an unknown texture format");
    return new Texture(u32(d->w), u32(d->h), u32(d->levels), u32(d->format));
}
METHOD("gpuResourceID", u64, SELF) { return u64(&as<Texture>(self, sel)->p); }
METHOD("newLibraryWithSource:options:error:", Object*, SELF, Object* source, Object* options, Object** error) {
    as<Device>(self, sel);
    Library* l = new Library;
    l->f = functions_of(as<Text>(source, sel)->s);
    if (!l->f.empty()) return l;
    let_go(l);

    *error = later(new Error("not a shader the pretend Metal has"));
    return nullptr;
}
METHOD("newFunctionWithName:", Object*, SELF, Object* name) {
    Library* l = as<Library>(self, sel);
    auto i = l->f.find(as<Text>(name, sel)->s);
    return i == l->f.end() ? nullptr : new Function(i->second);
}
METHOD("newRenderPipelineStateWithDescriptor:error:", Object*, SELF, Object* desc, Object** error) {
    as<Device>(self, sel);
    PipelineDesc* d = as<PipelineDesc>(desc, sel);
    Pipeline* p = new Pipeline;
    p->e = { as<Function>(d->vs, sel)->e.vertex, as<Function>(d->ps, sel)->e.fragment };
    if (!p->e.vertex || !p->e.fragment) complain("a pipeline with the functions swapped");
    Attachment* a = d->a;
    p->blend = a->blend != 0;
    p->format = u32(a->format);
    if (a->format == 0) complain("a pipeline without a format");
    if (p->blend && !(a->src == 1 && a->src_a == 1 && a->dst == 5 && a->dst_a == 5)) complain("another way to blend");
    return p;
}

#define SET(name, member) \
    if (auto* d = dynamic_cast<name*>(self)) { d->member = value; return; }
METHOD("setPixelFormat:", void, SELF, u64 value) { SET(TextureDesc, format) SET(Attachment, format) SET(Layer, format) as<TextureDesc>(self, sel); }
METHOD("setWidth:", void, SELF, u64 value) { as<TextureDesc>(self, sel)->w = value; }
METHOD("setHeight:", void, SELF, u64 value) { as<TextureDesc>(self, sel)->h = value; }
METHOD("setMipmapLevelCount:", void, SELF, u64 value) { as<TextureDesc>(self, sel)->levels = value; }
METHOD("setStorageMode:", void, SELF, u64 value) { as<TextureDesc>(self, sel)->storage = value; }
METHOD("setUsage:", void, SELF, u64 value) { as<TextureDesc>(self, sel)->usage = value; }
METHOD("setVertexFunction:", void, SELF, Object* f) { as<PipelineDesc>(self, sel)->vs = f; }
METHOD("setFragmentFunction:", void, SELF, Object* f) { as<PipelineDesc>(self, sel)->ps = f; }
METHOD("colorAttachments", Object*, SELF) {
    if (auto* d = dynamic_cast<PipelineDesc*>(self)) return d->all;
    return as<PassDesc>(self, sel)->all;
}
METHOD("objectAtIndexedSubscript:", Object*, SELF, u64 i) {
    if (i != 0) complain("another attachment than the first");
    return as<Attachments>(self, sel)->first;
}
METHOD("setBlendingEnabled:", void, SELF, bool on) { as<Attachment>(self, sel)->blend = on; }
METHOD("setSourceRGBBlendFactor:", void, SELF, u64 value) { as<Attachment>(self, sel)->src = value; }
METHOD("setSourceAlphaBlendFactor:", void, SELF, u64 value) { as<Attachment>(self, sel)->src_a = value; }
METHOD("setDestinationRGBBlendFactor:", void, SELF, u64 value) { as<Attachment>(self, sel)->dst = value; }
METHOD("setDestinationAlphaBlendFactor:", void, SELF, u64 value) { as<Attachment>(self, sel)->dst_a = value; }

METHOD("renderPassDescriptor", Object*, SELF) { as<Class>(self, sel); return later(new PassDesc); }
METHOD("setTexture:", void, SELF, Object* t) { as<Attachment>(self, sel)->texture = as<Texture>(t, sel); }
METHOD("setLevel:", void, SELF, u64 value) { as<Attachment>(self, sel)->level = value; }
METHOD("setLoadAction:", void, SELF, u64 value) { as<Attachment>(self, sel)->load = value; }
METHOD("setStoreAction:", void, SELF, u64 value) { as<Attachment>(self, sel)->store = value; }
METHOD("setClearColor:", void, SELF, ClearColor c) { memcpy(as<Attachment>(self, sel)->clear, c.c, 32); }

METHOD("commandBuffer", Object*, SELF) { as<Queue>(self, sel); return later(new Commands); }
METHOD("commit", void, SELF) {
    Commands* c = as<Commands>(self, sel);
    if (c->open) complain("commit while an encoder is open");
    if (c->state != 0) complain("committed twice");
    c->state = 1;
    c->refs++;
    waiting.push_back(c);
}
METHOD("status", u64, SELF) {
    Commands* c = as<Commands>(self, sel);
    // Not done at once, so that a renderer that doesn't wait is noticed
    if (c->state == 1 && ++c->asked > 2) execute_until(c);
    return c->state == 2 ? 4 : c->state == 1 ? 2 : 0;
}
METHOD("waitUntilCompleted", void, SELF) {
    Commands* c = as<Commands>(self, sel);
    if (c->state == 0) complain("waiting for what wasn't committed");
    if (c->state == 1) execute_until(c);
}
METHOD("waitUntilScheduled", void, SELF) { if (as<Commands>(self, sel)->state == 0) complain("waiting for what wasn't committed"); }
METHOD("error", Object*, SELF) { as<Commands>(self, sel); return nullptr; }
METHOD("GPUStartTime", double, SELF) { as<Commands>(self, sel); return 1.0; }
METHOD("GPUEndTime", double, SELF) { as<Commands>(self, sel); return 1.002; }

METHOD("renderCommandEncoderWithDescriptor:", Object*, SELF, Object* desc) {
    Commands* c = as<Commands>(self, sel);
    if (c->open) complain("two encoders at once");
    PassDesc* d = as<PassDesc>(desc, sel);
    Encoder* e = new Encoder(c);
    c->open = e;
    e->target = as<Texture>(d->a->texture, sel);
    e->level = u32(d->a->level);
    if (d->a->store != 1) complain("a pass that isn't kept");
    if (e->level >= e->target->p.levels.size()) { complain("a level that doesn't exist"); e->level = 0; }
    Texture* t = e->target;
    u32 level = e->level;
    e->s.scissor[2] = t->p.wide(level); e->s.scissor[3] = t->p.high(level);
    e->s.view[2] = t->p.wide(level); e->s.view[3] = t->p.high(level);
    if (d->a->load == 2) {
        float color[4];
        for (int i = 0; i < 4; i++) color[i] = float(d->a->clear[i]);
        std::array<float, 4> k = { color[0], color[1], color[2], color[3] };
        c->list.push_back([=] {
            as<Texture>(t, "clearing");
            for (u32 y = 0; y < t->p.high(level); y++) for (u32 x = 0; x < t->p.wide(level); x++) pretend::store(&t->p, level, x, y, k.data());
        });
    }
    return later(e);
}
METHOD("blitCommandEncoder", Object*, SELF) {
    Commands* c = as<Commands>(self, sel);
    if (c->open) complain("two encoders at once");
    c->open = new Copier(c);
    return later(c->open);
}
METHOD("endEncoding", void, SELF) {
    Commands* c = dynamic_cast<Encoder*>(self) ? as<Encoder>(self, sel)->c : as<Copier>(self, sel)->c;
    if (c->open != self) complain("ended twice");
    c->open = nullptr;
}

static Encoder* encoder(Object* self, Sel sel) {
    Encoder* e = as<Encoder>(self, sel);
    if (e->c->open != e) complain(std::string(sel) + " after the end of the pass");
    return e;
}
METHOD("setViewport:", void, SELF, Viewport v) { memcpy(encoder(self, sel)->s.view, v.v, 48); }
METHOD("setScissorRect:", void, SELF, Scissor v) {
    Encoder* e = encoder(self, sel);
    if (v.v[0] + v.v[2] > e->target->p.wide(e->level) || v.v[1] + v.v[3] > e->target->p.high(e->level)) complain("a scissor outside of the target");
    memcpy(e->s.scissor, v.v, 32);
}
METHOD("setRenderPipelineState:", void, SELF, Object* p) {
    Encoder* e = encoder(self, sel);
    e->s.pipeline = as<Pipeline>(p, sel);
    if (e->s.pipeline->format != e->target->p.format) complain("a pipeline for another format than the target's");
}
static void bind(Encoder* e, int stage, Object* buffer, u64 offset, u64 i, Sel sel) {
    Buffer* b = as<Buffer>(buffer, sel);
    if (i < 1 || i > 5 || offset >= b->bytes.size() || offset % 256) { complain("a buffer bound wrong"); return; }
    e->s.b[stage].buffers[i] = b->bytes.data() + offset;
}
METHOD("setVertexBuffer:offset:atIndex:", void, SELF, Object* b, u64 offset, u64 i) { bind(encoder(self, sel), 0, b, offset, i, sel); }
METHOD("setFragmentBuffer:offset:atIndex:", void, SELF, Object* b, u64 offset, u64 i) { bind(encoder(self, sel), 1, b, offset, i, sel); }
METHOD("setVertexBytes:length:atIndex:", void, SELF, const u8* p, u64 n, u64 i) {
    if (i != 0 || n != 64) complain("constants of another size or place");
    encoder(self, sel)->s.bytes[0].assign(p, p + n);
}
METHOD("setFragmentBytes:length:atIndex:", void, SELF, const u8* p, u64 n, u64 i) {
    if (i != 0 || n != 64) complain("constants of another size or place");
    encoder(self, sel)->s.bytes[1].assign(p, p + n);
}
METHOD("setFragmentTexture:atIndex:", void, SELF, Object* t, u64 i) {
    Encoder* e = encoder(self, sel);
    if (i != 0) complain("a texture in another place than the first");
    Texture* x = as<Texture>(t, sel);
    if (x == e->target && e->level == 0) complain("a pass reads what it draws into");
    e->s.b[1].texture = &x->p;
    e->s.readable.insert(&x->p);
    e->used.push_back(x);
}
METHOD("useResources:count:usage:stages:", void, SELF, Object* const* list, u64 n, u64 usage, u64 stages) {
    Encoder* e = encoder(self, sel);
    if (usage != 1 || stages != 2) complain("textures announced for something else");
    for (u64 i = 0; i < n; i++) {
        Texture* x = as<Texture>(list[i], sel);
        if (x == e->target) complain("a pass reads what it draws into");
        e->s.readable.insert(&x->p);
        e->used.push_back(x);
    }
}
METHOD("drawPrimitives:vertexStart:vertexCount:instanceCount:", void, SELF, u64 kind, u64 start, u64 n, u64 count) {
    Encoder* e = encoder(self, sel);
    if (!e->s.pipeline || start != 0 || (kind != 3 && kind != 4)) { complain("a draw without what it needs"); return; }
    State s = e->s;
    Texture* t = e->target;
    u32 level = e->level;
    std::vector<Texture*> used = e->used;
    Pipeline* p = s.pipeline;
    e->c->list.push_back([=] {
        as<Texture>(t, "drawing into");
        as<Pipeline>(p, "drawing with");
        for (Texture* x : used) as<Texture>(x, "reading");
        draw(s, t, level, kind, n, count);
    });
}

METHOD("copyFromBuffer:sourceOffset:sourceBytesPerRow:sourceBytesPerImage:sourceSize:toTexture:destinationSlice:destinationLevel:destinationOrigin:",
    void, SELF, Object* from, u64 offset, u64 row, u64 image, Extent size, Object* to, u64 slice, u64 level, Extent at) {
    Copier* k = as<Copier>(self, sel);
    Buffer* b = as<Buffer>(from, sel);
    Texture* t = as<Texture>(to, sel);
    u64 texel = pretend::texel_size(t->p.format);
    if (at.x + size.x > t->p.wide(u32(level)) || at.y + size.y > t->p.high(u32(level)) || size.z != 1 || at.z != 0 || slice != 0 || image != row * size.y)
        complain("copying outside of a texture");
    if (row < size.x * texel || row % 256 || offset % 256 || offset + row * size.y > b->bytes.size()) { complain("copying from outside of a buffer"); return; }
    k->c->list.push_back([=] {
        as<Texture>(t, "copying into");
        as<Buffer>(b, "copying from");
        for (u64 y = 0; y < size.y; y++)
            memcpy(&t->p.levels[level][((at.y + y) * t->p.wide(u32(level)) + at.x) * texel], &b->bytes[offset + y * row], size.x * texel);
    });
}
METHOD("copyFromTexture:sourceSlice:sourceLevel:sourceOrigin:sourceSize:toBuffer:destinationOffset:destinationBytesPerRow:destinationBytesPerImage:",
    void, SELF, Object* from, u64 slice, u64 level, Extent at, Extent size, Object* to, u64 offset, u64 row, u64 image) {
    Copier* k = as<Copier>(self, sel);
    Buffer* b = as<Buffer>(to, sel);
    Texture* t = as<Texture>(from, sel);
    u64 texel = pretend::texel_size(t->p.format);
    if (at.x + size.x > t->p.w || at.y + size.y > t->p.h || size.z != 1 || level != 0 || slice != 0) complain("copying outside of a texture");
    if (row % 256 || offset + row * size.y > b->bytes.size() || image != row * size.y) { complain("copying to outside of a buffer"); return; }
    k->c->list.push_back([=] {
        as<Texture>(t, "copying from");
        for (u64 y = 0; y < size.y; y++) memcpy(&b->bytes[offset + y * row], &t->p.levels[0][((at.y + y) * t->p.w + at.x) * texel], size.x * texel);
    });
}

METHOD("setDevice:", void, SELF, Object* d) { as<Layer>(self, sel); as<Device>(d, sel); }
METHOD("setFramebufferOnly:", void, SELF, bool on) { as<Layer>(self, sel)->only = on; }
METHOD("setMaximumDrawableCount:", void, SELF, u64 n) { if (n != 2 && n != 3) complain("a layer has two or three drawables"); as<Layer>(self, sel); }
METHOD("setPresentsWithTransaction:", void, SELF, bool on) { as<Layer>(self, sel); }
METHOD("setDrawableSize:", void, SELF, Size s) { Layer* l = as<Layer>(self, sel); l->w = s.w; l->h = s.h; }
METHOD("nextDrawable", Object*, SELF) {
    Layer* l = as<Layer>(self, sel);
    if (l->only || l->format != 80) complain("a layer that isn't set up");
    if (l->empty || l->w < 1 || l->h < 1) return nullptr;
    l->shown++;
    return later(new Drawable(new Texture(u32(l->w), u32(l->h), 1, 80)));
}
METHOD("texture", Object*, SELF) { return as<Drawable>(self, sel)->t; }
METHOD("presentDrawable:", void, SELF, Object* d) {
    Commands* c = as<Commands>(self, sel);
    if (c->state != 0 || c->open) complain("presented too late or while encoding");
    as<Drawable>(d, sel);
}
METHOD("present", void, SELF) { as<Drawable>(self, sel); }

// ---- What Blood calls ----

extern "C" {
__attribute__((used)) void* pretend_find(Object* self, Sel sel) {
    static void* nothing = (void*)(u64(*)())[]() -> u64 { return 0; };
    if (!self) return nothing;
    auto i = methods().find(sel);
    if (i != methods().end()) return i->second;
    complain(std::string("no method ") + sel);
    return nothing;
}
void pretend_send();
static u64 pretend_class(const char* name) {
    static std::map<std::string, Class*> all;
    Class*& c = all[name];
    if (!c) { c = new Class(name); living.erase(c); }
    return u64(c);
}
static u64 pretend_sel(const char* name) {
    static std::set<std::string> all;
    return u64(all.insert(name).first->c_str());
}
static u64 pretend_push() { pools.emplace_back(); return pools.size(); }
static void pretend_pop(u64 n) {
    if (n != pools.size()) complain("pools closed in another order");
    std::vector<Object*> last = pools.back();
    pools.pop_back();
    for (Object* o : last) let_go(o);
}
static Object* pretend_device() { return new Device; }

// 0 msg, 1 class, 2 sel, 3 push, 4 pop, 5 device
u64 pretend_way(u32 i) {
    void* all[] = { (void*)pretend_send, (void*)pretend_class, (void*)pretend_sel, (void*)pretend_push, (void*)pretend_pop, (void*)pretend_device };
    return u64(all[i]);
}
u64 pretend_layer() { return u64(new Layer); }
void pretend_layer_empty(u64 layer, u32 empty) { ((Layer*)layer)->empty = empty != 0; }
void pretend_drop(u64 object) { let_go((Object*)object); }
u32 pretend_living() { return u32(living.size()); }
// What went wrong since the last call, up to `n` bytes
u32 pretend_trouble(char* to, u32 n) {
    u32 k = u32(std::min(size_t(n), trouble.size()));
    memcpy(to, trouble.data(), k);
    trouble.clear();
    return k;
}
}

// objc_msgSend: finds the method and jumps there with all arguments as they came. Windows on x86-64 only.
asm(".globl pretend_send\npretend_send:\n"
    "push %rcx\n push %rdx\n push %r8\n push %r9\n sub $104, %rsp\n"
    "movups %xmm2, 32(%rsp)\n movups %xmm3, 48(%rsp)\n"
    "call pretend_find\n"
    "movups 32(%rsp), %xmm2\n movups 48(%rsp), %xmm3\n"
    "add $104, %rsp\n pop %r9\n pop %r8\n pop %rdx\n pop %rcx\n jmp *%rax\n");
