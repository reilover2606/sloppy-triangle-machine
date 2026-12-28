// Checks recipes: what the writer refuses, each step against the same in floating point, and whether the machine's own texture, light,
// shine and bumps look the same as recipes.
#include <cmath>
#include <cstdio>
#include <functional>
#include <random>
#include <string>
#include "as_recipes.h"
#include "random_recipe.h"
#include "../engine/squeeze.h"
using namespace sloppy;

static std::vector<uint8_t> memory(32u << 20);
static int wrong = 0;
static void check(bool fine, const std::string& what) { if (!fine) { wrong++; printf("FAILED: %s\n", what.c_str()); } }
static std::mt19937 rng(1);
static double some(double from, double to) { return from + (to - from) * double(rng() % 1000001) / 1e6; }
static const uint32_t PROGRAM = 1 << 16, MATERIAL = 2 << 16, EXTRAS = 3 << 16, IMAGES = 1 << 20;
static void put(uint32_t at, uint32_t v) { memcpy(&memory[at], &v, 4); }

// through memory, as a triangle gets it
static Registers run(const std::string& text, const ShaderInputs& in, uint32_t& steps, uint32_t& looked) {
  Recipe r;
  const std::string problem = write_recipe(text, r);
  check(problem.empty(), problem + " in " + text);
  const auto b = r.bytes();
  memcpy(&memory[PROGRAM], b.data(), b.size());
  put(MATERIAL, PROGRAM); put(EXTRAS + 60, MATERIAL);
  const Shaded s(memory.data(), EXTRAS);
  Registers block, reg;
  Shader::run(s.block, s, memory.data(), in, block, block, steps, looked);
  Shader::run(s.pixel, s, memory.data(), in, block, reg, steps, looked);
  return reg;
}

static void mistakes() {
  const char* const bad[][2] = {
    {"foo r0, r1", "there's no foo"}, {"mov r8, r1", "nothing can be written"}, {"mov c0, r1", "nothing can be written"}, {"mov r0, r9", "there's no r9"}, {"mov r0.q, r1", "there's no .q"},
    {"mov r0, r1.xyq", "there's no .xyq"}, {"mov r0, r1.xyzwx", "there's no .xyzwx"}, {"add r0, r1", "takes 2 sources"}, {"mov r0, r1, r2", "takes 1 source"}, {"mov.x3 r0, r1", "there's no .x3"}, {"mov r0, 32", "too large"},
    {"mov r0, nan", "too large"}, {"mov r0, (1 2)", "three numbers"}, {"mov r0, (1 2 3", "missing"}, {"tex r0, uv", "takes a place"}, {"tex r0, uv, image4", "which image"}, {"tex r0, r1, image0, r2", "only uv"}, {"every pixel\nmov r0, r1\nevery block", "comes first"},
    {"every other", "every block, or"}, {"define a", "define NAME"}, {"mov", "a target"},
    {"mov r0.xy, 1\nadd out, r0, 1", "line 2: r0.z has nothing"}, {"mov out.xy, 1", "nothing is written to out.z"}, {"tex r0, r1, image0", "r1.x has"}, {"every block\nmov r1.x, 1\nevery pixel\nmov r1.y, 1\nmov out, r1.xyz", "line 5: r1.z"}};
  for (auto& b : bad) {
    Recipe r;
    const std::string said = write_recipe(b[0], r);
    check(said.find(b[1]) != std::string::npos, std::string("\"") + b[0] + "\" got \"" + said + "\"");
  }
  Recipe r;
  std::string many;
  for (int i = 0; i < 33; i++) many += "mov r0, " + std::to_string(i / 8.) + "\n";
  check(write_recipe(many, r).find("line 33: more than 32") == 0, "33 numbers");
  many = "";
  for (int i = 0; i < 9; i++) many += "mov r0, (1 2 " + std::to_string(i) + ")\n";
  check(write_recipe(many, r).find("line 9: more than 8") == 0, "9 times (x y z)");
  many = "";
  for (int i = 0; i < 257; i++) many += "mov out, 1\n";
  check(write_recipe(many, r) == "more than 256 steps", "257 steps");
  for (const char* t : {EVERYTHING, EVERYTHING_SLOPPIER, HATCHED}) check(write_recipe(t, r).empty(), write_recipe(t, r));
  for (const Style& s : STYLES) for (Lighting l : {Lighting::sun, Lighting::corners, Lighting::map}) for (int k = 0; k < 8; k++) {
    const std::string text = style_recipe(s.name, l, k & 1, k & 2, k & 4), problem = write_recipe(text, r);
    check(text.empty() == (s.sun_only && l != Lighting::sun), std::string("there's no ") + s.name);
    if (!text.empty()) check(problem.empty(), s.name + (": " + problem));
  }
}

