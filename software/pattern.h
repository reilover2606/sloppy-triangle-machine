/* The pattern that styles look things up in (engine/recipes.h), 256x256 and good to repeat: blotches in red, grain in green,
 * and 8x8 thresholds for dots in blue. A board and a PC must get exactly the same one, so whoever includes this turns off
 * merging a multiply and an add into one step, with #pragma GCC optimize("fp-contract=off") before it, or -ffp-contract=off. */
#ifndef SLOPPY_PATTERN_H
#define SLOPPY_PATTERN_H
#include <stdint.h>

static inline float sloppy_pattern_random(int x, int y, int seed) {
  uint32_t v = (uint32_t)(x * 1619 + y * 31337 + seed * 6971);
  v = (v ^ v >> 13) * 0x5bd1e995u; v = (v ^ v >> 15) * 0x27d4eb2fu;
  return (float)((v ^ v >> 14) & 0xffff) / 65535;
}
/* smooth between points this many texels apart */
static inline float sloppy_pattern_noise(int x, int y, int cell, int seed) {
  const int n = 256 / cell, i = x / cell, j = y / cell, i1 = (i + 1) % n, j1 = (j + 1) % n;
  float s = ((float)(x % cell) + .5f) / (float)cell, t = ((float)(y % cell) + .5f) / (float)cell;
  s = s * s * (3 - 2 * s); t = t * t * (3 - 2 * t);
  return (sloppy_pattern_random(i, j, seed) * (1 - s) + sloppy_pattern_random(i1, j, seed) * s) * (1 - t)
       + (sloppy_pattern_random(i, j1, seed) * (1 - s) + sloppy_pattern_random(i1, j1, seed) * s) * t;
}
static inline uint32_t sloppy_pattern_byte(float v) { v = v * 255 + .5f; return v < 0 ? 0 : v > 255 ? 255 : (uint32_t)v; }
/* a texel: 0xffrrggbb */
static inline uint32_t sloppy_pattern(int x, int y) {
  const float blotch = .5f + 1.5f * (.5f * sloppy_pattern_noise(x, y, 64, 1) + .28f * sloppy_pattern_noise(x, y, 32, 2)
                                   + .14f * sloppy_pattern_noise(x, y, 16, 3) + .08f * sloppy_pattern_noise(x, y, 8, 4) - .5f);
  const float grain = .5f + 1.2f * (.6f * sloppy_pattern_noise(x, y, 4, 5) + .4f * sloppy_pattern_noise(x, y, 2, 6) - .5f);
  int order = 0, b;
  for (b = 0; b < 3; b++) order = order * 4 + ((x >> b & 1) ^ (y >> b & 1)) * 2 + (y >> b & 1);
  return 0xff000000u | sloppy_pattern_byte(blotch) << 16 | sloppy_pattern_byte(grain) << 8 | sloppy_pattern_byte(((float)order + .5f) / 64);
}
#endif
