// Runs the circuit and compares its pictures with the model's, every pixel.
//   circuit random SEED PICTURES     random triangles in pieces of 64x64
//   circuit frames FILE...           frames of a game, 1008x672, as saved by a game's bench with the option `save`. Without textures so far
#include <cstdio>
#include <deque>
#include <fstream>
#include <random>
#include <string>
#include "../chip/model.h"
#include "Vsquare_machine.h"
#include "verilated.h"

struct Piece { int x, y, x1, y1; std::vector<const Tri*> list; };
struct Tally { uint64_t clocks = 0, tiles = 0, visits = 0, skips = 0, merges = 0, waits = 0, busy = 0; };

struct Circuit {
  Vsquare_machine m;
  Tally n;
  uint64_t time = 0;
  Circuit() { m.clk = 0; m.reset = 1; m.tri_valid = 0; m.end_frame = 0; for (int i = 0; i < 5; i++) tick(); m.reset = 0; }
  void tick() { m.clk = 1; m.eval(); m.clk = 0; m.eval(); if (++time > 400000000) { printf("FAILED: it hangs\n"); exit(1); } }
  static int ones(int v) { return (v & 1) + (v >> 1 & 1); }
  // All pieces, one after the other. The next one's triangles go in while the last one comes out
  std::vector<Pixel> draw(const std::vector<Piece>& pieces, int W, int H, bool single, std::mt19937* dice) {
    std::vector<Pixel> out(size_t(W * H)); std::vector<int> seen(size_t(W * H), 0);
    size_t in = 0, done = 0, next = 0; bool ended = false; int idle = 0;
    m.single = single;
    const uint64_t start = time;
    while (done < pieces.size()) {
      const Piece* p = in < pieces.size() ? &pieces[in] : nullptr;
      m.tri_valid = 0; m.end_frame = 0;
      if (p) {
        m.x_first = p->x; m.y_first = p->y; m.x_last = p->x1; m.y_last = p->y1;
        if (idle) idle--; else if (dice && !((*dice)() % 40)) idle = int((*dice)() % 60);
        if (m.ready_for_frame && !ended && !idle) {
          if (next < p->list.size()) {
            const Tri& t = *p->list[next];
            auto three = [](const int* v) { return uint64_t(uint16_t(v[0])) | uint64_t(uint16_t(v[1])) << 16 | uint64_t(uint16_t(v[2])) << 32; };
            m.tri_valid = 1; m.tri_x = three(t.x); m.tri_y = three(t.y); m.tri_z = three(t.z);
            uint8_t c[12] = {}; memcpy(c, t.c, 9); memcpy(&m.tri_rgb, c, 12);
            m.tri_look = uint32_t(t.opacity | t.shadow << 8 | t.adds << 9);
          } else { m.end_frame = 1; ended = true; }
        }
      }
      m.eval();
      if (m.tri_valid && m.tri_ready) next++;
      if (m.frame_taken) { in++; next = 0; ended = false; }
      for (int l = 0; l < 2; l++) if (m.pix_valid >> l & 1) for (int k = 0; k < 2; k++) {
        const int at = int(m.pix_at >> (12 * l) & 4095), x = pieces[done].x + at % 64 + k, y = pieces[done].y + at / 64, j = 2 * l + k;
        if (x >= W || y >= H) continue;
        auto bits = [&](const auto& v, int from, int count) { uint32_t r = 0; for (int b = 0; b < count; b++) r |= (uint32_t(v[(from + b) / 32]) >> ((from + b) % 32) & 1) << b; return r; };
        const uint32_t c = bits(m.pix_rgb, j * 24, 24);
        out[size_t(y * W + x)] = {uint8_t(c), uint8_t(c >> 8), uint8_t(c >> 16), uint16_t(m.pix_back >> (j * 9) & 511)}; seen[size_t(y * W + x)]++;
      }
      if (m.frame_done) done++;
      n.tiles += m.ev_tile; n.visits += ones(m.ev_visit); n.skips += ones(m.ev_skip); n.merges += ones(m.ev_merge); n.waits += ones(m.ev_wait); n.busy += m.drawing;
      tick();
    }
    n.clocks += time - start;
    for (int s : seen) if (s != 1) { printf("FAILED: a pixel came out %d times\n", s); exit(1); }
    return out;
  }
};

