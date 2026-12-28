// Runs the circuit and compares its pictures with the model's, every pixel.
//   circuit random SEED PICTURES     random triangles in pieces of 64x64
// LATE=clocks says how long memory takes to answer, 60 if it doesn't. That is a guess
//   circuit frames FILE...           frames of a game, 1024x768, as saved by a game's bench with the option `save`. Saves what it drew next to them
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <fstream>
#include <string>
#include "pictures.h"
#include "Vsquare_machine.h"
#include "verilated.h"

struct Piece { int x, y, x1, y1; std::vector<const Tri*> list; };
struct Tally { uint64_t clocks = 0, tiles = 0, visits = 0, skips = 0, merges = 0, waits = 0, busy = 0, backs = 0, clashes = 0, misses = 0, reads = 0; };

// Memory that textures are read from: 16 bytes a clock, the first ones some clocks after they were asked for. With dice it's also busy now and then
struct Reader {
  const std::vector<uint8_t>* bytes = nullptr; int late = getenv("LATE") ? std::max(1, atoi(getenv("LATE"))) : 60; std::mt19937* dice = nullptr;
  struct Beat { uint64_t when; uint32_t at; };
  std::deque<Beat> line; uint64_t last = 0;
  void before(Vsquare_machine& m, uint64_t now) {
    m.ask_ready = line.size() < 256 && !(dice && (*dice)() % 3 == 0);
    m.rvalid = !line.empty() && line.front().when <= now && !(dice && (*dice)() % 4 == 0);
    if (m.rvalid) { memcpy(&m.rdata[0], &(*bytes)[line.front().at], 16); line.pop_front(); } else for (int i = 0; i < 4; i++) m.rdata[i] = 0xdeadbeef;
  }
  void after(Vsquare_machine& m, uint64_t now) {
    if (!m.ask_valid || !m.ask_ready) return;
    if (m.ask_addr % 64 || size_t(m.ask_addr) + 64 > bytes->size()) { printf("FAILED: it reads at %08x\n", unsigned(m.ask_addr)); exit(1); }
    for (uint32_t i = 0; i < 4; i++) { last = std::max(last + 1, now + uint64_t(late)); line.push_back({last, m.ask_addr + 16 * i}); }
  }
};

struct Circuit {
  Vsquare_machine m;
  Tally n;
  Reader reader;
  uint64_t time = 0;
  explicit Circuit(const std::vector<uint8_t>& memory, std::mt19937* dice = nullptr) { reader.bytes = &memory; reader.dice = dice; m.clk = 0; m.colors = 24; m.reset = 1; m.tri_valid = 0; m.end_frame = 0; for (int i = 0; i < 5; i++) tick(); m.reset = 0; }
  void tick() { reader.before(m, time); m.eval(); reader.after(m, time); m.clk = 1; m.eval(); m.clk = 0; m.eval(); if (++time > 400000000) { printf("FAILED: it hangs\n"); exit(1); } }
  static int ones(int v) { return __builtin_popcount(unsigned(v)); }
  // All pieces, one after the other. The next one's triangles go in while the last one comes out
  std::vector<Pixel> draw(const std::vector<Piece>& pieces, int W, int H, int colors, bool blend, std::mt19937* dice, int wobbly = 0) {
    std::vector<Pixel> out(size_t(W * H)); std::vector<int> seen(size_t(W * H), 0);
    size_t in = 0, done = 0, next = 0; bool ended = false; int idle = 0;
    m.single = !colors; m.blend = blend; m.wobbly = uint8_t(wobbly); m.colors = uint8_t(colors ? colors : 24);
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
            uint8_t c[12] = {}; for (int k = 0; k < 9; k++) c[k] = t.c[k / 3][2 - k % 3]; memcpy(&m.tri_rgb, c, 12);
            m.tri_u = three(t.u); m.tri_v = three(t.v); m.tri_tex = uint64_t(t.texture) | uint64_t(t.perspective | t.holes << 1 | t.fine << 2 | t.glow << 3) << 32;
            m.tri_light[0] = t.light; m.tri_light[1] = (t.lu & 0x3fffffff) | t.lv << 30; m.tri_light[2] = t.lv >> 2 & 0xfffffff;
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
        out[size_t(y * W + x)] = {uint8_t(c >> 16), uint8_t(c >> 8), uint8_t(c), uint16_t(m.pix_back >> (j * 9) & 511)}; seen[size_t(y * W + x)]++;
      }
      if (m.frame_done) done++;
      n.tiles += m.ev_tile; n.visits += ones(m.ev_visit); n.skips += ones(m.ev_skip); n.merges += ones(m.ev_merge); n.waits += ones(m.ev_wait); n.busy += m.drawing;
      n.backs += ones(m.ev_back); n.clashes += ones(m.ev_clash); n.misses += ones(m.ev_miss); n.reads += m.ev_read;
      tick();
    }
    n.clocks += time - start;
    for (int s : seen) if (s != 1) { printf("FAILED: a pixel came out %d times\n", s); exit(1); }
    return out;
  }
};

