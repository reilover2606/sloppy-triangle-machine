// Runs the kitchen, rtl/kitchen.v, against the answer key: every pixel's color must be the same.
//   bench random ROUNDS [SEED]       random recipes, textures and triangles, and memory and an exit that stall
//   bench MODEL.glb OUTDIR LOOK...   the pixels of a real picture, as the viewer takes its options, and how long they take
#include <cstdio>
#include <map>
#include <random>
#include <string>
static std::map<uint32_t, uint32_t> registers;
#define SLOPPY_READ(m, r) ((void)(m), registers[r])
#define SLOPPY_WRITE(m, r, v) ((void)(m), registers[r] = (v))
#include "../engine/viewer.h"
#include "../engine/squeeze.h"
#include "as_recipes.h"
#include "memory.h"
#include "Vkitchen_top.h"
#include "verilated.h"
#ifndef ROUGH
#define ROUGH 0
#endif

struct Work { uint32_t extras; bool glow; uint8_t c[3][3]; int sun[3]; std::vector<Golden::Job> jobs; };

// what Memory drives: just reading
struct Port {
  Vkitchen_top& m;
  int reset = 0, arready = 0, awready = 0, wready = 0, rvalid = 0, bvalid = 0, arvalid = 0, arlen = 3, awvalid = 0, awlen = 0, wvalid = 0, wlast = 0, rready = 1, bready = 1;
  uint32_t araddr = 0, awaddr = 0, rdata[4] = {}, wdata[4] = {};
  explicit Port(Vkitchen_top& k) : m(k) {}
  void eval() { m.m_ask_ready = arready; m.m_rvalid = rvalid; for (int i = 0; i < 4; i++) m.m_rdata[i] = rdata[i]; m.eval(); arvalid = m.m_ask; araddr = m.m_addr; }
};