static std::vector<Piece> cut(const std::vector<Tri>& list, int W, int H) {
  std::vector<Piece> out;
  for (int y = 0; y < H; y += 64) for (int x = 0; x < W; x += 64) {
    Piece p{x, y, std::min(W - 1, x + 63), std::min(H - 1, y + 63), {}};
    for (const Tri& t : list) {
      auto lo = [](const int* v) { return floordiv(*std::min_element(v, v + 3), 16); }; auto hi = [](const int* v) { return floordiv(*std::max_element(v, v + 3), 16); };
      if (lo(t.x) <= p.x1 && hi(t.x) >= p.x && lo(t.y) <= p.y1 && hi(t.y) >= p.y) p.list.push_back(&t);
    }
    out.push_back(p);
  }
  return out;
}
static std::vector<Pixel> model(const std::vector<Tri>& list, int W, int H, bool single, Work* work = nullptr) {
  static const uint8_t none[64] = {};
  Dial d; d.late = d.corner = d.slopes = true; d.colors = single ? 0 : 24;
  Model m(W, H, none);
  for (const Tri& t : list) m.draw(t, d);
  if (work) *work = m.work;
  return m.finish();
}
static void compare(const std::vector<Pixel>& want, const std::vector<Pixel>& got, int W, const std::string& what) {
  size_t bad = 0, first = 0;
  for (size_t i = 0; i < want.size(); i++) if (!(want[i] == got[i])) { if (!bad++) first = i; }
  if (!bad) return;
  const Pixel &a = want[first], &b = got[first];
  printf("FAILED: %s: %zu pixels differ. The first is %zu,%zu: the model has %d %d %d %d, the circuit %d %d %d %d\n", what.c_str(), bad, first % size_t(W), first / size_t(W), a.r, a.g, a.b, a.back, b.r, b.g, b.b, b.back);
  exit(1);
}

