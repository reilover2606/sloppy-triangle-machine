// Random triangles, solid and see-through, over and into each other. Two checks:
//   that no pixel is nearer than what its block of 8x8 was judged by, or hidden blocks could be skipped wrongly
//   that every setting which leaves nothing wrong draws what the first machine's answer key does
//   random [SEED [PICTURES]]
#define private public
#include "model.h"
#undef private
#include <cstdio>
#include <random>

int main(int argc, char** argv) {
  const int seed = argc > 1 ? atoi(argv[1]) : 1, pictures = argc > 2 ? atoi(argv[2]) : 60, W = 200, H = 136;
  std::mt19937 dice{unsigned(seed)};
  auto roll = [&](int a, int b) { return a + int(dice() % unsigned(b - a + 1)); };
  std::vector<uint8_t> memory(6 << 20);                                  // the small sizes of a texture come after the large ones
  for (size_t i = 5 << 20; i < memory.size(); i++) memory[i] = uint8_t(dice());
  uint64_t skipped = 0, merges = 0; int tightest = 99;
  for (int n = 0; n < pictures; n++) {
    std::vector<Tri> list;
    for (int i = roll(20, 90); i--;) {
      Tri t;
      const int size = roll(0, 3) ? roll(1, 60) * 16 : 4000, x = roll(-20, W + 20) * 16, y = roll(-20, H + 20) * 16, z = roll(1000, 60000), slope = roll(0, 2) ? roll(0, 400) : 30000;
      for (int k = 0; k < 3; k++) {
        t.x[k] = x + roll(-size, size); t.y[k] = y + roll(-size, size); t.z[k] = std::min(65535, std::max(1, z + roll(-slope, slope)));
        for (int q = 0; q < 3; q++) t.c[k][q] = roll(0, 255);
        t.u[k] = roll(0, 16383); t.v[k] = roll(0, 16383);
      }
      t.texture = 4096 | 4; t.perspective = roll(0, 1); t.holes = !roll(0, 3); t.glow = !roll(0, 3);      // 64x64, of noise
      if (!roll(0, 1)) { t.opacity = roll(0, 5) ? roll(1, 255) : 255; t.adds = !roll(0, 2); t.shadow = !t.adds && !roll(0, 3); if (!roll(0, 4)) for (auto& c : t.c) for (auto& v : c) v = 0; }
      list.push_back(t);
      if (!roll(0, 4)) { for (auto& c : t.c) for (auto& v : c) v = uint8_t(roll(0, 255)); list.push_back(t); }      // the same place again, in other colors: the first one stays
    }
    Model probe(W, H, memory.data());
    for (const Tri& t : list) {
      Model::Triangle r(t, probe);
      if (r.area <= 0) continue;
      for (int Y = r.y0 / 8 * 8; Y <= r.y1; Y += 8) for (int X = r.x0 / 8 * 8; X <= r.x1; X += 8) {
        const int near = r.nearest(X, Y);
        for (int y = std::max(Y, r.y0); y <= std::min(Y + 7, r.y1); y++) for (int x = std::max(X, r.x0); x <= std::min(X + 7, r.x1); x++) if (r.covers(x, y)) {
          tightest = std::min(tightest, near - r.at(x, y).z);
          if (r.at(x, y).z > near) { printf("FAILED: seed %d, picture %d: pixel %d,%d is nearer than its block\n", seed, n, x, y); return 1; }
        }
      }
    }
    Golden g(W, H, 2); g.memory = memory.data(); Config c; c.textures = 1;
    for (const Tri& t : list) g.draw(t, c);
    const auto want = g.finish();
    for (int k = 0; k < 8; k++) {
      Dial d; d.mask = k & 1; d.look = k & 2; d.side = k & 4 ? 4 : 2;
      Model m(W, H, memory.data());
      for (const Tri& t : list) m.draw(t, d);
      if (!(m.finish() == want)) { printf("FAILED: seed %d, picture %d isn't the first machine's: %s, squares of %d, %s hidden blocks\n", seed, n, d.mask ? "mask" : "guess", d.side, d.look ? "skipping" : "visiting"); return 1; }
      skipped += m.work.skipped; merges += m.work.merges;
    }
  }
  printf("seed %d: %d pictures are right. %llu blocks skipped, %llu layers merged. The nearest pixel was %d in front of its block's limit\n", seed, pictures, (unsigned long long)skipped, (unsigned long long)merges, -tightest);
}
