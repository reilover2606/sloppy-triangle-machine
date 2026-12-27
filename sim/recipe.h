// Runs recipes for the answer key, in whole numbers, one step after the other. engine/recipe.h says what a step does, and how they are stored.
#pragma once
#include <algorithm>
#include <cstdint>
#include <cstring>
#include <vector>
#include "textures.h"

struct Four { int v[4] = {0, 0, 0, 0}; };
struct Registers { Four r[9]; bool done = false, gone = false; };           // the last is out; gone: there's no pixel


// What a triangle's 64 bytes say: 48 numbers of 10 bits for the corners, then where its material is. That has where the program is, four
// textures, and eight constants from 32 on.
struct Shaded {
  int in[3][16];
  uint32_t image[4];
  int c[8][4], numbers[8][4];
  std::vector<uint64_t> block, pixel;
  uint32_t needs, material, program;
  Shaded(const uint8_t* memory, uint32_t at) {
    for (int k = 0; k < 48; k++) { const int bit = k * 10; uint32_t w; memcpy(&w, memory + at + bit / 8, 4); in[k / 16][k % 16] = int32_t(w >> bit % 8 << 22) >> 22; }
    uint32_t head;
    memcpy(&material, memory + at + 60, 4); memcpy(&program, memory + material, 4); memcpy(image, memory + material + 4, 16); memcpy(c, memory + material + 32, 128);
    memcpy(&head, memory + program, 4); memcpy(&needs, memory + program + 4, 4); memcpy(numbers, memory + program + 16, 128);
    block.resize(head & 0xffff); pixel.resize(head >> 16);
    if (!block.empty()) memcpy(block.data(), memory + program + 144, 8 * block.size());
    if (!pixel.empty()) memcpy(pixel.data(), memory + program + 144 + 8 * block.size(), 8 * pixel.size());
  }
};
struct ShaderInputs { Four color, uv, pos, in[4]; int u, v, halvings, smaller; bool glow; };       // u, v: 1/16 texel of the triangle's own size, 1024 >> smaller; halvings from 1024 on

