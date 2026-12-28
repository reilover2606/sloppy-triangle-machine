// Recipes nobody would write, to test the circuits that run them
#pragma once
#include <algorithm>
#include <random>
#include <string>
#include <vector>
#include "../engine/recipe.h"

inline std::string random_recipe(std::mt19937& rng, int most) {
  static const char* const kinds[] = {"mov", "add", "mul", "mad", "dp3", "min", "max", "ge", "mix", "frc", "rcp", "rsq", "log", "exp", "tex", "tex", "tex", "kill"};
  static const int sources[] = {1, 2, 2, 3, 2, 2, 2, 2, 3, 1, 1, 1, 1, 1, 0, 0, 0, 2};
  static const char* const inputs[] = {"color", "uv", "pos", "in0", "in1", "in2", "in3", "c0", "c1", "c2", "c3", "c4", "c5", "c6", "c7"};
  static const char* const ends[] = {"", "", "", ".x2", ".x4", ".half", ".sat", ".half.sat"};
  std::string s; std::vector<int> full;                    // registers with all four written
  auto source = [&](bool minus) {
    std::string r = minus && rng() % 3 == 0 ? "-" : "";
    if (rng() % 8 == 0) return std::string(rng() % 2 ? "" : "-") + std::to_string(rng() % 32) + "." + std::to_string(rng() % 100);
    r += !full.empty() && rng() % 3 ? "r" + std::to_string(full[rng() % full.size()]) : inputs[rng() % 15];
    if (rng() % 2) { r += "."; for (unsigned k = 1 + rng() % 4; k; k--) r += "xyzw"[rng() % 4]; }
    return r;
  };
  auto part = [&](int n) {
    for (int i = 0; i < n; i++) {
      const size_t k = rng() % 18;
      if (k == 17 && rng() % 3) continue;
      s += std::string(" ") + kinds[k];
      if (k == 17) { s += " " + source(true) + ", " + (rng() % 3 ? "-" + std::to_string(rng() % 20) : source(true)) + "\n"; continue; }     // often it hardly ever happens, or in every other block
      s += ends[rng() % 8];
      const int to = int(rng() % 9); unsigned mask = rng() % 2 ? 15 : 1 + rng() % 15;
      s += to == 8 ? " out." : " r" + std::to_string(to) + "."; for (unsigned c = 0; c < 4; c++) if (mask >> c & 1) s += "xyzw"[c];
      if (k >= 14) { const bool uv = rng() % 2; s += ", " + (uv ? "uv" : source(true)) + ", image" + std::to_string(rng() % 4); if (uv && rng() % 2) s += ", " + source(true); }
      for (int q = 0; q < sources[k]; q++) s += ", " + source(true);
      s += "\n";
      if (to < 8 && mask == 15 && std::find(full.begin(), full.end(), to) == full.end()) full.push_back(to);
    }
  };
  if (rng() % 4 == 0) { s += "every block\n"; part(1 + int(rng() % unsigned(most))); return s + " mul out, " + source(true) + ", .3\n"; }      // nothing for each pixel
  if (rng() % 2) { s += "every block\n"; part(1 + int(rng() % unsigned(most))); }
  s += "every pixel\n"; part(int(rng() % unsigned(most)));
  if (rng() % 3) s += " mov.half out.xyz, " + source(true) + "\n"; else s += " mul out, " + source(true) + ", .3\n";
  return s;
}