class Bench {
 public:
  Vkitchen_top m;
  Port port{m};
  Memory<Port> ram;
  std::mt19937 rng{7};
  bool chaos = false;
  uint64_t clocks = 0, steps = 0, looks = 0, misses = 0, waits[3] = {}, idle_in = 0;
  Bench(size_t bytes, Speed s) : ram(bytes, s) {}
  void reset() {
    m.reset = 1; m.load_valid = m.in_valid = 0; m.out_ready = 1; port.reset = 1;
    for (int i = 0; i < 4; i++) tick();
    m.reset = 0; port.reset = 0;
    for (int i = 0; i < 300; i++) tick();                  // the caches empty themselves
    clocks = steps = looks = misses = idle_in = 0; for (auto& w : waits) w = 0;
    ram.read_beats = 0;
  }
  // Returns what's wrong, or nothing
  std::string run(const std::vector<Work>& work) {
    const uint8_t* const mem = ram.at(0);
    struct Load { int kind; uint32_t at; uint32_t v[18]; };
    std::vector<Load> loads; size_t load_next = 0;
    std::map<uint32_t, int> program_at, material_slot; int steps_used = 0;
    struct Slot { uint32_t material = 0; int64_t last = -1; bool used = false; } slots[16];
    int64_t triangle_last[64]; for (auto& t : triangle_last) t = -1;
    std::vector<int64_t> first(work.size() + 1, 0);
    for (size_t i = 0; i < work.size(); i++) first[i + 1] = first[i] + int64_t(work[i].jobs.size());
    const int64_t all = first[work.size()];
    std::vector<int> material_of(work.size());
    size_t prepared = 0, loaded = 0, ready = 0, now = 0;               // triangles whose loads are planned, are done, and the one whose pixels go in
    std::vector<size_t> ends;                              // how many loads each needs done
    int64_t came = 0; size_t in_job = 0; int silent = 0, pause = 0;
    int last_tile = -1; bool offered = false;
    while (came < all) {
      // plan the next triangle's corners, and its material if it isn't there
      if (prepared < work.size() && load_next == loads.size()) {
        const Work& w = work[prepared];
        const Shaded s(mem, w.extras);
        bool can = triangle_last[prepared % 64] < came;
        auto have = material_slot.find(s.material);
        int slot = have == material_slot.end() ? -1 : have->second;
        if (can && slot < 0) {
          for (int k = 0; k < 16; k++) if (!slots[k].used || (slots[k].last < came && (slot < 0 || (slots[slot].used && slots[k].last < slots[slot].last)))) slot = k;
          if (slot < 0) can = false;
        }
        if (can) {
          if (have == material_slot.end()) {
            if (!program_at.count(s.program)) {
              if (steps_used + int(s.block.size() + s.pixel.size()) > 512) return "too many steps for the kitchen";
              program_at[s.program] = steps_used;
              for (auto* part : {&s.block, &s.pixel}) for (uint64_t step : *part) { Load l{0, uint32_t(steps_used++), {}}; memcpy(l.v, &step, 8); loads.push_back(l); }
            }
            if (slots[slot].used) material_slot.erase(slots[slot].material);
            slots[slot].used = true; slots[slot].material = s.material; material_slot[s.material] = slot;
            auto four = [&](const int* v, int which) { Load l{1, uint32_t(slot * 16 + which), {}}; for (int k = 0; k < 4; k++) for (int b = 0; b < 18; b++) l.v[(18 * k + b) / 32] |= uint32_t(v[k] >> b & 1) << ((18 * k + b) % 32); loads.push_back(l); };
            for (int k = 0; k < 8; k++) { four(s.c[k], k); four(s.numbers[k], 8 + k); }
            for (int k = 0; k < 4; k++) { Load l{2, uint32_t(slot * 4 + k), {}}; l.v[0] = s.image[k]; loads.push_back(l); }
            const uint32_t at = uint32_t(program_at[s.program]);
            const uint64_t r = uint64_t(s.needs >> 16 & 1) << 35 | uint64_t(s.needs >> 8 & 255) << 27 | uint64_t(s.needs & 255) << 19 | uint64_t(!s.block.empty()) << 18 | uint64_t(at + s.block.size()) << 9 | at;
            Load l{3, uint32_t(slot), {}}; memcpy(l.v, &r, 8); loads.push_back(l);
          }
          Load l{4, uint32_t(prepared % 64), {}};
          memcpy(l.v, mem + w.extras, 60);
          for (int q = 0; q < 3; q++) { const uint64_t v = uint64_t(w.sun[q] & 31) << 24 | w.c[q][2] << 16 | w.c[q][1] << 8 | w.c[q][0]; for (int b = 0; b < 29; b++) l.v[(480 + 29 * q + b) / 32] |= uint32_t(v >> b & 1) << ((480 + 29 * q + b) % 32); }
          loads.push_back(l);
          slots[slot].last = first[prepared + 1] - 1; triangle_last[prepared % 64] = slots[slot].last; material_of[prepared] = slot;
          prepared++;
        }
      }
      m.load_valid = load_next < loads.size() && !(chaos && rng() % 4 == 0);
      if (m.load_valid) { const Load& l = loads[load_next]; m.load_kind = l.kind; m.load_at = l.at; for (int k = 0; k < 18; k++) m.load[k] = l.v[k]; m.load[17] &= (1u << 23) - 1; }
      while (now < ready && in_job == work[now].jobs.size()) { now++; in_job = 0; last_tile = -1; }
      if (chaos && !offered && rng() % 1500 == 0) pause = 1500;             // long enough for everything inside to finish
      if (pause) pause--;
      if (!offered) offered = !pause && now < ready && !(chaos && rng() % 5 == 0);
      m.in_valid = offered;
      if (offered) {
        const Golden::Job& j = work[now].jobs[in_job];
        m.in_new = j.block < 0 || j.tile != last_tile; m.in_block = j.block < 0 ? 0 : j.block; m.in_triangle = now % 64; m.in_material = material_of[now];
        m.in_a = j.wa; m.in_b = j.wb; m.in_pa = j.pa; m.in_pb = j.pb; m.in_uv = uint32_t(j.v) << 16 | uint32_t(j.u); m.in_smaller = j.smaller; m.in_level = j.size; m.in_block_level = j.block_size;
        m.in_glows = j.glow; m.in_wide = j.wide; m.in_x = j.x; m.in_y = j.y; m.in_z = j.z;
      } else if (now < work.size()) idle_in++;
      m.out_ready = !(chaos && rng() % 4 == 0);
      ram.chaos = chaos;
      ram.before(&port);
      if (!ram.problem.empty()) return ram.problem;
      ready = loaded;                                          // a clock later
      if (m.load_valid && m.load_ready) { load_next++; if (load_next == loads.size()) loaded = prepared; }
      if (offered && m.in_ready) { last_tile = work[now].jobs[in_job].tile; in_job++; offered = false; }
      if (m.out_valid && m.out_ready) {
        size_t w = size_t(std::upper_bound(first.begin(), first.end(), came) - first.begin()) - 1;
        const Golden::Job& j = work[w].jobs[size_t(came - first[w])];
        const uint64_t got = m.out;
        if (j.want >> 36 ? !(got >> 36) : got != j.want) {
          char b[300]; snprintf(b, sizeof b, "triangle %zu, pixel %d, %d: got %09llx and not %09llx {nothing, sun, blue, green, red}", w, j.x, j.y, (unsigned long long)got, (unsigned long long)j.want);
          return b;
        }
        came++; silent = 0;
      } else if (++silent > 20000) return "it's stuck after " + std::to_string(came) + " of " + std::to_string(all) + " pixels";
      edge();
    }
    return "";
  }
 private:
  void edge() {
    m.clk = 1; m.eval(); m.clk = 0; m.eval();
    clocks++; steps += m.ev_steps; looks += m.ev_look; misses += m.ev_miss;
    for (int k = 0; k < 3; k++) waits[k] += m.ev_wait >> k & 1;
  }
  void tick() { ram.before(&port); edge(); }
};