// Random steps, sources, picks, signs and scales, against floating point
static void arithmetic(int rounds) {
  typedef std::function<double(const double*, const double*, const double*, int)> Sum;
  struct Kind { const char* name; int sources; double most, off; Sum sum; };     // off: how much it may be off, as a share of the result
  const Kind kinds[] = {
    {"mov", 1, 30, 0, [](auto a, auto, auto, int i) { return a[i]; }}, {"add", 2, 30, 0, [](auto a, auto b, auto, int i) { return a[i] + b[i]; }}, {"mul", 2, 8, 0, [](auto a, auto b, auto, int i) { return a[i] * b[i]; }},
    {"mad", 3, 6, 0, [](auto a, auto b, auto c, int i) { return a[i] * b[i] + c[i]; }}, {"dp3", 2, 4, 0, [](auto a, auto b, auto, int) { return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]; }},
    {"min", 2, 30, 0, [](auto a, auto b, auto, int i) { return std::min(a[i], b[i]); }}, {"max", 2, 30, 0, [](auto a, auto b, auto, int i) { return std::max(a[i], b[i]); }}, {"ge", 2, 30, 0, [](auto a, auto b, auto, int i) { return a[i] >= b[i] ? 1. : 0.; }},
    {"mix", 3, 3, 0, [](auto a, auto b, auto c, int i) { return a[i] + (b[i] - a[i]) * c[i]; }}, {"frc", 1, 30, 0, [](auto a, auto, auto, int i) { return a[i] - std::floor(a[i]); }},
    {"rcp", 1, 30, .0001, [](auto a, auto, auto, int) { return a[0] ? 1 / a[0] : 32; }}, {"rsq", 1, 30, .0001, [](auto a, auto, auto, int) { return a[0] > 0 ? 1 / std::sqrt(a[0]) : 32; }},
    {"log", 1, 30, .001, [](auto a, auto, auto, int) { return a[0] > 0 ? std::log2(a[0]) : -32; }}, {"exp", 1, 6, .005, [](auto a, auto, auto, int) { return std::exp2(a[0]); }}};
  for (int round = 0; round < rounds; round++) {
    const Kind& kind = kinds[size_t(round) % (sizeof kinds / sizeof *kinds)];
    ShaderInputs in{};
    double value[5][4];                          // color, uv, pos, in2, c5
    int* const at[4] = {in.color.v, in.uv.v, in.pos.v, in.in[2].v};
    for (int k = 0; k < 5; k++) for (int i = 0; i < 4; i++) {
      const int v = int(some(-kind.most, kind.most) * 4096) / (rng() % 3 ? 1 : 16);
      value[k][i] = v / 4096.; if (k < 4) at[k][i] = v; else put(MATERIAL + 32 + 16 * 5 + 4 * uint32_t(i), uint32_t(v));
    }
    static const char* const names[] = {"color", "uv", "pos", "in2", "c5"}, *const scales[] = {"", ".x2", ".x4", ".half"};
    const int scale = int(rng() % 4); const bool sat = rng() % 3 == 0; const unsigned mask = 1 + rng() % 15; const bool to_out = rng() % 2;
    std::string text = std::string(kind.name) + scales[scale] + (sat ? ".sat" : "") + (to_out ? " out." : " r5.");
    for (unsigned i = 0; i < 4; i++) if (mask >> i & 1) text += "xyzw"[i];
    double s[3][4] = {};
    for (int k = 0; k < kind.sources; k++) {
      if (rng() % 5 == 0) {
        const double n = std::round(some(-kind.most, kind.most) * 100) / 100; char b[32]; snprintf(b, sizeof b, ", %.2f", n); text += b;
        for (double& x : s[k]) x = std::lround(float(n) * 4096) / 4096.;
      } else {
        const int from = int(rng() % 5); const bool minus = rng() % 2; const size_t picks = rng() % 5;
        text += std::string(", ") + (minus ? "-" : "") + names[from] + (picks ? "." : "");
        int turn[4] = {0, 1, 2, 3};
        for (size_t i = 0; i < picks; i++) { const int p = int(rng() % 4); text += "xyzw"[p]; for (size_t j = i; j < 4; j++) turn[j] = p; }
        for (int i = 0; i < 4; i++) s[k][i] = (minus ? -1 : 1) * value[from][turn[i]];
      }
    }
    if (!to_out || (mask & 7) != 7) { text += "\nmov out."; for (unsigned i = 0; i < 3; i++) if (!to_out || !(mask >> i & 1)) text += "xyz"[i]; text += ", 0"; }
    uint32_t steps = 0, looked = 0;
    const Registers got = run(text, in, steps, looked);
    for (int i = 0; i < 4; i++) {
      const double by = scale == 3 ? .5 : 1 << scale, sum = kind.sum(s[0], s[1], s[2], i), exact = kind.off ? std::min(32., std::max(-32., sum)) : sum;      // the others only have limits in the end
      double want = std::min(32., std::max(-32., exact * by));
      if (sat) want = std::min(1., std::max(0., want));
      const double have = got.r[to_out ? 8 : 5].v[i] / 4096., slack = by * (1.01 / 4096 + kind.off * std::abs(exact) + (std::string(kind.name) == "log" ? .01 : std::string(kind.name) == "exp" ? .01 * exact : 0)) + 1.01 / 4096;
      if (mask >> i & 1 ? std::abs(have - want) > slack : have != 0) { check(false, text + ": " + std::to_string(have) + " and not " + std::to_string(mask >> i & 1 ? want : 0)); break; }
    }
    if (wrong > 5) return;
  }
}

