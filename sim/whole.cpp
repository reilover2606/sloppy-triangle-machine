// The whole machine against the model, with random pictures and a memory that says no now and then. Every pixel has to be the same.
//   whole SEED PICTURES      for a machine that's built for 200x136
#include <cstdio>
#include "pictures.h"
#include "whole.h"

// A triangle's 64 bytes, see sloppy_put_look in chip/sloppy.h
static void put(uint8_t* p, const Tri& t) {
  memset(p, 0, 64);
  auto half = [&](int at, int v) { p[at] = uint8_t(v); p[at + 1] = uint8_t(v >> 8); };
  for (int q = 0; q < 3; q++) {
    half(2 * q, t.x[q]); half(6 + 2 * q, t.y[q]); half(21 + 2 * q, t.z[q]); half(32 + 2 * q, t.u[q]); half(38 + 2 * q, t.v[q]);
    for (int j = 0; j < 3; j++) p[14 + 3 * q - j] = t.c[q][j];
  }
  memcpy(p + 44, &t.texture, 4); p[48] = uint8_t(t.perspective | t.holes << 1 | t.fine << 2 | t.glow << 3); p[49] = uint8_t(t.opacity); p[50] = uint8_t(t.shadow | t.adds << 1 | t.own_part << 2);
  memcpy(p + 52, &t.light, 4); memcpy(p + 56, &t.lu, 4); memcpy(p + 60, &t.lv, 4);
}

int main(int argc, char** argv) {
  if (argc != 3) { printf("usage: whole SEED PICTURES\n"); return 2; }
  const int seed = atoi(argv[1]), pictures = atoi(argv[2]), W = 200, H = 136;
  Pictures make(seed + 1000);
  std::vector<uint8_t> memory = make.textures();
  const uint32_t list = uint32_t(memory.size()), spare = list + (1u << 20);
  memory.resize(size_t(spare) + Whole::SPARE);
  Whole machine(memory, spare, true);
  Counted all;
  for (int n = 0; n < pictures; n++) {
    std::vector<Tri> tris = make.triangles(W, H);
    if (!make.roll(0, 3)) for (int more = 2; more--;) { const auto also = make.triangles(W, H); tris.insert(tris.end(), also.begin(), also.end()); }
    if (tris.size() > 16384) tris.resize(16384);
    for (size_t i = 0; i < tris.size(); i++) { put(&memory[list + i * 64], tris[i]); tris[i] = triangle_at(&memory[list + i * 64]); }
    const int colors = make.budget(); const bool blend = make.roll(0, 3) != 0; const int wobbly = make.wobbly();
    Dial d; d.late = d.corner = d.slopes = d.places = d.own = true; d.blend = blend; d.colors = colors; d.wobbly = wobbly;
    Model model(W, H, memory.data());
    for (const Tri& t : tris) model.draw(t, d);
    Counted c;
    const std::string wrong = Whole::compare(model.finish(), machine.draw(list, uint32_t(tris.size()), W, H, colors, blend, &c, wobbly), W);
    if (!wrong.empty()) { printf("FAILED: seed %d, picture %d, colors %d, wobbly %d, %zu triangles: %s\n", seed, n, colors, wobbly, tris.size(), wrong.c_str()); return 1; }
    all.clocks += c.clocks; all.triangles += c.triangles; all.copies += c.copies; all.reads += c.reads;
  }
  printf("seed %d: %d whole pictures are right. %u triangles, %u copies in pieces, %llu clocks, %u blocks of texels from memory\n", seed, pictures, all.triangles, all.copies, (unsigned long long)all.clocks, all.reads);
}