// The circuit has light maps, shine and veils, but no recipes and no bumps
static void can_draw(const Tri& t) {
  if ((t.light & 31) == 15 || (t.light & 24) == 24) if ((t.light & 28) != 28 || !t.own_part || t.opacity != 255) { printf("FAILED: a triangle has a recipe or bumps, which the circuit doesn't know\n"); exit(1); }
}
static std::vector<Piece> cut(const std::vector<Tri>& list, int W, int H, int wobbly = 0) {
  std::vector<Piece> out;
  for (int y = 0; y < H; y += 64) for (int x = 0; x < W; x += 64) {
    Piece p{x, y, std::min(W - 1, x + 63), std::min(H - 1, y + 63), {}};
    for (const Tri& whole : list) {
      const Tri t = snapped(whole, wobbly);
      auto lo = [](const int* v) { return floordiv(*std::min_element(v, v + 3), 16); }; auto hi = [](const int* v) { return floordiv(*std::max_element(v, v + 3), 16); };
      if (lo(t.x) <= p.x1 && hi(t.x) >= p.x && lo(t.y) <= p.y1 && hi(t.y) >= p.y) p.list.push_back(&whole);
    }
    out.push_back(p);
  }
  return out;
}
static std::vector<Pixel> model(const std::vector<Tri>& list, int W, int H, int colors, bool blend, const std::vector<uint8_t>& memory, Work* work = nullptr, int wobbly = 0) {
  Dial d; d.late = d.corner = d.slopes = d.places = d.own = true; d.blend = blend; d.colors = colors; d.wobbly = wobbly;
  Model m(W, H, memory.data());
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
    Pictures make(seed); std::mt19937& dice = make.dice;
    const std::vector<uint8_t> memory = make.textures();
    Circuit c(memory, &dice); uint64_t skipped = 0;
    for (int n = 0; n < pictures; n++) {
      const std::vector<Tri> list = make.triangles(W, H);
      const int colors = make.budget(); const bool blend = make.roll(0, 3) != 0; const int wobbly = make.wobbly();
      Work w;
      compare(model(list, W, H, colors, blend, memory, &w, wobbly), c.draw(cut(list, W, H, wobbly), W, H, colors, blend, &dice, wobbly), W, "seed " + std::to_string(seed) + ", picture " + std::to_string(n) + ", colors " + std::to_string(colors) + (blend ? ", blended" : "") + ", wobbly " + std::to_string(wobbly));
      skipped += w.skipped;
    }
    printf("seed %d: %d pictures are right. %llu clocks, %llu visits, %llu blocks skipped (the model %llu), %llu merges, %llu clocks waited at the end, %llu pixels sent back, %llu clocks waited for those, %llu blocks of texels read\n", seed, pictures, (unsigned long long)c.n.clocks, (unsigned long long)c.n.visits,
           (unsigned long long)c.n.skips, (unsigned long long)skipped, (unsigned long long)c.n.merges, (unsigned long long)c.n.waits, (unsigned long long)c.n.backs, (unsigned long long)c.n.clashes, (unsigned long long)c.n.misses);
    return 0;
  }
  if (how == "frames" && argc > 2) {
    const int W = 1024, H = 768;
    for (int i = 2; i < argc; i++) {
      std::ifstream f(argv[i], std::ios::binary); std::vector<char> b((std::istreambuf_iterator<char>(f)), {});
      if (b.empty()) { printf("FAILED: can't read %s\n", argv[i]); return 1; }
      std::vector<Tri> list;
      for (size_t k = 0; k + 64 <= b.size(); k += 64) { Tri t = triangle_at((const uint8_t*)&b[k]); can_draw(t); list.push_back(t); }
      const std::string name = argv[i];
      std::ifstream g(name.substr(0, name.size() - 4) + ".tex", std::ios::binary); std::vector<uint8_t> memory;
      for (uint32_t a; g.read((char*)&a, 4);) { if (memory.size() < size_t(a) + 4096) memory.resize(size_t(a) + 4096 + (8 << 20)); g.read((char*)&memory[a], 4096); }
      if (memory.empty()) { printf("FAILED: %s has no textures with it\n", argv[i]); return 1; }
      for (int way = 0; way < 4; way++) {
        const bool single = way & 1, blend = way < 2; const int colors = single ? 0 : 24;
        Circuit c(memory); Work w;
        const auto pieces = cut(list, W, H);
        size_t sent = 0; for (auto& p : pieces) sent += p.list.size();
        const auto got = c.draw(pieces, W, H, colors, blend, nullptr);
        compare(model(list, W, H, colors, blend, memory, &w), got, W, argv[i]);
        std::ofstream p(name.substr(0, name.size() - 4) + (blend ? "" : "_nearest") + (single ? "_circuit_exact.ppm" : "_circuit.ppm"), std::ios::binary);
        p << "P6\n" << W << " " << H << "\n255\n"; for (auto& q : got) { const char b[3] = {char(q.r), char(q.g), char(q.b)}; p.write(b, 3); }
        if (!p) { printf("FAILED: can't save the picture of %s\n", argv[i]); return 1; }
        printf("%-14s %-7s %-6s %6zu triangles, %6zu to pieces, %7llu clocks = %5.2f ms at 256 MHz, %7llu visits (the model %7llu), %6llu blocks skipped (%6llu), %6llu merges, %6llu waited, %6llu sent back, %6llu waited for those, %6llu blocks of texels, %6llu from memory\n", name.substr(name.rfind('/') + 1).c_str(), blend ? "blended" : "nearest", single ? "exact" : "shared",
               list.size(), sent, (unsigned long long)c.n.clocks, double(c.n.clocks) / 256e3, (unsigned long long)c.n.visits, (unsigned long long)w.clocks, (unsigned long long)c.n.skips, (unsigned long long)w.skipped,
               (unsigned long long)c.n.merges, (unsigned long long)c.n.waits, (unsigned long long)c.n.backs, (unsigned long long)c.n.clashes, (unsigned long long)c.n.misses, (unsigned long long)c.n.reads);
      }
    }
    return 0;
  }
  printf("usage: circuit random SEED PICTURES | circuit frames FILE...\n"); return 2;
}