// a texture with all its sizes, that changes slowly enough to compare. how: 0 colors, 1 with holes, 2 with glow
static uint32_t image(uint32_t at, uint32_t smaller, int how, float most = 255) {
  const double a = some(0, 6), b = some(0, 6), c = some(0, 6);
  const int p = int(1 + rng() % 2), q = int(1 + rng() % 2);
  for (uint32_t l = 0; l < 9 - smaller; l++) for (uint32_t side = 1024 >> smaller >> l, y = 0; y < side; y++) for (uint32_t x = 0; x < side; x++) {
    const double s = 6.283185 * (x + .5) / side, t = 6.283185 * (y + .5) / side;
    auto wave = [&](double by) { return uint32_t((.5 + .25 * std::sin(p * s + by) + .25 * std::cos(q * t + by)) * most); };
    const bool other = how && std::sin(s) * std::sin(t) > .3;
    put(at + sloppy_texel(smaller, l, x, y), wave(a) << 16 | wave(b) << 8 | wave(c) | (other ? how == 1 ? 0u : 0xfe000000u : 0xff000000u));
  }
  return sloppy_texture(at, smaller);
}

static void same_look(int rounds) {
  const int W = 128, H = 96;
  double worst = 0, all = 0; int edges = 0, pixels = 0;
  static const char* const names[] = {"plain", "metal", "gloss", "bumps"};
  for (int round = 0; round < rounds; round++) {
    const int kind = round % 4, how = round / 4 % 3; const bool wide = round / 12 % 2, block = round / 24 % 2;
    const uint32_t smaller = 2 + rng() % 3, own = image(IMAGES, smaller, how), size = kind == 3 ? smaller : 3 + rng() % 2, other = image(IMAGES + (6u << 20), size, 0);
    sloppy_look look{};
    look.texture = own; look.how = (how == 1 ? SLOPPY_SEE_THROUGH : how == 2 ? SLOPPY_GLOW : 0) | SLOPPY_SUNLIT(rng() % 32, rng() % 32, rng() % 32);
    // shine and bumps are blended evenly on screen by the machine, but not by recipes, so only what has neither gets to lie at an angle
    const bool deep = rng() % 2; const uint16_t far = uint16_t(8000 + rng() % 40000);
    if (deep) look.how |= SLOPPY_PERSPECTIVE;
    // up to white: the machine cuts colors off there before the light comes, and recipes don't
    auto tone = [] { return uint8_t(40 + rng() % 89); };
    sloppy_corner c[3];
    for (int k = 0; k < 3; k++) {
      static const int X[3] = {8, 120, 60}, Y[3] = {6, 20, 90};
      c[k] = {int16_t((X[k] + int(rng() % 9) - 4) * 16), int16_t((Y[k] + int(rng() % 9) - 4) * 16), deep && !kind ? uint16_t(8000 + rng() % 40000) : far, tone(), tone(), tone(), 0, 0};
      const int texels = (1024 >> smaller) * 16;
      c[k].u = uint16_t(X[k] * texels / 128 + int(rng() % 200)); c[k].v = uint16_t(Y[k] * texels / 128 + int(rng() % 200));
    }
    if (kind == 1 || kind == 2) look.light = sloppy_shine(IMAGES + (6u << 20), size, kind == 1);
    if (kind == 3) look.light = sloppy_bumps(other);
    if (kind) { auto one = [&] { return uint32_t(200 + rng() % 600); }; look.light_u = sloppy_places(one(), one(), one()); look.light_v = sloppy_places(one(), one(), one()); }
    const uint32_t list = 64;
    sloppy_put_look(&memory[list], 64, c, &look);
    Config config; config.textures = 1; config.smooth = true; config.wide = wide; config.squares = wide && rng() % 2;
    if (block) { config.budget = 16; config.coarse = config.coarse_light = true; }
    if (rng() % 2) {                             // everything in the sun's shadow, so it shows how much of the light is the sun's
      config.sun.on = true; config.sun.shift = 16; config.sun.base = 28u << 20; config.sun.place[0][3] = W * 8; config.sun.place[1][3] = H * 8;
      memset(&memory[28u << 20], 255, 512 * H);
    }
    Golden fixed(W, H, 2), cooked(W, H, 2);
    fixed.memory = cooked.memory = memory.data();
    fixed.draw(triangle_at(&memory[list]), config);
    AsRecipes(memory.data(), 24u << 20).rewrite(list, 1, config.squares);
    cooked.draw(triangle_at(&memory[list]), config);
    const auto a = fixed.finish(), b = cooked.finish();
    double sum = 0, light = 0; int most = 0, n = 0, missing = 0;
    for (size_t p = 0; p < a.size(); p++) {
      if (!a[p].back != !b[p].back) { missing++; continue; }
      if (a[p].back) continue;
      const int d = std::max({std::abs(a[p].r - b[p].r), std::abs(a[p].g - b[p].g), std::abs(a[p].b - b[p].b)});
      sum += d; light += a[p].g; n++; most = std::max(most, d);
    }
    // the machine rounds down after each of its steps, so it's a little darker. With blocks, it also takes the texture once for each, and recipes for each pixel
    char what[160]; snprintf(what, sizeof what, "%s%s%s%s: %d pixels, %.2f off on average, %d at most, %d only in one, %.0f bright", names[kind], how == 1 ? " with holes" : how == 2 ? " that glows" : "", wide ? ", wide" : "", block ? ", blocks" : "", n, n ? sum / n : 0, most, missing, light / n);
    const bool fine = n > 1000 && light / n > (config.sun.on ? .3 : 4) && sum / n < (block ? 7 : 4) && (block || most <= 12) && missing <= (how == 1 ? n / (block ? 8 : 50) : 0);
    check(fine, what);
    if (getenv("SHOW")) printf("%s\n", what);
    if (!block) worst = std::max(worst, sum / n);
    all += sum; pixels += n; edges += missing;
    if (wrong > 8) return;
  }
  printf("fixed and as recipes: %d triangles, %.2f of 255 off on average, %.2f for the worst with a color for each pixel\n", rounds, all / pixels, worst);
}

