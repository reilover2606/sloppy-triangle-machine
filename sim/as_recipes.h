// Turns a list of triangles with the machine's own light, shine and bumps into one where recipes do that, to see whether they look the
// same and what they cost.
#pragma once
#include <map>
#include <tuple>
#include "settings.h"
#include "../engine/recipes.h"

class AsRecipes {
 public:
  // free: where there's room, a multiple of 64: 64 bytes for each triangle, and some
  AsRecipes(uint8_t* memory, uint32_t free) : memory_(memory), start_(free) {}
  void rewrite(uint32_t list, uint32_t count, bool squares) {
    uint32_t extra = start_; free_ = start_ + 64 * count; programs_.clear(); materials_.clear();
    for (uint32_t i = 0; i < count; i++, extra += 64) {
      uint8_t* at = memory_ + list + 64 * i;
      const Tri t = triangle_at(at);
      const bool bumps = (t.light & 24) == 24, shine = !bumps && t.light & 16;
      if (!t.texture || (t.light && !bumps && !shine)) continue;             // no light maps
      const sloppy::Lit lit = bumps ? sloppy::Lit::bumps : !shine ? sloppy::Lit::plain : t.light & 32 ? sloppy::Lit::gloss : sloppy::Lit::metal;
      const uint32_t picture = bumps ? (t.light & ~63u) | (t.light & 1) << 4 | (t.texture & 15) : sloppy_texture(t.light & ~63u, t.light & 15);
      uint32_t bits[17] = {};
      for (int k = 0; k < 48; k++) {
        const int corner = k / 16, which = k % 16;
        const int place = which < 2 ? int((which ? t.lv : t.lu) >> (10 * corner) & 1023) - 512 : 0;
        // a shine's place already has half a texel taken off
        const int v = !t.light ? 0 : which == 2 ? (bumps ? 511 : 0) : which > 2 ? 0 : std::min(511, place + (shine ? 512 >> (10 - (t.light & 15)) : 0));
        const uint64_t w = uint64_t(v & 1023) << (k * 10 % 32);
        bits[k * 10 / 32] |= uint32_t(w); bits[k * 10 / 32 + 1] |= uint32_t(w >> 32);
      }
      bits[15] = material(lit, t.glow, t.holes, squares, t.texture, picture);
      memcpy(memory_ + extra, bits, 64);
      const uint32_t light = extra | 15; memcpy(at + 52, &light, 4);
    }
  }
 private:
  uint8_t* memory_; uint32_t start_, free_ = 0;
  std::map<std::tuple<sloppy::Lit, bool, bool, bool>, uint32_t> programs_;
  std::map<std::tuple<uint32_t, uint32_t, uint32_t>, uint32_t> materials_;
  uint32_t material(sloppy::Lit lit, bool glows, bool holes, bool squares, uint32_t texture, uint32_t picture) {
    auto p = programs_.find({lit, glows, holes, squares});
    if (p == programs_.end()) {
      sloppy::Recipe r;
      const std::string wrong = sloppy::write_recipe(sloppy::as_recipe(lit, glows, holes, squares), r);
      if (!wrong.empty()) { printf("FAILED: %s\n", wrong.c_str()); exit(1); }
      const auto b = r.bytes();
      memcpy(memory_ + free_, b.data(), b.size());
      p = programs_.insert({{lit, glows, holes, squares}, free_}).first; free_ += uint32_t(b.size());
    }
    auto m = materials_.find({p->second, texture, picture});
    if (m == materials_.end()) {
      const uint32_t b[48] = {p->second, texture, picture};
      memcpy(memory_ + free_, b, 192);
      m = materials_.insert({{p->second, texture, picture}, free_}).first; free_ += 192;
    }
    return m->second;
  }
};
