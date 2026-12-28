// Recipes: small programs that work out a pixel's color, in place of the machine's fixed texture, light, shine and bumps.
// This turns one from text into what the machine reads. rtl/kitchen.v runs them.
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
// takes away, which is color.w unless you change it. A register, and out.xyz, must be written before it's read.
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

// 64 bits a step: kind 4, whether it's the last one 1, image 2, scale 2, sat 1, target 4, which of it 4, then three sources of 14: what 5, picks 8, minus 1;
// offset 1; and for each source whether it's a register as the block left it. The writer works that out, and the machine then only has to look in the right place.
// what 8 is color, but out if it's the block's.
// A step also says whether the next one can start without waiting for it, in bit 46 for a texture and bit 60 for others: see hurry_recipe.
enum class Step { mov, add, mul, mad, dp3, min, max, ge, mix, frc, rcp, rsq, log, exp, tex, kill };

struct Recipe {
  std::vector<uint64_t> block, pixel;
  int32_t numbers[32] = {};            // written in the program itself
  uint32_t taken = 0;                  // which of those
  uint32_t block_needs = 0, pixel_needs = 0;      // which inputs each part reads: bit 0 color, 1 uv, 2 pos, 4 to 7 in0 to in3. A texture at uv needs none
  bool own_sun = false;                // it writes out.w
  bool alike = false;                  // it writes all of out for the block, and has nothing for each pixel: they are all the same then, and don't have to go to the kitchen
  // in memory: {steps for a block | for a pixel << 16}, {what a block needs | a pixel << 8 | own_sun << 16 | it can kill << 17 | alike << 18}, 8 bytes of nothing, the numbers, the steps. A multiple of 64
  bool kills() const {
    for (auto* part : {&block, &pixel}) for (uint64_t s : *part) if (Step(s & 15) == Step::kill) return true;
    return false;
  }
  std::vector<uint8_t> bytes() const {
    std::vector<uint8_t> b((144 + 8 * (block.size() + pixel.size()) + 63) / 64 * 64);
    const uint32_t head = uint32_t(block.size() | pixel.size() << 16);
    const uint32_t needs = block_needs | pixel_needs << 8 | uint32_t(own_sun) << 16 | uint32_t(kills()) << 17 | uint32_t(alike) << 18;
    memcpy(&b[0], &head, 4); memcpy(&b[4], &needs, 4); memcpy(&b[16], numbers, sizeof numbers);
    if (!block.empty()) memcpy(&b[144], block.data(), 8 * block.size());
    if (!pixel.empty()) memcpy(&b[144 + 8 * block.size()], pixel.data(), 8 * pixel.size());
    return b;
  }
};

