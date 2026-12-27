// Ready-made looks, and the machine's settings for one. Distances are in the engine's own
// units, so that they fit the camera.
#pragma once
#include <string>
#include "scene.h"

namespace sloppy {

struct Look {
  // how sloppy, in pixels, and with what
  float budget = 0;
  bool coarse_colors = false, soft_edges = false;
  float coarse_from[3] = {0, 0, 0};     // how far away blocks of 2x2, 4x4 and 8x8 pixels begin
  // how it's drawn
  bool smooth = true;                   // blend between texels
  int flatten = 0;                      // 0 to 3: broader areas of color
  bool ink = false;
  uint32_t ink_color = 0x000000;
  float thick_until = 0, ink_until = 1e9f;          // lines are twice as wide up to here, and end there
  uint32_t paper_color = 0xffffff;
  int fade = 0, grain = 0, wobble = 0;  // 0 to 7, 0 to 7, 0 to 15
  float redraws = 8;                    // how often a second the wobble changes, 0 for never
  uint32_t backdrop = 0x8fa7b8;         // for Scene::backdrop; it fades towards the paper too
};

// false, and look stays as it was, if there's none by that name
inline bool find_look(const std::string& name, Look& look) {
  Look l;
  const bool found = [&] {
    if (name == "plain") return true;
    if (name == "outlines") { l.ink = true; l.thick_until = 1; return true; }
    l.ink = true; l.thick_until = 1; l.coarse_colors = true;
    if (name == "pen")       { l.budget = 4; l.flatten = 1; l.ink_color = 0x302010; l.paper_color = 0xf0e8d8; l.fade = 4; l.grain = 3; l.wobble = 5; l.backdrop = 0xf0e8d8; return true; }
    if (name == "comic")     { l.budget = 6.5f; l.flatten = 1; l.ink_color = 0x101018; l.backdrop = 0xe8c860; return true; }
    if (name == "chalk")     { l.budget = 4; l.flatten = 2; l.ink_color = 0xe8e0d0; l.paper_color = 0x182420; l.fade = 6; l.grain = 4; l.wobble = 4; l.backdrop = 0x182420; return true; }
    if (name == "blueprint") { l.budget = 4; l.flatten = 3; l.ink_color = 0xf0f0f0; l.paper_color = 0x183060; l.fade = 6; l.grain = 2; l.backdrop = 0x183060; return true; }
    return false;
  }();
  if (found) look = l;
  return found;
}

// for Scene::sway
inline float sway_of(const Look& l) { return float(l.wobble) * 3 / 16; }

// distance is how far away the thing being looked at is: 1 in thick_until and the like.
inline void apply(sloppy_t m, const Look& l, const Scene& s, float distance, float seconds) {
  sloppy_settings(m, uint32_t(l.budget * 16), (l.coarse_colors ? SLOPPY_COARSER_COLORS : 0) | (l.soft_edges ? SLOPPY_SOFT_EDGES : 0), 1);
  sloppy_style(m, l.smooth, uint32_t(l.flatten), 0);
  auto depth = [&](float d) { return d <= 0 ? 65535 : s.depth_at(d * distance); };
  sloppy_distance(m, depth(l.coarse_from[0]), depth(l.coarse_from[1]), depth(l.coarse_from[2]));
  sloppy_ink(m, l.ink, l.ink_color, s.depth_at(l.ink_until * distance), depth(l.thick_until));
  sloppy_paper(m, l.paper_color, uint32_t(l.fade), uint32_t(l.grain));
  sloppy_wobble(m, uint32_t(l.wobble), uint32_t(seconds * l.redraws) * 37);
}

// For the map that shadows come from: see Scene::begin_map. What the look does to the picture mustn't happen to that.
inline void apply_map(sloppy_t m, const Scene&, uint32_t map) {
  sloppy_settings(m, 0, 0, 1); sloppy_style(m, 0, 0, 0); sloppy_distance(m, 65535, 65535, 65535);
  sloppy_ink(m, 0, 0, 0, 0); sloppy_paper(m, 0, 0, 0); sloppy_wobble(m, 0, 0);
  sloppy_colors(m, 0, 0, 0); sloppy_map(m, 1); sloppy_picture(m, map);
}
// After apply, for a picture with shadows. sloppy_map(m, 0) takes them away again.
inline bool apply_shadows(sloppy_t m, const Scene& s, uint32_t map) {
  sloppy_sun sun;
  if (!s.sun(sun)) { sloppy_map(m, 0); return false; }
  sloppy_shadows(m, map, &sun, uint32_t(s.softness));
  return true;
}

// After apply too: colors past white if Scene::wide is on, light added right if Light::added_right is, and a grade from
// write_table in grade.h, or 0 for none.
inline void apply_colors(sloppy_t m, const Scene& s, uint32_t table) {
  sloppy_colors(m, s.wide, s.light.added_right, table ? SLOPPY_TABLE(table) : 0);
}

}  // namespace sloppy
