// Four textures with their smaller sizes, kept as plain pictures for the answer
// key, and written to memory in the order texture_unit reads them.
#pragma once
#include <cmath>
#include <cstdint>
#include <cstring>
#include <random>
#include <vector>

// Where a texel is, counted from the start of a 1024x1024 texture; level 1 is the
// half-size version and so on.
inline uint32_t texture_place(int level, uint32_t x, uint32_t y) {
  uint32_t start = 0, block = 0;
  for (int l = 0; l < level; l++) start += (1024u >> l) * (1024u >> l) * 4;
  for (uint32_t b = 0; b < 8; b++) block += ((x / 4 >> b & 1) + 2 * (y / 4 >> b & 1)) << (2 * b);
  return start + block * 64 + (y % 4 * 4 + x % 4) * 4;
}
// The same if every 4x4 texels are squeezed into 8 bytes, see unsqueeze.v
inline uint32_t squeezed_texel(const uint8_t* memory, uint32_t start, int level, int x, int y) {
  const uint32_t block = texture_place(level, uint32_t(x), uint32_t(y)) / 64;
  uint32_t ends, which;
  memcpy(&ends, memory + uint32_t(start + block * 8), 4); memcpy(&which, memory + uint32_t(start + block * 8 + 4), 4);
  const uint32_t a = ends & 0xffff, b = ends >> 16, w = which >> (2 * (y % 4 * 4 + x % 4)) & 3;
  uint32_t t = a > b || !w ? 0xff : w == 3 ? 0 : 0xfe;
  for (int k = 0; k < 3; k++) {
    auto wide = [&](uint32_t c) { return k == 0 ? (c >> 11) << 3 | c >> 13 : k == 1 ? (c >> 5 & 63) << 2 | (c >> 9 & 3) : (c & 31) << 3 | (c >> 2 & 7); };
    const uint32_t p = wide(a), q = wide(b);
    t = t << 8 | (w == 0 ? p : w == 1 ? q : a <= b ? (w == 2 ? (p + q) / 2 : p) : ((w == 2 ? 2 * p + q : p + 2 * q) * 85 + 255) >> 8);
  }
  return t;
}
inline uint32_t texture_texel(const uint8_t* memory, uint32_t start, int level, int x, int y) {
  uint32_t t;
  memcpy(&t, memory + uint32_t(start + texture_place(level, uint32_t(x), uint32_t(y))), 4);
  return t;
}

struct Textures {
  static const uint32_t BYTES = 4u << 23;
  inline static uint32_t address = 0;       // where the bench has put them
  std::vector<uint32_t> size[4][9];         // size[image][level][y * width + x], blue lowest
  // noisy: every texel of every size is random, to catch any wrong address
  explicit Textures(bool noisy, unsigned seed = 99) {
    std::mt19937 rng(seed);
    for (auto& image : size) {
      for (int l = 0; l < 9; l++) image[l].resize(size_t(1024 >> l) * (1024 >> l));
      if (noisy) { for (auto& l : image) for (auto& t : l) { t = rng(); if (t % 32 == 0) t = (t >> 16) * 0x10001u; } continue; }   // now and then the same color twice, for a squeezed block
      // bumps of every size from 256 texels down to 2, around the middle value
      std::vector<float> sum(1024 * 1024, 0.f);
      for (int step = 256; step >= 2; step /= 2) {
        const int n = 1024 / step;
        std::vector<float> grid(n * n);
        for (auto& g : grid) g = float(rng() % 2001) / 1000 - 1;
        for (int y = 0; y < 1024; y++) for (int x = 0; x < 1024; x++) {
          const int X = x / step, Y = y / step; const float fx = float(x % step) / step, fy = float(y % step) / step;
          auto g = [&](int a, int b) { return grid[(b % n) * n + a % n]; };
          sum[y * 1024 + x] += 22 * ((g(X, Y) * (1 - fx) + g(X + 1, Y) * fx) * (1 - fy) + (g(X, Y + 1) * (1 - fx) + g(X + 1, Y + 1) * fx) * fy);
        }
      }
      for (size_t i = 0; i < sum.size(); i++) image[0][i] = 0x10101u * uint32_t(std::min(255.f, std::max(0.f, 128 + sum[i])));
      for (int l = 1; l < 9; l++) {
        const int w = 1024 >> l;
        for (int y = 0; y < w; y++) for (int x = 0; x < w; x++) for (int k = 0; k < 24; k += 8) {
          uint32_t s = 2;
          for (int i = 0; i < 4; i++) s += image[l - 1][(y * 2 + i / 2) * w * 2 + x * 2 + i % 2] >> k & 255;
          image[l][y * w + x] |= s / 4 << k;
        }
      }
    }
  }
  void write(uint8_t* to) const {
    for (int i = 0; i < 4; i++) {
      const uint32_t start = uint32_t(i) << 23;
      for (int l = 0; l < 9; l++) {
        const uint32_t w = 1024 >> l;
        for (uint32_t y = 0; y < w; y++) for (uint32_t x = 0; x < w; x++) memcpy(to + start + texture_place(l, x, y), &size[i][l][y * w + x], 4);
      }
    }
  }
};
// how much smaller a version a triangle reads: halvings until texels are about as big as colors
inline int golden_shrink(int64_t texels, int64_t pixels) {
  auto length = [](int64_t v) { int n = 0; while (v) { n++; v >>= 1; } return n; };
  const int d = length(texels < 0 ? -texels : texels) - length(pixels);
  return std::min(8, d > 0 ? d / 2 : 0);
}