int main(int argc, char** argv) {
  const std::string how = argc > 1 ? argv[1] : "";
  if (how == "random" && argc == 4) {
    const int seed = atoi(argv[2]), pictures = atoi(argv[3]), W = 136, H = 80;
    std::mt19937 dice{unsigned(seed)};
    auto roll = [&](int a, int b) { return a + int(dice() % unsigned(b - a + 1)); };
    Circuit c; uint64_t skipped = 0;
    for (int n = 0; n < pictures; n++) {
      std::vector<Tri> list;
      for (int i = roll(0, 5) ? roll(5, 250) : 0; i--;) {
        Tri t;
        const int size = roll(0, 3) ? roll(1, 60) * 16 : 6000, x = roll(-20, W + 20) * 16, y = roll(-20, H + 20) * 16, z = roll(1000, 60000), slope = roll(0, 2) ? roll(0, roll(0, 2) ? 400 : 3) : 30000;
        for (int k = 0; k < 3; k++) {
          t.x[k] = x + roll(-size, size); t.y[k] = y + roll(-size, size); t.z[k] = std::min(65535, std::max(1, z + roll(-slope, slope)));
          for (int q = 0; q < 3; q++) t.c[k][q] = uint8_t(roll(0, 255));
        }
        if (!roll(0, 1)) { t.opacity = roll(0, 5) ? roll(1, 255) : 255; t.adds = !roll(0, 2); t.shadow = !t.adds && !roll(0, 3); if (!roll(0, 4)) for (auto& a : t.c) for (auto& v : a) v = 0; }
        for (int again = roll(0, 5) ? 1 : roll(2, 6); again--;) { list.push_back(t); for (auto& a : t.c) for (auto& v : a) v = uint8_t(roll(0, 255)); }      // the same place again and again
      }
      if (!roll(0, 7)) {                                                 // every piece begins with one pixel of the square that the last one ended with, and the rest of that block gets filled
        const int one = roll(0, 15);
        list.clear();
        for (int oy = 0; oy < H; oy += 64) for (int ox = 0; ox < W; ox += 64) {
          auto put = [&](int x0, int y0, int x1, int y1, int x2, int y2, int z) {
            Tri t;
            const int x[3] = {x0, x1, x2}, y[3] = {y0, y1, y2};
            for (int k = 0; k < 3; k++) { t.x[k] = ox * 16 + x[k]; t.y[k] = oy * 16 + y[k]; t.z[k] = z; for (int q = 0; q < 3; q++) t.c[k][q] = uint8_t(roll(0, 255)); }
            list.push_back(t);
          };
          auto full = [&](int i, int z) { const int x = i % 4 * 32, y = i / 4 * 32; put(x, y, x + 32, y, x + 32, y + 32, z); put(x, y, x + 32, y + 32, x, y + 32, z); };
          put(one % 4 * 32 + 2, one / 4 * 32 + 2, one % 4 * 32 + 20, one / 4 * 32 + 2, one % 4 * 32 + 2, one / 4 * 32 + 20, 30000);
          for (int i = 0; i < 16; i++) if (i != one) full(i, 30000);
          for (int i = 0; i < 30; i++) put(700, 100, 760, 100, 700, 160, 5000 + i);         // meanwhile, elsewhere, so that all of that is known
          for (int i = 0; i < 40; i++) put(0, 0, 400, 0, 0, 400, 20000 + 32 * i);
          if (!((ox / 64 + oy / 64 * 3) % 2)) full(one, 40000);          // in the others it stays open, and what's behind has to show
        }
      }
      const bool single = !roll(0, 2);
      Work w;
      compare(model(list, W, H, single, &w), c.draw(cut(list, W, H), W, H, single, &dice), W, "seed " + std::to_string(seed) + ", picture " + std::to_string(n) + (single ? ", single" : ""));
      skipped += w.skipped;
    }
    printf("seed %d: %d pictures are right. %llu clocks, %llu visits, %llu blocks skipped (the model %llu), %llu merges, %llu clocks waited at the end\n", seed, pictures, (unsigned long long)c.n.clocks, (unsigned long long)c.n.visits,
           (unsigned long long)c.n.skips, (unsigned long long)skipped, (unsigned long long)c.n.merges, (unsigned long long)c.n.waits);
    return 0;
  }
  if (how == "frames" && argc > 2) {
    for (int i = 2; i < argc; i++) {
      std::ifstream f(argv[i], std::ios::binary); std::vector<char> b((std::istreambuf_iterator<char>(f)), {});
      if (b.empty()) { printf("FAILED: can't read %s\n", argv[i]); return 1; }
      std::vector<Tri> list;
      for (size_t k = 0; k + 64 <= b.size(); k += 64) { Tri t = triangle_at((const uint8_t*)&b[k]); t.texture = 0; t.light = 0; t.holes = t.glow = t.own_part = false; list.push_back(t); }
      for (int single = 0; single < 2; single++) {
        Circuit c; Work w;
        const auto pieces = cut(list, 1008, 672);
        size_t sent = 0; for (auto& p : pieces) sent += p.list.size();
        compare(model(list, 1008, 672, single, &w), c.draw(pieces, 1008, 672, single, nullptr), 1008, argv[i]);
        const std::string name = argv[i];
        printf("%-14s %-6s %6zu triangles, %6zu to pieces, %7llu clocks = %5.2f ms at 150 MHz, %7llu visits (the model %7llu), %6llu blocks skipped (%6llu), %6llu merges, %6llu waited\n", name.substr(name.rfind('/') + 1).c_str(), single ? "exact" : "shared",
               list.size(), sent, (unsigned long long)c.n.clocks, double(c.n.clocks) / 150e3, (unsigned long long)c.n.visits, (unsigned long long)w.clocks, (unsigned long long)c.n.skips, (unsigned long long)w.skipped,
               (unsigned long long)c.n.merges, (unsigned long long)c.n.waits);
      }
    }
    return 0;
  }
  printf("usage: circuit random SEED PICTURES | circuit frames FILE...\n"); return 2;
}
