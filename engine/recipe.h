// Recipes: small programs that work out a pixel's color, in place of the machine's fixed texture, light, shine and bumps.
// This turns one from text into what the machine reads. It's on its way: so far only the answer key runs them, not the circuit.
//
//   every block                       ; what's here runs once for each block of pixels that share a color
//     dp3.sat r1.w, normal, sunward
//   every pixel                       ; and this for each pixel. Registers keep what the block left in them
//     tex r0, uv, image0
//     mul out.xyz, r0, r1.w
//
// Everything is four numbers, x y z w, from -32 to 32 in steps of 1/4096. After a source, .xyzw picks and repeats them, and a minus
// goes in front; after a target it says which to change. A number by itself is all four, and (1 .5 0) is x, y and z. ; starts a comment.
//
//   mov a          add a, b        mul a, b        mad a, b, c   a * b + c        dp3 a, b    a.x*b.x + a.y*b.y + a.z*b.z
//   min a, b       max a, b        ge a, b   1 where a >= b, or 0                 mix a, b, t   a + (b - a) * t
//   frc a   what's after the point                 rcp a   1 / a.x       rsq a   1 / root of a.x       log a, exp a   of a.x, base 2
//   tex place, image0 [, offset]   place is uv, and offset is added to it; 1 is the whole image. Or any other: from -1 to 1 across the image,
//                                  and z, rounded, is how many sizes smaller. w is 1, 0 for a hole, and 1/2 where image0 glows
//   kill a, b      no pixel where a.x < b.x
//
// .x2 .x4 .half after a name multiply its result, .sat keeps it from 0 to 1.
//
// Sources: r0 to r7; color, the corners' colors blended, 1 for 128 of 255, and in w how much of the light is the sun's; uv; pos, the pixel's
// place on the screen in 64 pixels, and its depth from 0 to 1 in z; in0 to in3, whatever the corners bring along, from -1 to 1;
// c0 to c7, the material's. define NAME c3 gives something a better name. The result goes into out: a color, 1 is white, and in w how much the sun's shadow
// takes away, which is color.w unless you change it.
#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <map>
#include <sstream>
#include <string>
#include <vector>