// What's for each block runs once for it, and what's for each pixel starts from there
static void blocks() {
  const int W = 64, H = 64;
  auto draw = [&](const std::string& text, int budget, uint32_t& steps) {
    Recipe r; check(write_recipe(text, r).empty(), text);
    const auto b = r.bytes();
    memcpy(&memory[PROGRAM], b.data(), b.size()); put(MATERIAL, PROGRAM); put(EXTRAS + 60, MATERIAL);
    sloppy_look look{}; look.light = EXTRAS | 15u; look.texture = image(IMAGES, 4, 0);
    const sloppy_corner c[3] = {{0, 0, 9000, 128, 128, 128, 0, 0}, {2000, 0, 9000, 128, 128, 128, 0, 0}, {0, 2000, 9000, 128, 128, 128, 0, 0}};
    sloppy_put_look(&memory[64], 64, c, &look);
    Config config; config.budget = budget; config.coarse = budget > 0;
    Golden g(W, H, 2); g.memory = memory.data(); g.draw(triangle_at(&memory[64]), config); steps = g.n.steps;
    return g.finish();
  };
  uint32_t one, two, three;
  const std::string tail = "add out.xyz, r1, .1\n";
  const auto all = draw("mov r1, pos\n" + tail, 0, one), same = draw("every block\nmov r1, pos\nevery pixel\n" + tail, 0, two), coarse = draw("every block\nmov r1, pos\nevery pixel\n" + tail, 32, three);
  check(all == same, "without blocks, what's for a block runs for each pixel");
  check(one == two && three * 100 > one * 55 && three * 100 < one * 70, "steps with blocks of 2x2: " + std::to_string(three) + " of " + std::to_string(one));
  int wrong_ones = 0;
  for (int y = 0; y < 48; y++) for (int x = 0; x < 48; x++) if (x + y < 90) wrong_ones += !(coarse[size_t(y * W + x)] == all[size_t(y / 2 * 2 * W + x / 2 * 2)]);
  check(!wrong_ones, std::to_string(wrong_ones) + " pixels don't have what their block's first one left");
}

