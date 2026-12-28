// Makes textures small enough to be read quickly: 4x4 texels become 8 bytes instead of 64. rtl/unsqueeze.v unpacks them.
//
// A block has two colors, a and b, with 5 bits of red, 6 of green and 5 of blue, and 2 bits for each texel.
//   a > b:  a texel is a, b, (2a + b) / 3 or (a + 2b) / 3
//   a <= b: it's a, b, (a + b) / 2 or a hole. That's all the same as in the format called BC1 or DXT1.
// In a texture that glows, the second kind glows, except where a texel is the first choice: that's a in normal light. So a bright line
// can have something dark next to it. There are no holes then: that choice is a, glowing.
#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>

namespace sloppy {

class Squeezer {
 public:
  // texels: 16 of them, row by row: blue lowest, then green and red. The highest bit is 0 for a hole, and bit 24 for one that
  // glows, which only counts if the texture does.
  static uint64_t block(const uint32_t* texels, bool texture_glows) {
    Squeezer s(texels, texture_glows);
    if (!s.solid_) return 0xffffffff00000000ull;                // nothing but holes
    if (s.solid_ < 16) s.fit(true);
    else {
      if (s.dark_) s.fit(false);
      if (s.dark_ < 16) s.fit(true);
      if (s.dark_ && s.dark_ < 16) s.apart();
    }
    return s.best_;
  }

 private:
  float c_[16][3], least_ = 1e30f;
  bool there_[16], glow_[16];
  bool gray_ = true;                                            // a gray block stays gray: green has a bit more than the others, which would tint it
  int solid_ = 0, dark_ = 0;                                    // how many are there, and how many don't glow
  uint64_t best_ = 0;

  Squeezer(const uint32_t* texels, bool texture_glows) {
    for (int i = 0; i < 16; i++) {
      for (int k = 0; k < 3; k++) c_[i][k] = float(texels[i] >> (16 - 8 * k) & 255);
      there_[i] = texture_glows || texels[i] >> 31; glow_[i] = texture_glows && !(texels[i] >> 24 & 1);
      gray_ = gray_ && (!there_[i] || (c_[i][0] == c_[i][1] && c_[i][1] == c_[i][2]));
      solid_ += there_[i]; dark_ += !glow_[i];
    }
  }
  static int wide(int c, int k) { return k == 1 ? c << 2 | c >> 4 : c << 3 | c >> 2; }
  static int most(int k) { return k == 1 ? 63 : 31; }
  static int third(int twice, int once) { return ((2 * twice + once) * 85 + 255) >> 8; }

  // The best choice for each texel between these two colors. Afterwards they are what would have been better with those choices
  bool attempt(float ends[2][3], bool second_kind) {
    int q[2][3], shade[4][3]; int code[2];
    for (int e = 0; e < 2; e++) for (int k = 0; k < 3; k++) q[e][k] = int(std::min(float(most(k)), std::max(0.f, ends[e][k] * float(most(k)) / 255 + .5f)));
    if (gray_) for (auto& e : q) e[1] = e[0] << 1 | e[0] >> 4;
    auto name = [&](int e) { return q[e][0] << 11 | q[e][1] << 5 | q[e][2]; };
    if (second_kind ? name(0) > name(1) : name(0) < name(1)) std::swap(q[0], q[1]);
    if (!second_kind && name(0) == name(1)) { if (q[1][2]) q[1][2]--; else q[0][2]++; }      // they must differ, but nobody has to use both
    code[0] = name(0); code[1] = name(1);
    for (int k = 0; k < 3; k++) {
      const int a = wide(q[0][k], k), b = wide(q[1][k], k);
      shade[0][k] = a; shade[1][k] = b; shade[2][k] = second_kind ? (a + b) / 2 : third(a, b); shade[3][k] = second_kind ? a : third(b, a);
    }
    static const float part[2][4] = {{1, 0, 2 / 3.f, 1 / 3.f}, {1, 0, .5f, 1}}, weight[3] = {1, 1, .5f};
    const bool glows = second_kind && dark_ < 16;
    uint32_t which = 0; float wrong = 0, aa = 0, ab = 0, bb = 0, ax[3] = {}, bx[3] = {};
    for (int i = 0; i < 16; i++) {
      int pick = 3;
      if (there_[i]) {
        float near = 1e30f;
        for (int s = 0; s < (second_kind && !glows ? 3 : 4); s++) {
          float d = 0, light = 0;
          for (int k = 0; k < 3; k++) { const float e = float(shade[s][k]) - c_[i][k]; d += e * e * weight[k]; light += c_[i][k] * c_[i][k] * weight[k]; }
          if (glow_[i] != (glows && s != 0)) d += light / 4;    // the wrong light matters more for something bright
          if (d < near) { near = d; pick = s; }
        }
        wrong += near;
        const float a = part[second_kind][pick], b = 1 - a;
        aa += a * a; ab += a * b; bb += b * b;
        for (int k = 0; k < 3; k++) { ax[k] += a * c_[i][k]; bx[k] += b * c_[i][k]; }
      }
      which |= uint32_t(pick) << (2 * i);
    }
    if (wrong < least_) { least_ = wrong; best_ = uint64_t(which) << 32 | uint64_t(code[1]) << 16 | uint64_t(code[0]); }
    const float det = aa * bb - ab * ab;
    if (det < 1e-4f) return false;
    for (int k = 0; k < 3; k++) { ends[0][k] = (ax[k] * bb - bx[k] * ab) / det; ends[1][k] = (bx[k] * aa - ax[k] * ab) / det; }
    return true;
  }
  void improve(float ends[2][3], bool second_kind) { for (int n = 0; n < 3 && attempt(ends, second_kind); n++) {} }