// Which parts of a pixel's or block's own registers a step reads: {register, mask} for each source, or -1
inline void what_it_reads(uint64_t s, int reg[3], uint32_t part[3]) {
  const Step kind = Step(s & 15);
  const int many = kind == Step::mad || kind == Step::mix ? 3 : kind == Step::mov || (kind >= Step::frc && kind <= Step::exp) ? 1 : kind == Step::tex ? 1 + int(s >> 60 & 1) : 2;
  for (int k = 0; k < 3; k++) {
    const int what = int(s >> (18 + 14 * k) & 31);
    reg[k] = -1; part[k] = 0;
    if (k >= many || what > 7) continue;
    const uint32_t wants = kind == Step::dp3 ? 7u : kind == Step::tex ? (k ? 3u : 7u) : kind == Step::kill || (kind >= Step::rcp && kind <= Step::exp) ? 1u : uint32_t(s >> 14 & 15);
    reg[k] = what;
    for (int c = 0; c < 4; c++) if (wants >> c & 1) part[k] |= 1u << (s >> (23 + 14 * k + 2 * c) & 3);
  }
}
// Whether b needn't wait until a, some steps before it, is done
inline bool steps_apart(uint64_t a, uint64_t b) {
  int reg[3]; uint32_t part[3];
  what_it_reads(b, reg, part);
  for (int k = 0; k < 3; k++) if (reg[k] == int(a >> 10 & 15) && !(b >> (61 + k) & 1) && part[k] & uint32_t(a >> 14 & 15)) return false;
  return Step(b & 15) == Step::kill || Step(a & 15) == Step::kill || (a >> 10 & 15) != (b >> 10 & 15) || !(a >> 14 & b >> 14 & 15);
}
// Which steps the next one needn't wait for. A result takes 14 clocks, and one that isn't waited for lets its thread go on after 5, so the
// next two steps mustn't need it. Textures are asked for together if they have different images and none needs another; the last of them waits for all.
inline std::vector<char> hurried_steps(const std::vector<uint64_t>& steps) {
  const size_t n = steps.size();
  std::vector<char> goes(n, 0);
  for (size_t i = n; i-- > 0;) {
    const Step kind = Step(steps[i] & 15);
    if (i + 1 >= n || kind == Step::kill || !steps_apart(steps[i], steps[i + 1])) continue;
    if (kind == Step::tex) {
      bool fine = Step(steps[i + 1] & 15) == Step::tex;
      for (size_t j = i + 1; fine && j < n && Step(steps[j] & 15) == Step::tex; j++) { fine = steps_apart(steps[i], steps[j]) && (steps[i] >> 5 & 3) != (steps[j] >> 5 & 3); if (!goes[j]) break; }
      goes[i] = fine;
    } else goes[i] = !goes[i + 1] || (i + 2 < n && steps_apart(steps[i], steps[i + 2]));
  }
  return goes;
}
inline void hurry_recipe(std::vector<uint64_t>& steps) {
  const std::vector<char> goes = hurried_steps(steps);
  for (size_t i = 0; i < steps.size(); i++) if (goes[i]) steps[i] |= 1ull << (Step(steps[i] & 15) == Step::tex ? 46 : 60);
}
// Puts steps in the order that takes a thread the least time, without changing what comes out: a step stays behind those whose results it needs, or
// writes over, and before those that write over what it reads. Everything is tried at every other place as long as that helps.
inline void sort_recipe(std::vector<uint64_t>& steps) {
  const int n = int(steps.size());
  if (n < 3) return;
  auto clocks = [&](const std::vector<int>& order) {
    std::vector<uint64_t> now; for (int i : order) now.push_back(steps[size_t(i)]);
    const std::vector<char> goes = hurried_steps(now);
    int sum = 0;
    for (size_t i = 0; i < now.size(); i++) sum += goes[i] ? 5 : Step(now[i] & 15) == Step::tex ? 60 : 14;
    return sum + (Step(now.back() & 15) == Step::tex ? 14 : 0);
  };
  std::vector<char> before(size_t(n * n), 0);                // before[i * n + j]: i has to stay before j
  for (int i = 0; i < n; i++) for (int j = i + 1; j < n; j++) {
    int reg[3]; uint32_t part[3];
    what_it_reads(steps[size_t(i)], reg, part);
    bool keep = !steps_apart(steps[size_t(i)], steps[size_t(j)]);
    if (Step(steps[size_t(j)] & 15) != Step::kill) for (int k = 0; k < 3; k++)
      if (reg[k] == int(steps[size_t(j)] >> 10 & 15) && !(steps[size_t(i)] >> (61 + k) & 1) && part[k] & uint32_t(steps[size_t(j)] >> 14 & 15)) keep = true;
    before[size_t(i * n + j)] = keep;
  }
  std::vector<int> order; for (int i = 0; i < n; i++) order.push_back(i);
  int best = clocks(order);
  for (int length = 1; length <= 3; length++) for (bool again = true; again;) {      // one step at a time, or two or three neighbours
    again = false;
    for (int i = 0; i + length <= n; i++) for (int way = -1; way <= 1; way += 2) {
      std::vector<int> tried = order; int kept = best; std::vector<int> found;
      for (int at = i, moves = 0; moves < 40; at += way, moves++) {
        const int other = way > 0 ? at + length : at - 1;    // the one that they change places with
        if (other < 0 || other >= n) break;
        bool may = true;
        for (int k = at; k < at + length; k++) may = may && !(way > 0 ? before[size_t(tried[size_t(k)] * n + tried[size_t(other)])] : before[size_t(tried[size_t(other)] * n + tried[size_t(k)])]);
        if (!may) break;
        if (way > 0) std::rotate(tried.begin() + at, tried.begin() + other, tried.begin() + other + 1);
        else std::rotate(tried.begin() + other, tried.begin() + at, tried.begin() + at + length);
        const int now = clocks(tried);
        if (now < kept) { kept = now; found = tried; }
      }
      if (!found.empty()) { order = found; best = kept; again = true; }
    }
  }
  std::vector<uint64_t> sorted; for (int i : order) sorted.push_back(steps[size_t(i)]);
  steps = sorted;
}
// Which registers a step reads as the block left them, what inputs there are to bring, and which step is the last. Returns what's wrong.
inline std::string finish_recipe(Recipe& out, const std::vector<int>& block_lines, const std::vector<int>& pixel_lines, bool sorted) {
  uint32_t from_block[9] = {}, own[9] = {};
  auto target = [](uint64_t s) { return int(s >> 10 & 15); };
  auto mask = [](uint64_t s) { return uint32_t(s >> 14 & 15); };
  const uint64_t same = uint64_t(0 | 1 << 2 | 2 << 4 | 3 << 6) << 5;          // .xyzw
  for (int part = 0; part < 2; part++) {
    std::vector<uint64_t>& steps = part ? out.pixel : out.block;
    std::vector<uint64_t> done;
    uint32_t* const mine = part ? own : from_block;
    for (size_t i = 0; i < steps.size(); i++) {
      uint64_t s = steps[i];
      const Step kind = Step(s & 15);
      const int many = kind == Step::mad || kind == Step::mix ? 3 : kind == Step::mov || (kind >= Step::frc && kind <= Step::exp) ? 1 : kind == Step::tex ? 1 + int(s >> 60 & 1) : 2;
      int read_reg[3]; uint32_t read_part[3];
      what_it_reads(s, read_reg, read_part);
      for (int k = 0; k < many; k++) {
        const int what = int(s >> (18 + 14 * k) & 31);
        if (kind == Step::tex && k == 0 && what == 9) continue;
        if (what >= 8 && what < 16) (part ? out.pixel_needs : out.block_needs) |= 1u << (what - 8);
        if (what > 7) continue;
        const uint32_t reads = read_part[k];
        const uint32_t there = mine[what] | (part ? from_block[what] : 0);
        if (reads & ~there) return "line " + std::to_string((part ? pixel_lines : block_lines)[i]) + ": r" + std::to_string(what) + "." + "xyzw"[__builtin_ctz(reads & ~there)] + " has nothing in it yet";
        if (!part || !(reads & ~mine[what])) continue;
        if (reads & mine[what]) {                             // some of it from the block, and some not: get the rest of the block's too
          const uint32_t rest = from_block[what] & ~mine[what];
          done.push_back(uint64_t(what) << 10 | uint64_t(rest) << 14 | (uint64_t(what) | same) << 18 | 1ull << 61);
          mine[what] |= rest;
        } else s |= 1ull << (61 + k);
      }
      if (kind != Step::kill) mine[target(s)] |= mask(s);
      done.push_back(s);
    }
    if (part) {
      out.alike = out.pixel.empty() && from_block[8] == 15;
      if (const uint32_t rest = from_block[8] & ~own[8]) { done.push_back(8ull << 10 | uint64_t(rest) << 14 | (8ull | same) << 18 | 1ull << 61); own[8] |= rest; }
      if ((own[8] & 7) != 7) return "nothing is written to out." + std::string(own[8] & 1 ? own[8] & 2 ? "z" : "y" : "x");
      out.own_sun = own[8] >> 3;
    }
    if (sorted) sort_recipe(done);
    if (!done.empty() && Step(done.back() & 15) == Step::tex) done.push_back(0);       // a mov that writes nothing: a texture can't be the last step
    if (!done.empty()) done.back() |= 16;
    hurry_recipe(done);
    steps = done;
  }
  return "";
}