// The writer puts steps in a better order. What comes out has to stay the same, to the last bit, and it mustn't take longer
static void order(int rounds) {
  int moved = 0; double before = 0, after = 0;
  auto clocks = [](const std::vector<uint64_t>& steps) {
    int sum = 0;
    for (uint64_t s : steps) { const bool tex = Step(s & 15) == Step::tex; sum += s >> (tex ? 46 : 60) & 1 ? 5 : tex ? 60 : 14; }
    return sum;
  };
  for (int round = 0; round < rounds; round++) {
    const std::string text = random_recipe(rng, 2 + int(rng() % 40));
    Recipe r[2];
    if (!write_recipe(text, r[0], false).empty() || !write_recipe(text, r[1]).empty()) continue;
    for (int k = 0; k < 32; k++) put(MATERIAL + 32 + 4 * uint32_t(k), uint32_t(int(some(-8, 8) * 4096)));
    for (uint32_t k = 0; k < 3; k++) put(MATERIAL + 4 + 4 * k, sloppy_texture(IMAGES + (k % 2) * (6u << 20), 3));
    ShaderInputs in{};
    in.u = int(some(0, 2000)); in.v = int(some(0, 2000)); in.smaller = 3; in.halvings = 3 + int(rng() % 4); in.glow = rng() % 2;
    for (Four* f : {&in.color, &in.uv, &in.pos, &in.in[0], &in.in[1], &in.in[2], &in.in[3]}) for (int& v : f->v) v = int(some(-2, 2) * 4096);
    Registers got[2]; bool there[2];
    for (int k = 0; k < 2; k++) {
      const auto b = r[k].bytes(); uint32_t steps = 0, looked = 0;
      memcpy(&memory[PROGRAM], b.data(), b.size()); put(MATERIAL, PROGRAM); put(EXTRAS + 60, MATERIAL);
      const Shaded s(memory.data(), EXTRAS);
      Registers block;
      Shader::run(s.block, s, memory.data(), in, block, block, steps, looked);
      got[k].gone = block.gone;
      Shader::run(s.pixel, s, memory.data(), in, block, got[k], steps, looked);
      there[k] = !got[k].gone;
    }
    bool same = there[0] == there[1];
    for (int i = 0; i < 4 && there[0]; i++) same = same && (i == 3 && !r[0].own_sun ? true : got[0].r[8].v[i] == got[1].r[8].v[i]);
    const int a = clocks(r[0].block) + clocks(r[0].pixel), b = clocks(r[1].block) + clocks(r[1].pixel);
    check(same, "in a better order something else comes out of " + text);
    check(b <= a, "a better order takes longer: " + std::to_string(b) + " and not " + std::to_string(a) + " in " + text);
    moved += r[0].block != r[1].block || r[0].pixel != r[1].pixel; before += a; after += b;
    if (wrong > 5) return;
  }
  printf("order: %d of %d recipes changed, and a thread takes %.1f%% less time\n", moved, rounds, 100 * (1 - after / before));
  check(moved * 2 > rounds, "hardly any recipe was put in a better order");
}

int main() {
  mistakes();
  arithmetic(140000);
  blocks();
  same_look(240);
  order(20000);
  if (wrong) { printf("FAILED\n"); return 1; }
  printf("recipes: all fine\n");
}
