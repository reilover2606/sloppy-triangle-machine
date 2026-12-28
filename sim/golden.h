// The answer key: a whole-number model of the machine, written straight from
// the formulas instead of the circuit. Every pixel works out its own edge
// values from the corners; nothing is stepped, queued or shared.
#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <functional>
#include <memory>
#include <vector>
#include "textures.h"
#include "recipe.h"

// x, y in 1/16 pixel; u, v in 1/16 texel. texture: 0 for the frame's, or as in texture_unit.
struct Tri { int x[3], y[3], z[3]; uint8_t c[3][3]; int u[3] = {}, v[3] = {}; uint32_t texture = 0; bool perspective = false, holes = false, fine = false, glow = false; bool shadow = false, adds = false, own_part = false; int opacity = 0, surface = 0;      // opacity: of glass, in 1/256, or 0 for solid; shadow: glass that a pixel has only once; surface: a number from 0 to 15, for outlines
             uint32_t light = 0; int lu = 0, lv = 0; int sun[3] = {}; };      // light: 0 for none, or as in texture_unit; with shine (bit 4) lu and lv have 10 bits for each corner
// Bytes 50 and 51 of a triangle
inline uint16_t sun_bits(const Tri& t) { return uint16_t(t.shadow | (t.opacity ? t.adds << 1 | t.own_part << 2 : t.sun[0] << 1 | t.sun[1] << 6 | t.sun[2] << 11)); }
// Shadows from a map, see shadow_place.v. place: across, down, start and eye, for each of right, down and near.
struct Sun { bool on = false, map = false; int soft = 0, shift = 15, slack = 0, slack_far = 0; uint32_t base = 0; int place[3][4] = {}; };
struct Config {
  Sun sun;
  int budget = 0; bool lod = false, coarse = false, soft = false, coarse_light = false; int shade_clocks = 1, textures = 0;
  bool smooth = false; int flatten = 0, bands = 0;       // blend textures; how many sizes smaller; lowest bits of light to drop
  int far[3] = {65535, 65535, 65535};                    // depths from which on blocks may be 2x2, 4x4, 8x8
  bool ink = false; int ink_color = 0, ink_from = 0, ink_thick = 65535;      // outlines: from this depth on, twice as thick from that one on
  int wobble = 0, phase = 0, paper = 0, fade = 0, paper_color = 0xf0e8d8;                  // how far corners sway, and where they are in it; grain and fading of the paper
  // wide: colors have 10 bits inside, where 510 is white, so light can go on past it.
  // squares: what's added or blended is squared first, which is close to amounts of light.
  // graded: at the end all but lines and paper is looked up in a table in memory, see color_table.v
  // grade: something else in its place, that isn't in the circuit
  bool wide = false, squares = false, graded = false;
  // mixing: a see-through layer is what it adds and how much it hides, so light can be added, recipes say how much each pixel hides, and two
  // layers become one without losing anything. Off is how it was before that, only for comparing: the circuit always does it
  bool mixing = true;
  uint32_t table = 0;
  const std::function<void(const int*, uint8_t*)>* grade = nullptr;
};
struct Pixel { uint8_t r, g, b; uint16_t back; bool operator==(const Pixel& o) const {
  return r == o.r && g == o.g && b == o.b && back == o.back; } };
struct Counts { uint32_t triangles = 0, tiles = 0, ztests = 0, colors = 0, solid = 0, layers = 0, merged = 0, lights = 0; uint32_t steps = 0, lookups = 0, cooked = 0; };      // of recipes, and pixels made by them

