// Color grading in Oklab, for the last step before a picture leaves the machine.
//
// The machine has a table: a grid of colors, each with the color to show for it, and blend between the
// closest four. So a grade can be anything that depends on nothing but a pixel's color. To use one of your own, set
// Grade::own, which gets lightness, a and b of every point of the grid once, when the table is made.
//
// A machine's table has 17 points a side: see write_table. ColorTable is for comparing sizes, and can have 33.
#pragma once
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <functional>
#include <vector>
#include "scene.h"

namespace sloppy {

// ------------------------------------------------------------------------- colors
// Amounts of light and back to what a screen is sent, for sRGB. Both go on past 1.
inline float to_light(float c) { return c <= .04045f ? c / 12.92f : std::pow((c + .055f) / 1.055f, 2.4f); }
inline float to_screen(float c) { return c <= .0031308f ? c * 12.92f : 1.055f * std::pow(c, 1 / 2.4f) - .055f; }

// By Björn Ottosson, https://bottosson.github.io/posts/oklab: lightness, green to red, blue to yellow
inline void to_oklab(const float* rgb, float* lab) {
  const float l = std::cbrt(.4122214708f * rgb[0] + .5363325363f * rgb[1] + .0514459929f * rgb[2]),
              m = std::cbrt(.2119034982f * rgb[0] + .6806995451f * rgb[1] + .1073969566f * rgb[2]),
              s = std::cbrt(.0883024619f * rgb[0] + .2817188376f * rgb[1] + .6299787005f * rgb[2]);
  lab[0] = .2104542553f * l + .7936177850f * m - .0040720468f * s;
  lab[1] = 1.9779984951f * l - 2.4285922050f * m + .4505937099f * s;
  lab[2] = .0259040371f * l + .7827717662f * m - .8086757660f * s;
}
inline void from_oklab(const float* lab, float* rgb) {
  float l = lab[0] + .3963377774f * lab[1] + .2158037573f * lab[2], m = lab[0] - .1055613458f * lab[1] - .0638541728f * lab[2],
        s = lab[0] - .0894841775f * lab[1] - 1.2914855480f * lab[2];
  l = l * l * l; m = m * m * m; s = s * s * s;
  rgb[0] = 4.0767416621f * l - 3.3077115913f * m + .2309699292f * s;
  rgb[1] = -1.2684380046f * l + 2.6097574011f * m - .3413193965f * s;
  rgb[2] = -.0041960863f * l - .7034186147f * m + 1.7076147010f * s;
}

// -------------------------------------------------------------------------- grade
struct Grade {
  float chroma = 1;                     // how colorful. Colors that are nearly gray already get less of it than others
  float contrast = 1;                   // of lightness, around middle
  float middle = .55f;
  float lift = 0;                       // added to the darkest, and less to the rest
  struct Turn { float from, by, width; };
  std::vector<Turn> turns;              // hues around from move by that much, all in degrees. Red is 29, yellow 110, green 142, blue 264
  float white = 1.5f;                   // what's this many times as bright as white, in the screen's numbers, is shown as white
  float knee = .9f;                     // lightness from which on brighter things are squeezed together to make room for that
  float vivid = .5f;                    // see fit
  std::function<void(float* lab)> own;  // in place of chroma, contrast, lift and turns
};

// What a screen can't show gets less colorful, and very bright or dark colors also move towards the middle, or they
// would look washed out. The hue stays. vivid says how much of that: 0 keeps the lightness, as Ottosson's "adaptive L0" with
// that for alpha: https://bottosson.github.io/posts/gamutclipping
inline void fit(float* lab, float vivid) {
  lab[0] = std::min(1.f, std::max(0.f, lab[0]));
  const float chroma = std::sqrt(lab[1] * lab[1] + lab[2] * lab[2]), off = lab[0] - .5f, e = .5f + std::abs(off) + vivid * chroma;
  const float to = .5f * (1 + (off < 0 ? -1.f : 1.f) * (e - std::sqrt(std::max(0.f, e * e - 2 * std::abs(off)))));       // the gray it moves towards
  float at[3];
  auto fits = [&](float part) {
    at[0] = to + (lab[0] - to) * part; at[1] = lab[1] * part; at[2] = lab[2] * part;
    float rgb[3];
    from_oklab(at, rgb);
    return std::min({rgb[0], rgb[1], rgb[2]}) >= -.0005f && std::max({rgb[0], rgb[1], rgb[2]}) <= 1.0005f;
  };
  if (fits(1)) return;
  float low = 0, high = 1;
  for (int i = 0; i < 16; i++) { const float half = (low + high) / 2; (fits(half) ? low : high) = half; }
  fits(low);
  std::copy(at, at + 3, lab);
}

// Both colors as a screen's numbers, where 1 is white. What comes in may be brighter.
inline void graded(const Grade& g, const float* in, float* out) {
  float light[3], lab[3];
  for (int k = 0; k < 3; k++) light[k] = to_light(in[k]);
  to_oklab(light, lab);
  if (g.own) g.own(lab);
  else {
    const float chroma = std::sqrt(lab[1] * lab[1] + lab[2] * lab[2]);
    float hue = std::atan2(lab[2], lab[1]) * 57.29578f, turn = 0;
    for (const Grade::Turn& t : g.turns) {
      const float away = std::abs(std::remainder(hue - t.from, 360.f)) / t.width;
      if (away < 1) turn += t.by * (1 - away * away) * (1 - away * away);
    }
    hue += turn;
    const float more = 1 + (g.chroma - 1) * std::min(1.f, chroma / .04f), l = lab[0];
    // an S up to white, which leaves black, middle and white where they are
    if (l < g.middle) lab[0] = g.middle * std::pow(std::max(0.f, l) / g.middle, g.contrast);
    else if (l < 1) lab[0] = 1 - (1 - g.middle) * std::pow((1 - l) / (1 - g.middle), g.contrast);
    lab[0] += g.lift * std::max(0.f, 1 - lab[0]);
    lab[1] = chroma * more * std::cos(hue / 57.29578f); lab[2] = chroma * more * std::sin(hue / 57.29578f);
  }
  const float most = std::cbrt(to_light(g.white));
  if (most > 1 && lab[0] > g.knee) {
    const float steep = (most - g.knee) / (1 - g.knee), t = std::min(1.f, (lab[0] - g.knee) / (most - g.knee));
    const float l = g.knee + (1 - g.knee) * t * steep / (1 + (steep - 1) * t);
    lab[1] *= l / lab[0]; lab[2] *= l / lab[0]; lab[0] = l;
  }
  fit(lab, g.vivid);
  from_oklab(lab, light);
  for (int k = 0; k < 3; k++) out[k] = std::min(1.f, std::max(0.f, to_screen(light[k])));
}

// -------------------------------------------------------------------------- table
// Colors come in as 0 to 1023, where 510 is white, and go out as 0 to 255. The grid's points are closer
// together where it's dark: with 17 of them 32 apart up to 256, 64 up to 512, and 128 above that.
struct ColorTable {
  int points = 17;                      // 17 or 33
  std::vector<std::array<uint16_t, 3>> at;          // 0 to 1020 each: red changes fastest