namespace sloppy {

// 64 bits a step: kind 5, image 2, scale 2, sat 1, target 4, which of it 4, then three sources of 14: what 5, picks 8, minus 1; and offset 1
enum class Step { mov, add, mul, mad, dp3, min, max, ge, mix, frc, rcp, rsq, log, exp, tex, kill };

struct Recipe {
  std::vector<uint64_t> block, pixel;
  int32_t numbers[32] = {};            // written in the program itself
  uint32_t taken = 0;                  // which of those
  // in memory: {steps for a block | for a pixel << 16}, 12 bytes of nothing, the numbers, the steps. A multiple of 64
  std::vector<uint8_t> bytes() const {
    std::vector<uint8_t> b((144 + 8 * (block.size() + pixel.size()) + 63) / 64 * 64);
    const uint32_t head = uint32_t(block.size() | pixel.size() << 16);
    memcpy(&b[0], &head, 4); memcpy(&b[16], numbers, sizeof numbers);
    if (!block.empty()) memcpy(&b[144], block.data(), 8 * block.size());
    if (!pixel.empty()) memcpy(&b[144 + 8 * block.size()], pixel.data(), 8 * pixel.size());
    return b;
  }
};

// Returns what's wrong with it, or nothing.
inline std::string write_recipe(const std::string& text, Recipe& out) {
  static const std::map<std::string, std::pair<Step, int>> kinds = {
    {"mov", {Step::mov, 1}}, {"add", {Step::add, 2}}, {"mul", {Step::mul, 2}}, {"mad", {Step::mad, 3}}, {"dp3", {Step::dp3, 2}}, {"min", {Step::min, 2}}, {"max", {Step::max, 2}},
    {"ge", {Step::ge, 2}}, {"mix", {Step::mix, 3}}, {"frc", {Step::frc, 1}}, {"rcp", {Step::rcp, 1}}, {"rsq", {Step::rsq, 1}}, {"log", {Step::log, 1}}, {"exp", {Step::exp, 1}},
    {"tex", {Step::tex, 2}}, {"kill", {Step::kill, 2}}};
  std::map<std::string, std::string> names;
  std::istringstream lines(text);
  std::string line; int at = 0; bool every_pixel = true;
  out = Recipe();
  while (std::getline(lines, line)) {
    at++;
    auto wrong = [&](const std::string& what) { return "line " + std::to_string(at) + ": " + what; };
    line = line.substr(0, line.find(';'));
    for (char& c : line) if (c == ',' || c == '\t' || c == '\r') c = ' ';
    std::istringstream in(line);
    std::vector<std::string> w; std::string word;
    while (in >> word) if (!w.empty() && w.back()[0] == '(' && w.back().back() != ')') w.back() += " " + word; else w.push_back(word);
    if (w.empty()) continue;
    if (w[0] == "every") {
      if (w.size() != 2 || (w[1] != "block" && w[1] != "pixel")) return wrong("every block, or every pixel");
      if (w[1] == "block" && !out.pixel.empty()) return wrong("what's for a block comes first");
      every_pixel = w[1] == "pixel"; continue;
    }
    if (w[0] == "define") { if (w.size() != 3) return wrong("define NAME WHAT"); names[w[1]] = w[2]; continue; }
    std::istringstream parts(w[0]); std::string part; std::getline(parts, part, '.');
    if (!kinds.count(part)) return wrong("there's no " + part);
    const Step kind = kinds.at(part).first; const int many = kinds.at(part).second;
    uint64_t scale = 0, sat = 0;
    while (std::getline(parts, part, '.')) { if (part == "x2") scale = 1; else if (part == "x4") scale = 2; else if (part == "half") scale = 3; else if (part == "sat") sat = 1; else return wrong("there's no ." + part); }
    // {what, picks}, or 32 for something that isn't there
    auto split = [&](std::string s, uint64_t& what, std::string& picks) {
      const size_t dot = s.find('.'); picks = dot == std::string::npos ? "" : s.substr(dot + 1); s = s.substr(0, dot);
      if (names.count(s)) s = names[s];
      auto numbered = [&](const char* name, int first, int count) {
        const size_t l = strlen(name);
        if (s.size() == l + 1 && s.compare(0, l, name) == 0 && s[l] >= '0' && s[l] < '0' + count) { what = uint64_t(first + s[l] - '0'); return true; }
        return false;
      };
      what = 32;
      if (s == "color") what = 8; else if (s == "uv") what = 9; else if (s == "pos") what = 10; else numbered("r", 0, 8) || numbered("in", 12, 4) || numbered("c", 16, 8);
    };
    const bool aims = kind != Step::kill;
    size_t next = 1;
    uint64_t target = 0, mask = 0;
    if (aims) {
      if (w.size() < 2) return wrong("a target is missing");
      std::string picks; const std::string to = w[next++];
      if (to.substr(0, to.find('.')) == "out") { target = 8; picks = to.size() > 3 ? to.substr(4) : ""; } else { split(to, target, picks); if (target > 7) return wrong("nothing can be written to " + to); }
      if (picks.empty()) mask = 15;
      for (char c : picks) { const char* p = strchr("xyzw", c); if (!p) return wrong("there's no ." + picks); mask |= 1u << (p - "xyzw"); }
    }
    uint64_t step = uint64_t(kind) | scale << 7 | sat << 9 | target << 10 | mask << 14, image = 0;
    const size_t given = w.size() - next;
    if (kind == Step::tex && given != 2 && given != 3) return wrong("tex takes a place, an image and maybe an offset");
    if (kind != Step::tex && given != size_t(many)) return wrong(w[0] + " takes " + std::to_string(many) + (many == 1 ? " source" : " sources"));
    for (int s = 0; next < w.size(); next++) {
      std::string from = w[next];
      if (kind == Step::tex && s == 1 && !(image & 4)) {
        if (names.count(from)) from = names[from];
        if (from.size() != 6 || from.compare(0, 5, "image") != 0 || from[5] < '0' || from[5] > '3') return wrong("which image?");
        image = 4 | uint64_t(from[5] - '0'); continue;
      }
      uint64_t minus = 0, what; std::string picks; int turn[4] = {0, 1, 2, 3};
      char* end; const float number = std::strtof(from.c_str(), &end);
      if (from[0] == '(') {                                   // three, which begin a new four
        if (from.back() != ')') return wrong("a ) is missing");
        std::istringstream three(from.substr(1, from.size() - 2)); float n[3];
        if (!(three >> n[0] >> n[1] >> n[2]) || std::max({std::fabs(n[0]), std::fabs(n[1]), std::fabs(n[2])}) >= 32) return wrong("three numbers below 32, as in (1 .5 0)");
        int k = 0;
        while (k < 32 && out.taken >> k & 7) k += 4;
        if (k == 32) return wrong("more than 8 different (x y z)");
        for (int i = 0; i < 3; i++) out.numbers[k + i] = int32_t(std::lround(n[i] * 4096));
        out.taken |= 7u << k; what = uint64_t(24 + k / 4);
      } else if (!*end) {                                     // a number: the same one is kept once
        if (!(std::fabs(number) < 32)) return wrong(from + " is too large");
        const int32_t v = int32_t(std::lround(number * 4096)); int k = 0;
        while (k < 32 && !(out.taken >> k & 1 && out.numbers[k] == v)) k++;
        if (k == 32) {                                        // the fourth of a (x y z) first, then the last ones
          for (int i = 3; i < 32; i += 4) if (k == 32 && !(out.taken >> i & 1) && out.taken >> (i - 3) & 1) k = i;
          for (int i = 31; i >= 0; i--) if (k == 32 && !(out.taken >> i & 1)) k = i;
          if (k == 32) return wrong("more than 32 different numbers");
          out.numbers[k] = v; out.taken |= 1u << k;
        }
        what = uint64_t(24 + k / 4); for (int& t : turn) t = k % 4;
      } else {
        if (from[0] == '-') { minus = 1; from = from.substr(1); }
        split(from, what, picks);
        if (what > 31) return wrong("there's no " + from);
        if (picks.size() > 4) return wrong("there's no ." + picks);
        for (size_t k = 0; k < 4 && !picks.empty(); k++) { const char* p = strchr("xyzw", picks[std::min(k, picks.size() - 1)]); if (!p) return wrong("there's no ." + picks); turn[k] = int(p - "xyzw"); }
      }
      const uint64_t source = what | uint64_t(turn[0] | turn[1] << 2 | turn[2] << 4 | turn[3] << 6) << 5 | minus << 13;
      step |= source << (18 + 14 * s++);
      if (kind == Step::tex && s == 2) { if ((step >> 18 & 31) != 9) return wrong("only uv can have an offset"); step |= 1ull << 60; }
    }
    step |= (image & 3) << 5;
    (every_pixel ? out.pixel : out.block).push_back(step);
  }
  if (out.block.size() + out.pixel.size() > 256) return "more than 256 steps";
  return "";
}

}  // namespace sloppy