inline int64_t isqrt(int64_t v) {
  int64_t r = 0;
  for (int64_t b = int64_t(1) << 31; b; b >>= 1) if ((r + b) * (r + b) <= v) r += b;
  return r;
}
// About 2^n / d and 16 times the square root of v, from tables: see quick_recip.v and quick_root.v
inline int highest_bit(uint64_t v) { int top = 0; while (v >> top > 1) top++; return top; }
inline int64_t golden_recip(uint64_t d, int n) {
  const int top = highest_bit(d);
  const int64_t rest = int64_t((unsigned __int128)d << 40 >> top >> 19) & 0x1fffff, i = 512 + (rest >> 12);
  auto at = [](int64_t x) { return ((int64_t(1) << 31) / x + 1) / 2; };
  return (at(i) - ((at(i) - at(i + 1)) * (rest & 4095) >> 12)) << (n - top) >> 21;
}
inline int64_t golden_root(uint64_t v) {
  const int top = highest_bit(v);
  const int64_t rest = int64_t((unsigned __int128)v << 40 >> top >> 20) & 0xfffff, i = 256 + (rest >> 12);
  auto at = [&](int64_t x) { return isqrt(x << (32 + top % 2)); };
  return (at(i) + ((at(i + 1) - at(i)) * (rest & 4095) >> 12)) * 2 >> (17 - top / 2);
}
inline int floordiv(int a, int b) { return a >= 0 ? a / b : -((-a + b - 1) / b); }
inline int golden_level(const Config& c, const int err[3], int scale, int dist) {
  if (c.lod && c.budget) for (int l = 0; l < 3; l++) if (int64_t(err[l]) * scale <= int64_t(c.budget) * dist) return l;
  return 3;
}
// one edge's coverage, 0 to 256
inline int golden_ramp(int64_t e, int64_t band) {
  int64_t m = e < 0 ? -e : e;
  if (2 * m >= band) return e < 0 ? 0 : 256;
  int64_t d = int64_t((unsigned __int128)m * golden_recip(uint64_t(band), 32) >> 24);
  return int(e < 0 ? 128 - d : 128 + d);
}

// a logarithm in steps of 1/8
inline int golden_log(uint64_t v) {
  int top = 0;
  while (v >> top > 1) top++;
  return top * 8 + int((v << 3 >> top) & 7);
}

// A wave from -64 to 63 and back again, 256 steps long.
inline int golden_wave(int t) { t &= 255; return (t < 128 ? t : 255 - t) - 64; }
// Where a corner ends up. It depends on nothing but the place, so what touches stays together.
inline void golden_wobble(const Config& c, int& x, int& y) {
  if (!c.wobble || x < -16384 || x > 16383 || y < -16384 || y > 16383) return;
  const int dx = golden_wave((y >> 3) + (x >> 5) + c.phase) + (golden_wave((x >> 1) + (y >> 2) + 3 * c.phase) >> 1);
  const int dy = golden_wave((x >> 3) - (y >> 4) + 2 * c.phase + 85) + (golden_wave((y >> 1) - (x >> 2) + 5 * c.phase) >> 1);
  x += dx * c.wobble >> 5; y += dy * c.wobble >> 5;
}
// The paper: 64x64 dents from 0 to 15, repeated.
struct Paper {
  uint8_t dent[64][64];
  static int noise(int x, int y) { uint32_t v = uint32_t((x & 63) * 1619 + (y & 63) * 31337 + 6971) & 0xffff; v = (v ^ v >> 7) * 40503 & 0xffff; v = (v ^ v >> 9) * 30011 & 0xffff; return int(v >> 12); }
  static int height(int x, int y) {
    int s = 0;
    for (int j = 0; j < 3; j++) for (int i = 0; i < 3; i++) s += noise(x + i, y + j);
    for (int j = -1; j < 4; j++) for (int i = -1; i < 4; i++) s += noise(x + i, y + j);
    return s;
  }
  Paper() { for (int y = 0; y < 64; y++) for (int x = 0; x < 64; x++) dent[y][x] = uint8_t(std::min(15, std::max(0, 7 + (height(x + 1, y + 1) - height(x, y)) / 6))); }
};

class Golden {
 public:
  struct Layer { int z, cov; uint16_t c[3]; uint8_t surface = 0; bool line = false, glass = false, shadow = false; uint8_t sun = 0; bool mixed = false; };      // mixed: c is what it adds, already times its part
  // times a part of 256. With squares it's the light that is multiplied, so the color by the root
  static int times(int c, int part, bool squares) { return (c * (squares ? int(isqrt(part * 256)) : part) + 128) >> 8; }
  // added up; with squares about the root of both squares together, as for gloss
  static uint16_t with(int a, int b, int top, bool squares) { return uint16_t(std::min(top, squares ? std::max({a, b, a - a / 8 + b / 2, b - b / 8 + a / 2}) : a + b)); }
  int W, H; size_t K; Counts n; const Textures* art;
  // what recipes were asked for, and what came out: {there's nothing, the sun's share of the light or how much it hides (8 bits), blue, green, red}. For sim/kitchen.cpp
  struct Job { int x, y, z, u, v, wa, wb, pa, pb, smaller, block_size, size, block, tile; bool wide, glow; uint64_t want; };
  std::vector<Job>* jobs = nullptr;
  const uint8_t* memory = nullptr;          // where triangles with their own texture find it
  Golden(int w, int h, size_t k, const Textures* a = nullptr) : W(w), H(h), K(k), art(a), solid(w * h), layers(w * h) {}