// Returns what's wrong with it, or nothing. Steps are put in a better order, unless sorted says not to.
inline std::string write_recipe(const std::string& text, Recipe& out, bool sorted = true) {
  static const std::map<std::string, std::pair<Step, int>> kinds = {
    {"mov", {Step::mov, 1}}, {"add", {Step::add, 2}}, {"mul", {Step::mul, 2}}, {"mad", {Step::mad, 3}}, {"dp3", {Step::dp3, 2}}, {"min", {Step::min, 2}}, {"max", {Step::max, 2}},
    {"ge", {Step::ge, 2}}, {"mix", {Step::mix, 3}}, {"frc", {Step::frc, 1}}, {"rcp", {Step::rcp, 1}}, {"rsq", {Step::rsq, 1}}, {"log", {Step::log, 1}}, {"exp", {Step::exp, 1}},
    {"tex", {Step::tex, 2}}, {"kill", {Step::kill, 2}}};
  std::map<std::string, std::string> names;
  std::istringstream lines(text);
  std::string line; int at = 0; bool every_pixel = true;
  out = Recipe();
  std::vector<int> block_lines, pixel_lines;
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
        for (int i = 0; i < 3; i++) out.numbers[k + i] = std::min(131071, std::max(-131071, int32_t(std::lround(n[i] * 4096))));
        out.taken |= 7u << k; what = uint64_t(24 + k / 4);
      } else if (!*end) {                                     // a number: the same one is kept once
        if (!(std::fabs(number) < 32)) return wrong(from + " is too large");
        const int32_t v = std::min(131071, std::max(-131071, int32_t(std::lround(number * 4096)))); int k = 0;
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
    (every_pixel ? out.pixel : out.block).push_back(step); (every_pixel ? pixel_lines : block_lines).push_back(at);
  }
  const std::string wrong = finish_recipe(out, block_lines, pixel_lines, sorted);
  return wrong.empty() && out.block.size() + out.pixel.size() > 256 ? "more than 256 steps" : wrong;
}

}  // namespace sloppy
