// A style for the board's program. The rocks' textures are gray, so the material gives them their color, in c4.
#pragma once
#include <string>
#include "../engine/recipes.h"

inline std::string demo_style(const std::string& name) {
  std::string s = sloppy::style_recipe(name, sloppy::Lighting::corners, false, false, true);
  const std::string gain = "mul r0.xyz, r0, c3.y";
  const size_t at = s.find(gain);
  return at == std::string::npos ? "" : s.replace(at, gain.size(), "mul r0.xyz, r0, c4");
}