  void settings(const Config& cfg) { style = cfg; }      // for a frame that may stay empty; draw does this too
  void draw(const Tri& as_sent, const Config& cfg) {
    Tri t = as_sent;
    for (int k = 0; k < 3; k++) golden_wobble(cfg, t.x[k], t.y[k]);
    style = cfg;
    n.triangles++;
    const int one = cfg.wide ? 2 : 1, top = cfg.wide ? 1023 : 255;
    const int64_t HOLE = int64_t(1) << 40, GLOW = int64_t(1) << 41;          // kept has 10 bits for each channel, and these
    const bool soft = cfg.soft && cfg.budget;
    const int most = cfg.budget >= 96 ? 3 : cfg.budget >= 48 ? 2 : cfg.budget >= 16 ? 1 : 0;      // blocks are 1 << this wide
    const int most_color = cfg.coarse && !t.fine ? most : 0, most_light = cfg.coarse_light ? most : 0, flatten = t.fine ? 0 : cfg.flatten;
    auto edge = [&](int a, int b, int64_t px, int64_t py) {
      return int64_t(t.x[b] - t.x[a]) * (py - t.y[a]) - int64_t(t.y[b] - t.y[a]) * (px - t.x[a]); };
    const int64_t area = edge(0, 1, t.x[2], t.y[2]);
    if (area <= 0) return;
    const int pad = soft ? (cfg.budget + 1) / 2 : 0;
    const int x0 = std::max(0, floordiv(*std::min_element(t.x, t.x + 3) - pad - 8 + 15, 16));
    const int y0 = std::max(0, floordiv(*std::min_element(t.y, t.y + 3) - pad - 8 + 15, 16));
    const int x1 = std::min(W - 1, floordiv(*std::max_element(t.x, t.x + 3) + pad - 8, 16));
    const int y1 = std::min(H - 1, floordiv(*std::max_element(t.y, t.y + 3) + pad - 8, 16));
    if (x0 > x1 || y0 > y1) return;
    n.tiles += (x1 / 8 - x0 / 8 + 1) * (y1 / 8 - y0 / 8 + 1);
    int64_t band[3]; bool owns[3];
    for (int k = 0; k < 3; k++) {
      const int64_t dx = t.x[(k + 1) % 3] - t.x[k], dy = t.y[(k + 1) % 3] - t.y[k];
      owns[k] = dy < 0 || (dy == 0 && dx < 0);
      band[k] = std::max<int64_t>(1, golden_root(uint64_t(dx * dx + dy * dy)) * cfg.budget / 16);
    }
    const int64_t recip = golden_recip(uint64_t(area), 40);
    auto share = [&](int64_t e) { return e <= 0 ? int64_t(0) : e >= area ? int64_t(65536)
                                       : int64_t((unsigned __int128)e * recip >> 24); };
    const int64_t flat = int64_t(t.u[1] - t.u[0]) * (t.v[2] - t.v[0]) - int64_t(t.v[1] - t.v[0]) * (t.u[2] - t.u[0]);
    const int smaller = t.texture & 15, count = t.texture ? 1 : cfg.textures;
    const int even_shrink = std::min(8 - smaller, golden_shrink(flat, area));
    const int steps = golden_log(flat < 0 ? -flat : flat) - golden_log(area) + golden_log(t.z[0]) + golden_log(t.z[1]) + golden_log(t.z[2]);
    // Colors last only as long as one triangle in one tile. The first pixel there that can be
    // seen decides how large the blocks are, and the first in each block what all of it uses.
    struct Shared { int64_t color = -1; int light = -1, level = -1, u, v; };
    struct Tile { int coarse = -1; Shared color[16], light[16]; };
    const int across = x1 / 8 - x0 / 8 + 1;
    std::vector<Tile> shared(across * (y1 / 8 - y0 / 8 + 1));
    // or a recipe in place of all that: see engine/recipe.h
    std::unique_ptr<Shaded> recipe;
    if ((t.light & 31) == 15) { if (cfg.sun.map) t.light = 0; else recipe.reset(new Shaded(memory, t.light & ~63u)); }      // a shadow map has no colors
    std::vector<Registers> kept_by(recipe && most_color ? shared.size() * 16 : 0);
    for (int y = y0; y <= y1; y++) for (int x = x0; x <= x1; x++) {
      const int64_t e0 = edge(0, 1, x * 16 + 8, y * 16 + 8), e1 = edge(1, 2, x * 16 + 8, y * 16 + 8),
                    e2 = edge(2, 0, x * 16 + 8, y * 16 + 8);
      int cov = 256;
      if (soft && !t.opacity) cov = int(int64_t(golden_ramp(e0, band[0])) * golden_ramp(e1, band[1]) * golden_ramp(e2, band[2]) >> 16);
      else if (!(e0 > 0 || (!e0 && owns[0])) || !(e1 > 0 || (!e1 && owns[1])) || !(e2 > 0 || (!e2 && owns[2]))) continue;
      if (!cov) continue;
      if (t.opacity) cov = t.opacity;
      n.ztests++;
      const int64_t wa = share(e1), wb = std::min(share(e2), 65536 - wa), wc = 65536 - wa - wb;
      auto mix = [&](int a, int b, int c) { return int((a * wa + b * wb + c * wc) >> 16); };
      const int z = mix(t.z[0], t.z[1], t.z[2]);
      Layer& s = solid[y * W + x];
      if (z <= s.z) continue;
      Tile& tile = shared[(y / 8 - y0 / 8) * across + x / 8 - x0 / 8];
      if (tile.coarse < 0) tile.coarse = (z <= cfg.far[0]) + (z <= cfg.far[0] && z <= cfg.far[1]) + (z <= cfg.far[0] && z <= cfg.far[1] && z <= cfg.far[2]);
      const int rate = std::min(most_color, tile.coarse), light_rate = std::min(most_light, tile.coarse);
      Shared alone, alone_light;
      auto block = [&](int r) { return (y % 8 >> r) * 4 + (x % 8 >> r); };
      Shared& own = rate ? tile.color[block(rate)] : alone;
      Shared& lamp = light_rate ? tile.light[block(light_rate)] : alone_light;
      int64_t kept = own.color;
      int recipe_sun = 0, hides = 0;
      int u = mix(t.u[0], t.u[1], t.u[2]), v = mix(t.v[0], t.v[1], t.v[2]);
      uint64_t zs = 0;
      if (t.perspective) {                        // u*z over z, both blended
        const uint64_t w[3] = {uint64_t(wa), uint64_t(wb), uint64_t(wc)};
        uint64_t uz = 0, vz = 0;
        for (int q = 0; q < 3; q++) { const uint64_t s = w[q] * t.z[q]; uz += s * t.u[q]; vz += s * t.v[q]; zs += s; }
        u = int(uz / zs); v = int(vz / zs);
      }
      // between four texels of one size of a texture, which a block shares
      auto between = [&](Shared& q, bool chosen, uint32_t start, bool squeezed, int size, int pu, int pv, int out[3]) {
        if (!chosen) { q.u = pu >> 8; q.v = pv >> 8; }
        auto past = [](int d) { return std::min(256, std::max(0, d)); };
        const int fu = past(pu - q.u * 256), fv = past(pv - q.v * 256), side = 1024 >> size;
        uint32_t s[4];
        for (int k = 0; k < 4; k++) s[k] = (squeezed ? squeezed_texel : texture_texel)(memory, start, size, (q.u + k % 2) & (side - 1), (q.v + k / 2) & (side - 1));
        for (int i = 0; i < 3; i++) {
          auto of = [&](int k) { return int(s[k] >> (16 - 8 * i) & 255); };
          out[i] = ((of(0) * (256 - fu) + of(1) * fu) * (256 - fv) + (of(2) * (256 - fu) + of(3) * fu) * fv) >> 16;
        }
        return s[(fv >= 128) * 2 + (fu >= 128)];
      };
      auto size_for = [&](int rate) {
        int shrink = even_shrink;
        if (t.perspective) {
          const int here = steps + 3 * 16 * 8 - 3 * golden_log(zs);
          shrink = std::min(8, here < 0 ? 0 : here / 16);
        }
        return std::min(8 - smaller, shrink + rate + std::min(flatten, tile.coarse));
      };
      auto size_here = [&] { return size_for(rate); };
      if (recipe) {
        ShaderInputs in;
        in.u = u; in.v = v; in.smaller = smaller; in.glow = t.glow;
        const int side = 1024 >> smaller;
        in.uv = {{Shader::keep(int64_t(u) * 256 / side), Shader::keep(int64_t(v) * 256 / side), 0, 0}};
        for (int i = 0; i < 3; i++) in.color.v[i] = int((t.c[0][i] * wa + t.c[1][i] * wb + t.c[2][i] * wc) >> 11);
        in.color.v[3] = t.opacity ? 0 : int((t.sun[0] * wa + t.sun[1] * wb + t.sun[2] * wc) >> 9);
        in.pos = {{x * 64 + 32, y * 64 + 32, z >> 4, 4096}};
        int64_t part[3] = {wa, wb, wc};           // of each corner, right for the distance
        if (t.perspective) {
          part[0] = int64_t((uint64_t(wa) * t.z[0] << 16) / zs); part[1] = int64_t((uint64_t(wb) * t.z[1] << 16) / zs); part[2] = 65536 - part[0] - part[1];
        }
        for (int i = 0; i < 16; i++) { int64_t sum = 0; for (int q = 0; q < 3; q++) sum += recipe->in[q][i] * part[q]; in.in[i / 4].v[i % 4] = int(sum * 513 >> 22); }
        Registers alone_here, &mine = rate ? kept_by[size_t(&tile - &shared[0]) * 16 + size_t(block(rate))] : alone_here;
        if (!mine.done) {
          in.halvings = smaller + size_for(rate); mine.done = true; n.colors++;
          Shader::run(recipe->block, *recipe, memory, in, mine, mine, n.steps, n.lookups);
        }
        n.cooked++;
        Registers now; now.gone = mine.gone;
        in.halvings = smaller + size_for(0);
        if (!now.gone) Shader::run(recipe->pixel, *recipe, memory, in, mine, now, n.steps, n.lookups);
        if (!(recipe->needs >> 16 & 1)) now.r[8].v[3] = in.color.v[3];
        kept = 0;
        for (int i = 0; i < 3; i++) kept |= int64_t(std::min(top, std::max(0, (now.r[8].v[i] * (255 * one) + 2048) >> 12))) << (10 * i);
        recipe_sun = std::min(63, std::max(0, now.r[8].v[3] >> 6));
        hides = recipe->needs >> 16 & 1 ? std::min(255, std::max(0, now.r[8].v[3] >> 4)) : recipe_sun << 2;
        if (jobs) jobs->push_back({x, y, z, u, v, int(wa), int(wb), int(part[0]), int(part[1]), smaller, smaller + size_for(rate), in.halvings, rate ? block(rate) : -1, int(&tile - &shared[0]), cfg.wide, t.glow,
                                   now.gone ? 1ull << 38 : uint64_t(hides) << 30 | uint64_t(kept)});
        if (now.gone) continue;
      }
      int light[3] = {128, 128, 128};
      if (t.light && !recipe) {
        auto place = [&](int c, int off) { return int32_t(uint32_t((c << 4 >> (t.light & 15)) + off) << 11) >> 11; };      // 21 bits
        auto shine = [&](int c) { return int((int64_t(c & 1023) * wa + int64_t(c >> 10 & 1023) * wb + int64_t(c >> 20 & 1023) * wc) >> 8) >> (t.light & 15); };
        const bool own = t.light & 16, bumps = (t.light & 24) == 24;
        const bool chosen = lamp.light >= 0;
        if (bumps) {                                                 // the light depends on which way the texel leans
          if (!chosen) lamp.level = size_here();
          int lean[3];
          between(lamp, chosen, t.light & ~63u, t.light & 1, lamp.level + smaller, (u << 4 >> lamp.level) - 128, (v << 4 >> lamp.level) - 128, lean);
          auto by = [&](int c) { return mix(c & 1023, c >> 10 & 1023, c >> 20 & 1023) - 512; };
          const int lit = lean[2] + (((lean[0] - 128) * by(t.lu) + (lean[1] - 128) * by(t.lv)) >> 7);
          for (int& l : light) l = std::min(255, std::max(0, lit));
        } else between(lamp, chosen, t.light & ~63u, false, 0, own ? shine(t.lu) : place(u, t.lu), own ? shine(t.lv) : place(v, t.lv), light);
        if (!chosen) { lamp.light = 0; n.lights++; }
        if (cfg.bands && !(t.light & 32)) {                          // the brightest of the three moves to the middle of its step, the others along with it
          const int top = std::max({light[0], light[1], light[2]}), by = (top >> cfg.bands << cfg.bands | 1 << (cfg.bands - 1)) - top;
          for (int& l : light) l = std::min(255, std::max(0, l + by));
        }
      }
      if (recipe) {
      } else if (cfg.smooth && count) {
        if (own.level < 0) { own.level = size_here(); n.colors++; }
        int wash[3];
        const uint32_t near = between(own, own.color >= 0, t.texture ? t.texture & ~63u : Textures::address, t.texture & 16, own.level + smaller,
                                      (u << 4 >> own.level) - 128, (v << 4 >> own.level) - 128, wash);
        own.color = 0;
        kept = t.holes && !(near >> 31) ? HOLE : t.glow && !(near >> 24 & 1) ? GLOW : 0;
        for (int i = 0; i < 3; i++) kept |= int64_t(std::min(top, (kept & GLOW ? 128 : mix(t.c[0][i], t.c[1][i], t.c[2][i])) * wash[i] * one >> 7)) << (10 * i);
      } else if (kept < 0) {
        n.colors++;
        kept = 0;
        const int shrink = size_here();
        const int side = 1024 >> (shrink + smaller), tx = (u / 16 % 1024 >> shrink) % side, ty = (v / 16 % 1024 >> shrink) % side;
        uint32_t texel[4] = {};
        for (int q = 0; q < count; q++) texel[q] = t.texture ? own_texel(t.texture, shrink + smaller, tx, ty) : art->size[q][shrink][ty * side + tx];
        if (count && t.holes && !(texel[0] >> 31)) kept = HOLE;
        const bool glows = count && t.glow && !(texel[0] >> 24 & 1);
        if (glows) kept |= GLOW;
        for (int i = 0; i < 3; i++) {
          int c = glows ? 128 : mix(t.c[0][i], t.c[1][i], t.c[2][i]);
          if (count) {
            int sum = 0;
            for (int q = 0; q < count; q++) sum += texel[q] >> (16 - 8 * i) & 255;
            c = std::min(top, c * (sum / count) * one / 128);
          } else c *= one;
          kept |= int64_t(c) << (10 * i);
        }
        own.color = kept;
      }
      if (kept & HOLE) continue;
      Layer it{z, cov, {uint16_t(kept & 1023), uint16_t(kept >> 10 & 1023), uint16_t(kept >> 20 & 1023)}, uint8_t(t.surface)};
      it.glass = t.opacity != 0; it.shadow = it.glass && t.shadow;
      if (t.light && !recipe && !(kept & GLOW)) for (int i = 0; i < 3; i++) {
        const int c = it.c[i], l = light[i];
        const int m = l * one;                 // about the root of both squares together
        it.c[i] = uint16_t(std::min(top, !(t.light & 32) ? c * l >> 7 : cfg.squares ? std::max({c, m, c - c / 8 + m / 2, m - m / 8 + c / 2}) : c + m));
      }
      if (recipe) it.sun = uint8_t(recipe_sun);
      else if (!(kept & GLOW)) it.sun = uint8_t((t.sun[0] * wa + t.sun[1] * wb + t.sun[2] * wc) >> 15);
      if (cov >= 255 && !it.glass) { s = it; n.solid++; continue; }
      if (cfg.sun.map) continue;                // only solid things throw shadows
      if (cfg.mixing && it.glass) {
        const int part = t.opacity + (t.opacity >> 7);                // 255 is all of it
        it.mixed = true;
        if (recipe && t.own_part) it.cov = hides * part >> 8;           // it has already multiplied its color
        else if (t.adds) it.cov = 0;
        for (uint16_t& c : it.c) c = uint16_t(times(c, part, cfg.squares));
        if (!it.cov && !it.c[0] && !it.c[1] && !it.c[2]) continue;
      }
      n.layers++;
      auto& l = layers[y * W + x];
      l.erase(std::remove_if(l.begin(), l.end(), [&](const Layer& q) { return q.z <= s.z; }), l.end());
      if (it.shadow) {
        const auto same = std::find_if(l.begin(), l.end(), [](const Layer& q) { return q.shadow; });
        if (same != l.end()) { same->cov = std::max(same->cov, it.cov); continue; }
      }
      l.insert(std::find_if(l.begin(), l.end(), [&](const Layer& q) { return q.z < z; }), it);
      if (l.size() > K) {                       // one too many: the two closest become one
        size_t j = 0;
        for (size_t i = 1; i < K; i++) if (l[i].z - l[i + 1].z <= l[j].z - l[j + 1].z) j = i;
        const Layer &near = l[j], &far = l[j + 1];
        Layer both = near.cov >= far.cov ? near : far;
        if (near.mixed && far.mixed) {
          both = near;
          for (int i = 0; i < 3; i++) both.c[i] = with(near.c[i], times(far.c[i], 256 - near.cov, cfg.squares), top, cfg.squares);
        }
        both.z = near.z; both.glass = near.glass || far.glass; both.shadow = near.shadow || far.shadow;
        both.cov = std::min(255, near.cov + far.cov - (both.glass ? near.cov * far.cov >> 8 : 0));
        l[j] = both; l.erase(l.begin() + j + 1); n.merged++;
      }
    }
  }
  std::vector<Pixel> finish() const {
    std::vector<Pixel> out(W * H);
    std::vector<uint8_t> dark(W * H);           // 2: the sun can shine here, 1: but something is in the way
    if (style.sun.on) for (int p = 0; p < W * H; p++) { const Layer s = inked(p % W, p / W); if (s.z && s.sun && !s.line) dark[p] = uint8_t(2 | hidden(p % W, p / W, s.z)); }
    if (style.sun.map) {                        // just depths
      for (int p = 0; p < W * H; p++) out[p] = {uint8_t(solid[p].z >> 8), uint8_t(solid[p].z), 0, 0};
      return out;
    }
    const int one = style.wide ? 2 : 1;
    auto part = [&](int c) { return style.squares ? (c * c + 7) >> 3 : c; };
    for (int p = 0; p < W * H; p++) {
      int left = 256, acc[3] = {0, 0, 0};
      Layer s = inked(p % W, p / W);
      if (dark[p]) {                            // four of them together, but only those that count
        auto one = [&](int dx, int dy) { const int q = p - dx - dy * W; return (p % W >= dx && p / W >= dy && dark[q] ? dark[q] : dark[p]) & 1; };
        const int keep = 256 - s.sun * (one(0, 0) + one(1, 0) + one(0, 1) + one(1, 1));
        for (uint16_t& c : s.c) c = uint16_t(c * (style.squares ? int(isqrt(keep * 256)) : keep) >> 8);
      }
      if (s.line) for (uint16_t& c : s.c) c = uint16_t(c * one);
      for (const Layer& l : layers[p]) if (l.z > s.z) {
        const int k = l.glass ? left * l.cov >> 8 : std::min(left, l.cov);
        for (int i = 0; i < 3; i++) acc[i] += (l.mixed ? left : k) * part(l.c[i]);
        left -= k;
      }
      const bool bare = left == 256 && !acc[0] && !acc[1] && !acc[2];            // no layer hides any of it, or adds light
      if (s.z) for (int i = 0; i < 3; i++) acc[i] += left * part(s.c[i]);
      for (int& c : acc) c = std::min(1023, style.squares ? int(isqrt(c >> 8 << 3)) : c >> 8);
      uint8_t shown[3];
      const bool graded = !bare || (s.z && !s.line);
      if (graded && style.grade) (*style.grade)(acc, shown);
      else if (graded && style.graded) look(acc, shown);
      else for (int i = 0; i < 3; i++) shown[i] = uint8_t(std::min(255, acc[i] / one));
      out[p] = {shown[0], shown[1], shown[2], uint16_t(s.z ? 0 : left)};
      if ((style.paper || style.fade) && !out[p].back) {
        auto fade = [&](uint8_t& c, int to) { c = uint8_t(c + ((to - c) * (s.line ? 0 : style.fade) >> 3)); };
        fade(out[p].r, style.paper_color >> 16 & 255); fade(out[p].g, style.paper_color >> 8 & 255); fade(out[p].b, style.paper_color & 255);
        static const Paper paper;
        const int keep = 256 - style.paper * paper.dent[p / W & 63][p % W & 63];
        out[p].r = uint8_t(out[p].r * keep >> 8); out[p].g = uint8_t(out[p].g * keep >> 8); out[p].b = uint8_t(out[p].b * keep >> 8);
      }
    }
    return out;
  }
  // the picture as the machine leaves it in memory
  void write(uint8_t* to) const {
    const auto p = finish();
    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) {
      const Pixel& q = p[size_t(y * W + x)]; uint8_t* at = to + size_t(y) * size_t((W + 63) / 64 * 256) + size_t(x) * 4;
      at[0] = q.b; at[1] = q.g; at[2] = q.r; at[3] = uint8_t(std::min<int>(q.back, 255));
    }
  }
 private:
  Config style;
  // A color in the table: a blend of four of its points
  void look(const int* in, uint8_t* out) const {
    int at[3], far[3];                          // red, green, blue: the point before it, and how far to the next, of 128
    for (int k = 0; k < 3; k++) {
      const int from = in[k] >= 512 ? 512 : in[k] >= 256 ? 256 : 0, step = from == 512 ? 128 : from ? 64 : 32;
      at[k] = (from == 512 ? 12 : from ? 8 : 0) + (in[k] - from) / step; far[k] = (in[k] - from) % step * (128 / step);
    }
    int sum[3] = {256, 256, 256}, left = 128;
    bool gone[3] = {};
    for (int q = 0; q < 4; q++) {
      int next = -1;
      for (int k = 0; k < 3; k++) if (!gone[k] && (next < 0 || far[k] > far[next])) next = k;
      const int to = next < 0 ? 0 : far[next];
      uint32_t point; memcpy(&point, memory + style.table + 4 * (at[0] + 17 * (at[1] + 17 * at[2])), 4);
      for (int k = 0; k < 3; k++) sum[k] += int(point >> 10 * k & 1023) * (left - to);
      left = to;
      if (next >= 0) { gone[next] = true; at[next]++; }
    }
    for (int k = 0; k < 3; k++) out[k] = uint8_t(std::min(255, sum[k] >> 9));
  }
  // Is something nearer the sun than what's at that pixel, at that depth?
  bool hidden(int x, int y, int z) const {
    const Sun& u = style.sun;
    auto wrap = [](int64_t v) { return int32_t(uint32_t(v) << 5) >> 5; };          // 27 bits
    int up = 0;
    while (!(z << up & 0x8000)) up++;
    const int64_t r = 0x7fffffff / (z << up);
    int at[3];
    for (int k = 0; k < 3; k++) {
      const int64_t n = wrap(int64_t(u.place[k][0]) * x + int64_t(u.place[k][1]) * y + u.place[k][2]);
      at[k] = wrap((n * r >> 8 >> ((u.shift - up) & 31)) + u.place[k][3]);
    }
    static const int side[4][2] = {{-3, -1}, {1, -3}, {-1, 3}, {3, 1}};
    for (int k = 0; k < 2; k++) if (u.soft) at[k] = wrap(at[k] + side[(y & 1) * 2 + (x & 1)][k] * (1 << (u.soft - 1)));
    if (at[0] < 0 || at[0] >= W * 16 || at[1] < 0 || at[1] >= H * 16) return false;
    const int64_t slack = std::min<int64_t>(65535, u.slack + std::min<int64_t>(65535, (int64_t(u.slack_far) << (2 * up)) >> 8));
    const int64_t enough = std::min<int64_t>(65535, std::max<int64_t>(0, at[2] + slack));
    const uint8_t* there = memory + u.base + size_t(at[1] >> 4) * ((W + 63) / 64 * 256) + size_t(at[0] >> 4) * 4;
    return (there[1] | there[2] << 8) > enough;
  }
  // A line goes where the surface's number changes, or where depth jumps: a flat surface's depth
  // changes evenly on screen, so then the change itself changes. Only pixels to the left and above count.
  Layer inked(int x, int y) const {
    const Layer s = solid[y * W + x];
    if (!style.ink) return s;
    bool line = false; int nearest = s.z;
    for (int way = 0; way < 2; way++) {
      if ((way ? y : x) < 2) continue;
      const Layer &a = solid[y * W + x - (way ? W : 1)], &b = solid[y * W + x - (way ? W : 1) * 2];
      const int top = std::max(s.z, std::max(a.z, b.z)), d1 = s.z - a.z, d2 = a.z - b.z;
      const bool thick = top >= style.ink_thick, jump = std::abs(d1 - d2) * 16 > top + 32;
      if (top < style.ink_from || s.surface == 15 || a.surface == 15 || b.surface == 15) continue;
      if (s.surface != a.surface || (thick && s.surface != b.surface) || (jump && (thick || std::abs(d1) >= std::abs(d2)))) { line = true; nearest = std::max(nearest, top); }
    }
    if (!line) return s;
    return Layer{nearest, 256, {uint8_t(style.ink_color >> 16), uint8_t(style.ink_color >> 8), uint8_t(style.ink_color)}, 0, true};
  }
  uint32_t own_texel(uint32_t texture, int level, int x, int y) const { return (texture & 16 ? squeezed_texel : texture_texel)(memory, texture & ~63u, level, x, y); }
  std::vector<Layer> solid;
  std::vector<std::vector<Layer>> layers;
};