// triangles as the machine gets them, into work. In the machine's order: tile after tile
static void add(std::vector<Work>& work, Golden& g, const Tri& t, const Config& config) {
  Work w;
  g.jobs = &w.jobs; g.draw(t, config); g.jobs = nullptr;
  if (w.jobs.empty()) return;
  std::stable_sort(w.jobs.begin(), w.jobs.end(), [](const Golden::Job& a, const Golden::Job& b) { return a.tile < b.tile; });
  w.extras = t.light & ~63u; w.glow = t.glow; memcpy(w.c, t.c, sizeof w.c); for (int q = 0; q < 3; q++) w.sun[q] = t.sun[q];
  work.push_back(std::move(w));
}

static std::string random_recipe(std::mt19937& rng, int most) {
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
      if (k == 17) { s += " " + source(true) + ", -" + std::to_string(rng() % 20) + "\n"; continue; }
      s += ends[rng() % 8];
      const int to = int(rng() % 9); unsigned mask = rng() % 2 ? 15 : 1 + rng() % 15;
      s += to == 8 ? " out." : " r" + std::to_string(to) + "."; for (unsigned c = 0; c < 4; c++) if (mask >> c & 1) s += "xyzw"[c];
      if (k >= 14) { const bool uv = rng() % 2; s += ", " + (uv ? "uv" : source(true)) + ", image" + std::to_string(rng() % 4); if (uv && rng() % 2) s += ", " + source(true); }
      for (int q = 0; q < sources[k]; q++) s += ", " + source(true);
      s += "\n";
      if (to < 8 && mask == 15 && std::find(full.begin(), full.end(), to) == full.end()) full.push_back(to);
    }
  };
  if (rng() % 2) { s += "every block\n"; part(1 + int(rng() % unsigned(most))); }
  s += "every pixel\n"; part(int(rng() % unsigned(most)));
  if (rng() % 3) s += " mov.half out.xyz, " + source(true) + "\n"; else s += " mul out, " + source(true) + ", .3\n";
  return s;
}

