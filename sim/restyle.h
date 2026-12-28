// Gives a game that knows nothing about recipes one of the styles in engine/recipes.h: turns a finished list of triangles into one where
// recipes work out the colors, with the game's textures, and the light it has in the corners or in light maps.
#pragma once
#include <cmath>
#include <map>
#include <string>
#include <tuple>
#include "settings.h"
#include "../engine/recipes.h"

class Restyle {
 public:
  static const uint32_t BYTES = 8u << 20;      // room for everything: 64 bytes for each of up to 65536 triangles, and the rest
  // free: where that room is, a multiple of 4096. light, brighter: how much more light, and how much brighter the textures. Games often have dark ones. shared: see style_recipe
  Restyle(uint8_t* memory, uint32_t free, const std::string& style, float light, float brighter, bool shared) : memory_(memory), pattern_(free), style_(style), light_(light), brighter_(brighter), shared_(shared) {
    for (uint32_t y = 0; y < 256; y++) for (uint32_t x = 0; x < 256; x++) { const uint32_t t = sloppy::pattern_texel(int(x), int(y)); memcpy(memory_ + pattern_ + sloppy_texel(2, 0, x, y), &t, 4); }
    programs_at_ = (free + uint32_t(sloppy_texture_bytes(2)) + 4095) & ~4095u;       // its smaller sizes stay empty: styles never ask for them here
    extras_ = free + (3u << 20); materials_at_ = extras_ + (4u << 20);
  }
  static bool exists(const std::string& style) { return !sloppy::style_recipe(style, sloppy::Lighting::map, false, false, false).empty(); }
  // how many it changed. What's flat in front of everything, like a status bar, stays as it is
  uint32_t rewrite(uint32_t list, uint32_t count) {
    materials_.clear();
    uint32_t changed = 0;
    for (uint32_t i = 0; i < count && i < 65536; i++) {
      uint8_t* at = memory_ + list + 64 * i;
      const Tri t = triangle_at(at);
      const bool map = t.light != 0;
      if (!t.texture || (t.fine && t.holes) || t.opacity || (t.light & 16)) continue;
      uint32_t bits[17] = {};
      if (map) {
        int place[2][3];                       // on the light map, in 1/256 of its texels, from the middle of the first
        for (int k = 0; k < 2; k++) {
          for (int q = 0; q < 3; q++) place[k][q] = (int32_t(uint32_t(((k ? t.v : t.u)[q] << 4 >> (t.light & 15)) + (k ? t.lv : t.lu)) << 11) >> 11) + 128;
          const int whole = floordiv(std::min({place[k][0], place[k][1], place[k][2]}), 1 << 18) << 18;       // it repeats after 1024
          for (int& p : place[k]) p -= whole;
        }
        for (int q = 0; q < 3; q++) for (int k = 0; k < 2; k++) {
          const double p = (std::min(place[k][q], (1 << 18) - 1) / double(1 << 17) - 1) * 511;
          const int rough = int(std::floor(p)), fine = std::min(511, int((p - rough) * 512));
          put(bits, q * 16 + k, rough); put(bits, q * 16 + 4 + k, fine);
        }
      }
      bits[15] = material(map ? sloppy::Lighting::map : sloppy::Lighting::corners, t.glow, t.holes, t.texture, map ? sloppy_texture(t.light & ~63u, 0) : 0);
      const uint32_t extra = extras_ + 64 * i, light = extra | 15;
      memcpy(memory_ + extra, bits, 64); memcpy(at + 52, &light, 4);
      changed++;
    }
    return changed;
  }
  size_t materials() const { return materials_.size(); }
 private:
  uint8_t* memory_; uint32_t pattern_, programs_at_, extras_, materials_at_; std::string style_; float light_, brighter_; bool shared_;
  std::map<std::tuple<sloppy::Lighting, bool, bool>, uint32_t> programs_;
  std::map<std::tuple<uint32_t, uint32_t, uint32_t>, uint32_t> materials_;
  static void put(uint32_t* bits, int which, int v) {
    const uint64_t w = uint64_t(v & 1023) << (which * 10 % 32);
    bits[which * 10 / 32] |= uint32_t(w); bits[which * 10 / 32 + 1] |= uint32_t(w >> 32);
  }
  uint32_t material(sloppy::Lighting light, bool glows, bool holes, uint32_t texture, uint32_t map) {
    auto p = programs_.find({light, glows, holes});
    if (p == programs_.end()) {
      sloppy::Recipe r;
      const std::string wrong = sloppy::write_recipe(sloppy::style_recipe(style_, light, glows, holes, shared_), r);
      if (!wrong.empty()) { printf("FAILED: %s\n", wrong.c_str()); exit(1); }
      const auto b = r.bytes();
      memcpy(memory_ + programs_at_, b.data(), b.size());
      p = programs_.insert({{light, glows, holes}, programs_at_}).first; programs_at_ += uint32_t(b.size());
    }
    auto m = materials_.find({p->second, texture, map});
    if (m == materials_.end()) {
      uint32_t b[48] = {p->second, texture, map, sloppy_texture(pattern_, 2)};
      b[8 + 12] = uint32_t(int32_t(light_ * 4096)); b[8 + 13] = uint32_t(int32_t(brighter_ * 4096));
      const uint32_t at = materials_at_ + 192 * uint32_t(materials_.size());
      if (materials_.size() == 5000) { printf("FAILED: too many materials\n"); exit(1); }
      memcpy(memory_ + at, b, 192);
      m = materials_.insert({{p->second, texture, map}, at}).first;
    }
    return m->second;
  }
};