  // along the direction in which the colors differ most
  void fit(bool second_kind) {
    float middle[3] = {}, spread[3][3] = {}, along[3] = {}, ends[2][3];
    bool flat = true; int first = -1;
    for (int i = 0; i < 16; i++) if (there_[i]) {
      if (first < 0) first = i;
      for (int k = 0; k < 3; k++) { middle[k] += c_[i][k] / float(solid_); flat = flat && c_[i][k] == c_[first][k]; }
    }
    if (flat) gray_ = false;                                    // that finds better ones
    if (flat) {                                                 // the two that have it halfway, or at a third
      for (int k = 0; k < 3; k++) {
        float near = 1e30f;
        for (int a = 0; a <= most(k); a++) for (int b = std::max(0, a - 6); b <= a; b++) {
          const int p = wide(a, k), q = wide(b, k);
          const float d = std::fabs(float(second_kind ? (p + q) / 2 : third(p, q)) - c_[first][k]) + float(a - b) * .01f;
          if (d < near) { near = d; ends[0][k] = float(a) * 255 / float(most(k)); ends[1][k] = float(b) * 255 / float(most(k)); }
        }
      }
      attempt(ends, second_kind);
      return;
    }
    for (int i = 0; i < 16; i++) if (there_[i]) for (int a = 0; a < 3; a++) for (int b = 0; b < 3; b++) spread[a][b] += (c_[i][a] - middle[a]) * (c_[i][b] - middle[b]);
    int most_of = 0;
    for (int a = 1; a < 3; a++) if (spread[a][a] > spread[most_of][most_of]) most_of = a;
    for (int k = 0; k < 3; k++) along[k] = spread[most_of][k];
    for (int n = 0; n < 6; n++) {
      float next[3] = {}, top = 1e-9f;
      for (int a = 0; a < 3; a++) { for (int b = 0; b < 3; b++) next[a] += spread[a][b] * along[b]; top = std::max(top, std::fabs(next[a])); }
      for (int a = 0; a < 3; a++) along[a] = next[a] / top;
    }
    float size = 1e-9f, low = 0, high = 0;
    for (float a : along) size += a * a;
    for (int i = 0; i < 16; i++) if (there_[i]) {
      float t = 0; for (int k = 0; k < 3; k++) t += (c_[i][k] - middle[k]) * along[k] / size;
      low = std::min(low, t); high = std::max(high, t);
    }
    for (int k = 0; k < 3; k++) { ends[0][k] = middle[k] + high * along[k]; ends[1][k] = middle[k] + low * along[k]; }
    improve(ends, second_kind);
  }
  // one color for what glows, and one for what doesn't
  void apart() {
    float ends[2][3] = {};
    for (int i = 0; i < 16; i++) for (int k = 0; k < 3; k++) ends[glow_[i]][k] += c_[i][k] / float(glow_[i] ? 16 - dark_ : dark_);
    improve(ends, true);
  }
};

}  // namespace sloppy
