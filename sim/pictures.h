// Random textures and random triangles, made to be difficult. For circuit.cpp and whole.cpp
#pragma once
#include <random>
#include "../chip/model.h"

struct Pictures {
  std::mt19937 dice;
  explicit Pictures(int seed) : dice{unsigned(seed)} {}
  int roll(int a, int b) { return a + int(dice() % unsigned(b - a + 1)); }
  int wobbly() { return roll(0, 1) ? 0 : roll(1, 7); }
  std::vector<uint8_t> textures() {
    // Textures can begin anywhere in here, so they overlap, but every address has something else. Most texels are close to their neighbours, and in some places not
    std::vector<uint8_t> memory(16 << 20);
    for (size_t i = 0; i < memory.size(); i += 4) {
      static int base = 0, wide = 0;
      if (i % 1024 == 0) { base = roll(0, 4) ? roll(0, 200) : 0; const int w[5] = {0, 6, 30, 55, 255}; wide = w[roll(0, 4)]; }
      for (size_t k = 0; k < 3; k++) memory[i + k] = uint8_t(std::min(255, base + roll(0, wide)));
      memory[i + 3] = roll(0, 5) ? 255 : uint8_t(roll(0, 255));
    }
    return memory;
  }
  // for a picture of W by H, that's drawn in pieces of 64x64
  std::vector<Tri> triangles(int W, int H) {
    std::vector<Tri> list;
    for (int i = roll(0, 5) ? roll(5, 250) : 0; i--;) {
      Tri t;
      const int size = roll(0, 3) ? roll(1, 60) * 16 : 6000, x = roll(-20, W + 20) * 16, y = roll(-20, H + 20) * 16, z = roll(1000, 60000), slope = roll(0, 2) ? roll(0, roll(0, 2) ? 400 : 3) : 30000;
      for (int k = 0; k < 3; k++) {
        t.x[k] = x + roll(-size, size); t.y[k] = y + roll(-size, size); t.z[k] = std::min(65535, std::max(1, z + roll(-slope, slope)));
        for (int q = 0; q < 3; q++) t.c[k][q] = uint8_t(roll(0, 255));
      }
      uint32_t veil = 0;
      if (roll(0, 4)) {
        const int smaller = roll(0, 8), wide = roll(0, 3) ? 16 << roll(0, 10) : 0;       // from hardly any texels to all there can be
        t.texture = uint32_t(roll(0, 160000) * 64) | uint32_t(smaller) | (roll(0, 2) ? 0u : 16u);
        if (!(t.texture >> 6)) t.texture |= 64;
        const int u = roll(0, 65535), v = roll(0, 65535);
        for (int k = 0; k < 3; k++) { t.u[k] = std::min(65535, std::max(0, u + roll(-wide, wide))); t.v[k] = std::min(65535, std::max(0, v + roll(-wide, wide))); }
        if (!roll(0, 2)) veil = uint32_t(roll(1, 160000) * 64) | 28u | uint32_t(roll(0, 1));
        t.perspective = roll(0, 2); t.holes = !roll(0, 3); t.glow = !roll(0, 3); t.fine = !roll(0, 7);
      }
      if (!roll(0, 1)) { t.opacity = roll(0, 5) ? roll(1, 255) : 255; t.adds = !roll(0, 2); t.shadow = !t.adds && !roll(0, 3); if (!roll(0, 4)) for (auto& a : t.c) for (auto& v : a) v = 0; }
      if (veil && t.opacity == 255) { t.light = veil; t.adds = t.shadow = false; t.own_part = true; t.lu = dice() & 0x3fffffff; if (!roll(0, 5)) t.lu = 0x3fffffff; }
      else if (roll(0, 1)) {                                           // a light map, or a shine
        t.light = uint32_t(roll(0, 160000) * 64) | (roll(0, 1) ? uint32_t(roll(0, 14)) : 16u | uint32_t(roll(0, 7))) | (roll(0, 2) ? 0 : 32);
        if (t.light < 64) t.light |= 64;
        t.lu = dice(); t.lv = dice(); if (roll(0, 1)) { t.lu &= 0xfff; t.lv &= 0xfff; }
      }
      for (int again = roll(0, 5) ? 1 : roll(2, 6); again--;) { list.push_back(t); for (auto& a : t.c) for (auto& v : a) v = uint8_t(roll(0, 255)); }      // the same place again and again
    }
    if (!roll(0, 7)) {                                                 // every piece begins with one pixel of the square that the last one ended with, and the rest of that block gets filled
      const int one = roll(0, 15);
      list.clear();
      for (int oy = 0; oy < H; oy += 64) for (int ox = 0; ox < W; ox += 64) {
        auto put = [&](int x0, int y0, int x1, int y1, int x2, int y2, int z) {
          Tri t;
          const int x[3] = {x0, x1, x2}, y[3] = {y0, y1, y2};
          for (int k = 0; k < 3; k++) { t.x[k] = ox * 16 + x[k]; t.y[k] = oy * 16 + y[k]; t.z[k] = z; for (int q = 0; q < 3; q++) t.c[k][q] = uint8_t(roll(0, 255)); }
          list.push_back(t);
        };
        auto full = [&](int i, int z) { const int x = i % 4 * 32, y = i / 4 * 32; put(x, y, x + 32, y, x + 32, y + 32, z); put(x, y, x + 32, y + 32, x, y + 32, z); };
        put(one % 4 * 32 + 2, one / 4 * 32 + 2, one % 4 * 32 + 20, one / 4 * 32 + 2, one % 4 * 32 + 2, one / 4 * 32 + 20, 30000);
        for (int i = 0; i < 16; i++) if (i != one) full(i, 30000);
        for (int i = 0; i < 30; i++) put(700, 100, 760, 100, 700, 160, 5000 + i);         // meanwhile, elsewhere, so that all of that is known
        for (int i = 0; i < 40; i++) put(0, 0, 400, 0, 0, 400, 20000 + 32 * i);
        if (!((ox / 64 + oy / 64 * 3) % 2)) full(one, 40000);          // in the others it stays open, and what's behind has to show
      }
    }
    if (!roll(0, 5)) {                                                 // a crowd: more tiny triangles than there are slots, each with a texture that has to be read first, all over the same few places
      list.clear();
      const int cx = roll(0, W - 40), cy = roll(0, H - 40), see = roll(0, 1);
      for (int i = 1200; i--;) {
        Tri t;
        const int x = (cx + i * 7 % 40) * 16, y = (cy + i / 6 * 5 % 40) * 16, z = roll(1000, 60000), size = roll(1, 6) * 16;
        t.x[0] = x; t.y[0] = y; t.x[1] = x + size; t.y[1] = y; t.x[2] = x; t.y[2] = y + size;
        t.texture = uint32_t(roll(1, 160000) * 64) | uint32_t(roll(0, 6)); t.perspective = roll(0, 1); t.opacity = see ? roll(1, 255) : 0;
        const int u = roll(0, 30000), v = roll(0, 30000), wide = roll(100, 3000);
        for (int k = 0; k < 3; k++) { t.z[k] = std::min(65535, z + roll(0, 300)); t.u[k] = u + (k == 1) * wide; t.v[k] = v + (k == 2) * wide; for (int q = 0; q < 3; q++) t.c[k][q] = uint8_t(roll(0, 255)); }
        list.push_back(t);
      }
    }
    return list;
  }
  int budget() { return !roll(0, 2) ? 0 : roll(0, 1) ? 24 : roll(0, 5) ? roll(1, 255) : 255; }
};