class Shader {
 public:
  static int keep(int64_t v) { return int(std::min<int64_t>(131071, std::max<int64_t>(-131071, v))); }
  static int top(uint32_t v) { int t = 0; while (v >> t > 1) t++; return t; }
  // 1/x, 1/root, log and 2^x share a table with 64 places between a power of two and the next, and a straight line between those: see rtl/cook_table.v.
  struct Table {
    uint32_t at[320], step[320];          // 64 each: 1/x, 1/root of x, 1/root of 2x, log, 2^x
    Table() {
      for (int f = 0; f < 5; f++) for (int i = 0; i < 64; i++) { const int64_t a = place(f, i), b = place(f, i + 1); at[f * 64 + i] = uint32_t(a); step[f * 64 + i] = uint32_t(std::abs(b - a)); }
    }
    static int64_t place(int f, int i) {
      const int64_t m = 64 + i;
      if (f == 0) return ((int64_t(1) << 24) / m + 1) >> 1;
      if (f < 3) {                        // the root of 2^40 / (m or 2m)
        const int64_t v = (int64_t(1) << 40) / (m * f); int64_t r = 0;
        for (int64_t b = 1 << 18; b; b >>= 1) if ((r + b) * (r + b) <= v) r += b;
        return r;
      }
      if (f == 3) {                       // squaring gives a logarithm bit by bit
        if (i == 64) return 131072;
        int64_t x = m << 24, l = 0;       // 30 bits after the point
        for (int k = 0; k < 17; k++) { x = x * x >> 30; l <<= 1; if (x >> 31) { x >>= 1; l |= 1; } }
        return l;
      }
      int64_t x = int64_t(1) << 30;
      for (int k = 0; k < i; k++) x = (x * 1085430258 + (1 << 29)) >> 30;      // the 64th root of 2
      return x >> 14;
    }
  };
  static int look(int f, int place, int rest) {                 // place: 6 bits, rest: the 11 after them
    static const Table t;
    const int by = int(t.step[f * 64 + place] * uint32_t(rest) >> 11), at = int(t.at[f * 64 + place]);
    return f < 3 ? at - by : at + by;
  }
  static int after(int f, int x, int t) { const int rest = (x << (17 - t)) & 0x1ffff; return look(f, rest >> 11, rest & 2047); }
  static int rcp(int x) {
    const int a = std::abs(x), t = a ? top(uint32_t(a)) : 0;
    const int r = t < 7 ? 131071 : std::min(131071, after(0, a, t) >> (t - 7));
    return x < 0 ? -r : r;
  }
  static int rsq(int x) {
    if (x <= 0) return 131071;
    const int t = top(uint32_t(x));
    return t < 2 ? 131071 : std::min(131071, after(1 + (t & 1), x, t) >> (t / 2 - 1));
  }
  static int log(int x) {
    if (x <= 0) return -131071;
    const int t = top(uint32_t(x));
    return (t - 12) * 4096 + (after(3, x, t) >> 5);
  }
  static int exp(int x) {
    const int whole = x >> 12, f = x & 4095, y = look(4, f >> 6, (f & 63) << 5);
    return whole > 4 ? 131071 : whole < -13 ? 0 : y >> (4 - whole);
  }
  // blended between four texels. x, y: 1/256 texel, of the texture with so many halvings
  static Four texel(const uint8_t* memory, uint32_t texture, int halvings, int64_t x, int64_t y, bool glow) {
    const int side = 1024 >> halvings, X = int(x >> 8), Y = int(y >> 8), fx = int(x & 255), fy = int(y & 255);
    uint32_t s[4];
    for (int k = 0; k < 4; k++) s[k] = (texture & 16 ? squeezed_texel : texture_texel)(memory, texture & ~63u, halvings, (X + k % 2) & (side - 1), (Y + k / 2) & (side - 1));
    Four o;
    for (int i = 0; i < 3; i++) {
      auto of = [&](int k) { return int(s[k] >> (16 - 8 * i) & 255); };
      o.v[i] = (((of(0) * (256 - fx) + of(1) * fx) * (256 - fy) + (of(2) * (256 - fx) + of(3) * fx) * fy) >> 8) * 257 >> 12;      // 255 is 1
      if (o.v[i] >= 4095) o.v[i] = 4096;
    }
    const uint32_t near = s[(fy >= 128) * 2 + (fx >= 128)];
    o.v[3] = !(near >> 31) ? 0 : near >> 24 & 1 || !glow ? 4096 : 2048;
    return o;
  }
  static void run(const std::vector<uint64_t>& steps, const Shaded& s, const uint8_t* memory, const ShaderInputs& in, const Registers& block, Registers& reg, uint32_t& did, uint32_t& looked) {
    for (const uint64_t step : steps) {
      if (reg.gone) return;
      did++;
      const int kind = step & 15, scale = step >> 7 & 3, target = step >> 10 & 15, mask = step >> 14 & 15;
      int from[3][4];
      for (int k = 0; k < 3; k++) {
        const uint32_t f = uint32_t(step >> (18 + 14 * k)) & 0x3fff; const int what = f & 31;
        const int* v = step >> (61 + k) & 1 ? block.r[what].v : what < 8 ? reg.r[what].v : what == 8 ? in.color.v : what == 9 ? in.uv.v : what == 10 ? in.pos.v : what < 12 ? nullptr : what < 16 ? in.in[what - 12].v : what < 24 ? s.c[what - 16] : s.numbers[what - 24];
        for (int i = 0; i < 4; i++) { const int one = v ? v[f >> (5 + 2 * i) & 3] : 0; from[k][i] = f >> 13 & 1 ? -one : one; }
      }
      const int *a = from[0], *b = from[1], *c = from[2];
      int64_t o[4];
      auto all = [&](auto f) { for (int i = 0; i < 4; i++) o[i] = f(i); };
      auto times = [](int64_t p, int64_t q) { return p * q; };
      switch (kind) {
        case 0: all([&](int i) { return int64_t(a[i]); }); break;
        case 1: all([&](int i) { return int64_t(a[i]) + b[i]; }); break;
        case 2: all([&](int i) { return times(a[i], b[i]) >> 12; }); break;
        case 3: all([&](int i) { return (times(a[i], b[i]) + (int64_t(c[i]) << 12)) >> 12; }); break;
        case 4: { const int64_t d = (times(a[0], b[0]) + times(a[1], b[1]) + times(a[2], b[2])) >> 12; all([&](int) { return d; }); break; }
        case 5: all([&](int i) { return int64_t(std::min(a[i], b[i])); }); break;
        case 6: all([&](int i) { return int64_t(std::max(a[i], b[i])); }); break;
        case 7: all([&](int i) { return int64_t(a[i] >= b[i] ? 4096 : 0); }); break;
        case 8: all([&](int i) { return ((int64_t(a[i]) << 12) + times(int64_t(b[i]) - a[i], c[i])) >> 12; }); break;
        case 9: all([&](int i) { return int64_t(a[i] & 4095); }); break;
        case 10: all([&](int) { return int64_t(rcp(a[0])); }); break;
        case 11: all([&](int) { return int64_t(rsq(a[0])); }); break;
        case 12: all([&](int) { return int64_t(log(a[0])); }); break;
        case 13: all([&](int) { return int64_t(exp(a[0])); }); break;
        case 14: {
          looked++;
          const uint32_t t = s.image[step >> 5 & 3]; const int smaller = t & 15;
          int64_t x, y; int halvings;
          if ((step >> 18 & 31) == 9) {                         // with all the bits it has, and in the size that fits
            halvings = std::max(in.halvings, smaller); x = in.u; y = in.v;
            if (step >> 60 & 1) { x += int64_t(b[0]) * (1024 >> in.smaller) >> 8; y += int64_t(b[1]) * (1024 >> in.smaller) >> 8; }
            x = (x << 4 << in.smaller >> halvings) - 128; y = (y << 4 << in.smaller >> halvings) - 128;
          } else {
            halvings = std::min(8, smaller + std::max(0, (a[2] + 2048) >> 12));
            x = ((int64_t(a[0]) + 4096) * (1024 >> halvings) >> 5) - 128; y = ((int64_t(a[1]) + 4096) * (1024 >> halvings) >> 5) - 128;
          }
          const Four f = texel(memory, t, halvings, x, y, in.glow && !(step >> 5 & 3));
          all([&](int i) { return int64_t(f.v[i]); }); break;
        }
        default: if (a[0] < b[0]) reg.gone = true; continue;
      }
      for (int i = 0; i < 4; i++) if (mask >> i & 1) {
        int64_t v = scale == 3 ? o[i] >> 1 : o[i] << scale;
        reg.r[target].v[i] = keep(step >> 9 & 1 ? std::min<int64_t>(4096, std::max<int64_t>(0, v)) : v);
      }
    }
  }
};
