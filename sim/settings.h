// The machine's memory formats read back for the answer key: its registers and its triangles.
#pragma once
#include "golden.h"
#include "../software/sloppy.h"

template <class Read> Config settings_in(Read read) {
  Config c;
  const uint32_t set = read(SLOPPY_SET), style = read(SLOPPY_STYLE), far01 = read(SLOPPY_FAR01), ink = read(SLOPPY_INK), depth = read(SLOPPY_INK_DEPTH),
                 paper = read(SLOPPY_PAPER), wobble = read(SLOPPY_WOBBLE);
  c.budget = set & 127; c.lod = set & SLOPPY_FEWER_TRIANGLES; c.coarse = set & SLOPPY_COARSER_COLORS; c.soft = set & SLOPPY_SOFT_EDGES;
  c.coarse_light = set & SLOPPY_COARSER_LIGHT; c.shade_clocks = set >> 16 & 255; c.textures = 1;
  c.smooth = style & 1; c.flatten = style >> 1 & 3; c.bands = style >> 4 & 7;
  c.far[0] = far01 & 0xffff; c.far[1] = far01 >> 16; c.far[2] = read(SLOPPY_FAR2) & 0xffff;
  c.ink = ink >> 24 & 1; c.ink_color = ink & 0xffffff; c.ink_from = depth & 0xffff; c.ink_thick = depth >> 16;
  c.paper_color = paper & 0xffffff; c.fade = paper >> 24 & 7; c.paper = paper >> 28 & 7; c.wobble = wobble & 15; c.phase = wobble >> 4 & 255;
  return c;
}
inline Tri triangle_at(const uint8_t* p, bool textured = true) {
  auto half = [&](int i) { return p[i] | p[i + 1] << 8; };
  Tri t;
  for (int q = 0; q < 3; q++) {
    t.x[q] = int16_t(half(2 * q)); t.y[q] = int16_t(half(6 + 2 * q)); t.z[q] = half(21 + 2 * q);
    if (textured) { t.u[q] = half(32 + 2 * q); t.v[q] = half(38 + 2 * q); }
    for (int j = 0; j < 3; j++) t.c[q][j] = p[14 + 3 * q - j];
  }
  if (textured) {
    memcpy(&t.texture, p + 44, 4); t.perspective = p[48] & 1; t.holes = p[48] & 2; t.fine = p[48] & 4; t.glow = p[48] & 8; t.surface = p[48] >> 4; t.opacity = p[49]; t.shadow = p[50] & 1;
    memcpy(&t.light, p + 52, 4); memcpy(&t.lu, p + 56, 4); memcpy(&t.lv, p + 60, 4);
  }
  return t;
}