static int random_test(int rounds, unsigned seed) {
  const uint32_t EXTRAS = 1 << 16, MATERIALS = 2 << 16, PROGRAMS = 3 << 16, IMAGES = 1 << 20, BYTES = 32u << 20;
  Bench bench(BYTES, {"random", 60, 30, 1});
  uint64_t pixels = 0, steps = 0, looks = 0; int recipes = 0;
  std::mt19937 rng(seed);
  uint8_t* const mem = bench.ram.at(0);
  auto put = [&](uint32_t at, uint32_t v) { memcpy(mem + at, &v, 4); };
  for (uint32_t i = IMAGES; i < BYTES; i += 4) put(i, rng() | (rng() % 8 ? 0x80000000u : 0));
  for (int round = 0; round < rounds; round++) {
    bench.chaos = round % 3 != 0;
    bench.reset();
    // up to 4 recipes and 24 materials, more than there's room for at once
    std::vector<uint32_t> programs, materials; uint32_t at = PROGRAMS; size_t used = 0;
    for (int tries = 1 + int(rng() % 4); tries > 0; tries--) {
      sloppy::Recipe r; std::string text, wrong;
      do { text = random_recipe(rng, 24); wrong = sloppy::write_recipe(text, r); } while (!wrong.empty());
      used += r.block.size() + r.pixel.size();
      if (used > 512) break;
      const auto b = r.bytes(); memcpy(mem + at, b.data(), b.size()); programs.push_back(at); at += uint32_t(b.size()); recipes++;
    }
    for (int k = 1 + int(rng() % 24); k > 0; k--) {
      const uint32_t m = MATERIALS + 192 * uint32_t(materials.size());
      put(m, programs[rng() % programs.size()]);
      for (int i = 0; i < 4; i++) {
        const uint32_t smaller = rng() % 9, from = IMAGES + (rng() % (16u << 20) & ~63u);
        put(m + 4 + 4 * uint32_t(i), rng() % 3 && smaller <= 7 ? sloppy_texture(from + (8u << 20), smaller) : sloppy_squeezed(from + (1u << 20), smaller));
      }
      const int range = rng() % 2 ? 131071 : 8192;
      for (uint32_t i = 0; i < 32; i++) put(m + 32 + 4 * i, uint32_t(int(rng() % unsigned(2 * range + 1)) - range));
      materials.push_back(m);
    }
    const int W = 128, H = 96;
    Golden g(W, H, 2); g.memory = mem;
    std::vector<Work> work;
    Config config; config.textures = 1; config.smooth = true; config.wide = rng() % 2;
    if (rng() % 3) { config.budget = 1 + int(rng() % 127); config.coarse = true; for (int& f : config.far) f = int(rng() % 65536); std::sort(config.far, config.far + 3, std::greater<int>()); }
    const int size = rng() % 2 ? 128 : 24;
    for (uint32_t k = 0; k < 40; k++) {
      const uint32_t e = EXTRAS + 64 * k;
      for (uint32_t i = 0; i < 15; i++) put(e + 4 * i, rng());
      put(e + 60, materials[rng() % 3 ? k / 4 % materials.size() : rng() % materials.size()]);
      sloppy_look look{}; look.texture = sloppy_texture(IMAGES + (8u << 20), rng() % 9); look.light = e | 15u;
      look.how = (rng() % 2 ? SLOPPY_PERSPECTIVE : 0) | (rng() % 4 ? 0 : SLOPPY_FINE) | (rng() % 2 ? SLOPPY_GLOW : 0) | SLOPPY_SUNLIT(rng() % 32, rng() % 32, rng() % 32);
      sloppy_corner c[3]; const int X = int(rng() % W), Y = int(rng() % H); const bool steep = rng() % 4 == 0;
      for (auto& q : c) {
        q = {int16_t((X + int(rng() % unsigned(size)) - size / 2) * 16 + int(rng() % 16)), int16_t((Y + int(rng() % unsigned(size)) - size / 2) * 16 + int(rng() % 16)), uint16_t(1 + rng() % 65535), uint8_t(rng()), uint8_t(rng()), uint8_t(rng()),
             uint16_t(steep ? rng() : 9000 + rng() % 2000), uint16_t(steep ? rng() : 9000 + rng() % 2000)};
      }
      if ((c[1].x - c[0].x) * (c[2].y - c[0].y) - (c[1].y - c[0].y) * (c[2].x - c[0].x) < 0) std::swap(c[1], c[2]);
      sloppy_put_look(mem + 64, 64, c, &look);
      add(work, g, triangle_at(mem + 64), config);
    }
    const std::string problem = bench.run(work);
    if (!problem.empty()) { printf("FAILED: round %d, seed %u: %s\n", round, seed, problem.c_str()); return 1; }
    for (auto& w : work) pixels += w.jobs.size();
    steps += bench.steps; looks += bench.looks;
    if (bench.steps != g.n.steps && !getenv("LOOSE")) {      // a killed block's pixels still run here
      if (bench.steps < g.n.steps) { printf("FAILED: round %d: %llu steps and not %u\n", round, (unsigned long long)bench.steps, g.n.steps); return 1; }
    }
  }
  printf("PASSED: %d rounds, %d recipes, %llu pixels, %llu steps, %llu lookups\n", rounds, recipes, (unsigned long long)pixels, (unsigned long long)steps, (unsigned long long)looks);
  return 0;
}