  static int place(int i, int points) { if (points == 33) { return i <= 16 ? i * 16 : i <= 24 ? 256 + (i - 16) * 32 : 512 + (i - 24) * 64; }
                                        return i <= 8 ? i * 32 : i <= 12 ? 256 + (i - 8) * 64 : 512 + (i - 12) * 128; }
  // which one is before it, and how far from there to the next, in 1/128
  static void find(int v, int points, int& i, int& part) {
    const int fine = points == 33 ? 1 : 0, wide = (v < 256 ? 5 : v < 512 ? 6 : 7) - fine, start = v < 256 ? 0 : v < 512 ? 8 : 12, from = v < 256 ? 0 : v < 512 ? 256 : 512;
    i = (start << fine) + ((v - from) >> wide); part = ((v - from) & ((1 << wide) - 1)) << (7 - wide);
  }
  void make(const Grade& g, int size = 17) {
    points = size; at.resize(size_t(size) * size_t(size) * size_t(size));
    for (int b = 0; b < size; b++) for (int gr = 0; gr < size; gr++) for (int r = 0; r < size; r++) {
      const float in[3] = {float(place(r, size)) / 510, float(place(gr, size)) / 510, float(place(b, size)) / 510}; float out[3];
      graded(g, in, out);
      for (int k = 0; k < 3; k++) at[size_t((b * size + gr) * size + r)][size_t(k)] = uint16_t(out[k] * 1020 + .5f);
    }
  }
  // Along the grid from the corner before it to the one after, the channel that has farthest to go first. That
  // takes four points, and grays only ever mix with grays.
  void look(const int* in, uint8_t* out) const {
    int i[3], part[3], order[3] = {0, 1, 2};
    for (int k = 0; k < 3; k++) find(in[k], points, i[k], part[k]);
    std::stable_sort(order, order + 3, [&](int a, int b) { return part[a] > part[b]; });
    int sum[3] = {64 * 4, 64 * 4, 64 * 4}, before = 128;
    for (int q = 0; q < 4; q++) {
      const int next = q < 3 ? part[order[q]] : 0;
      const auto& c = at[size_t((i[2] * points + i[1]) * points + i[0])];
      for (int k = 0; k < 3; k++) sum[k] += c[size_t(k)] * (before - next);
      if (q < 3) i[order[q]]++;
      before = next;
    }
    for (int k = 0; k < 3; k++) out[k] = uint8_t(std::min(255, sum[k] >> 9));
  }
};

// For the machine: SLOPPY_TABLE_BYTES at an address from Scene::set_aside. Then see apply_colors in looks.h
inline void write_table(void* to, const Grade& g) {
  ColorTable t; t.make(g, SLOPPY_TABLE_SIZE);
  for (uint32_t b = 0; b < SLOPPY_TABLE_SIZE; b++) for (uint32_t gr = 0; gr < SLOPPY_TABLE_SIZE; gr++) for (uint32_t r = 0; r < SLOPPY_TABLE_SIZE; r++) {
    const auto& c = t.at[(b * SLOPPY_TABLE_SIZE + gr) * SLOPPY_TABLE_SIZE + r];
    sloppy_put_point(to, r, gr, b, c[0], c[1], c[2]);
  }
}

}  // namespace sloppy