int main(int argc, char** argv) {
  if (argc > 2 && std::string(argv[1]) == "random") return random_test(atoi(argv[2]), argc > 3 ? unsigned(atoi(argv[3])) : 1);
  Viewer view(argc, argv);
  const int W = 1008, H = 672;
  Bench bench((256u + 64u + 64u) << 20, {"DDR", (view.mhz * 250 + 999) / 1000, (view.mhz * 50 + 999) / 1000, view.slower});
  uint8_t* const mem = bench.ram.at(0);
  sloppy::Scene scene(mem, 0, bench.ram.bytes.size(), W, H, 1 << 19);
  view.load(scene);
  view.draw(scene, 0);
  sloppy::apply(nullptr, view.look, scene, view.distance, view.seconds(0));
  sloppy::apply_colors(nullptr, scene, 0);
  const Config config = settings_in([](uint32_t r) { return registers[r]; });
  Golden g(W, H, 2); g.memory = mem;
  std::vector<Work> work; uint64_t pixels = 0;
  for (uint32_t t = 0; t < scene.count(); t++) add(work, g, triangle_at(mem + scene.list_address() + t * 64), config);
  for (auto& w : work) pixels += w.jobs.size();
  if (work.empty()) { printf("FAILED: nothing in it has a recipe\n"); return 1; }
  bench.reset();
  const std::string problem = bench.run(work);
  if (!problem.empty()) { printf("FAILED: %s\n", problem.c_str()); return 1; }
  const double c = double(bench.clocks);
  printf("PASSED: %zu triangles, %llu pixels, all right. %.2f million clocks, %.1f ms at %d MHz\n", work.size(), (unsigned long long)pixels, c * 1e-6, c / view.mhz * 1e-3, view.mhz);
  printf("%.2f clocks a pixel, %.1f steps and %.2f lookups; %.2f steps a clock, %.2f lookups; %.1f%% of lookups miss, %.2f MB read\n", c / double(pixels), double(bench.steps) / double(pixels), double(bench.looks) / double(pixels),
         double(bench.steps) / c, double(bench.looks) / c, 100. * double(bench.misses) / double(std::max<uint64_t>(1, bench.looks)), double(bench.ram.read_beats) * 16e-6);
  printf("clocks in which no pixel started: %.0f%% no thread for any, %.0f%% the entrance is busy; %.0f%% too many inside, %.0f%% waited for a triangle or material\n", 100 * double(bench.waits[2]) / c, 100 * double(bench.waits[1]) / c, 100 * double(bench.waits[0]) / c, 100 * double(bench.idle_in) / c);
}
