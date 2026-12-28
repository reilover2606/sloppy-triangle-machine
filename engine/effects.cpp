// A sample of blending: a model with fire, sparks and smoke around it, drawn by the answer key. Nothing is sorted, and a pixel still
// keeps only two see-through layers. rule: 0 for the machine's rule before it could blend, 1 for the one it has. layers: 64 for as many as it takes.
//
//   effects MODEL.glb OUTDIR [frames] [rule] [layers]
#include <cstdint>
#include <map>
static std::map<uint32_t, uint32_t> registers;
#define SLOPPY_READ(m, r) ((void)(m), registers[r])
#define SLOPPY_WRITE(m, r, v) ((void)(m), registers[r] = (v))
#include <cmath>
#include <fstream>
#include "fire.h"
#include "glb.h"
#include "looks.h"
#include "../sim/golden.h"
#include "../sim/settings.h"

int main(int argc, char** argv) {
  if (argc < 3) { printf("usage: effects MODEL.glb OUTDIR [frames] [rule] [layers]\n"); return 2; }
  const int W = 1008, H = 672, frames = argc > 3 ? atoi(argv[3]) : 1, rule = argc > 4 ? atoi(argv[4]) : 1, layers = argc > 5 ? atoi(argv[5]) : 2;
  std::vector<uint8_t> memory(384u << 20);
  sloppy::Scene scene(memory.data(), 0, memory.size(), W, H);
  scene.light.sun[0] = .3f; scene.light.sun[1] = .36f; scene.light.sun[2] = .55f; for (int k = 0; k < 3; k++) scene.light.everywhere[k] = .1f + .03f * float(k);
  scene.wide = true;
  sloppy::Model model;
  const std::string wrong = model.load(argv[1], scene);
  if (!wrong.empty()) { printf("FAILED: %s\n", wrong.c_str()); return 1; }
  const Fire fire(scene);
  float low[3], high[3], middle[3], size = 0;
  model.bounds(low, high);
  for (int k = 0; k < 3; k++) { middle[k] = (low[k] + high[k]) / 2; size = std::max(size, high[k] - low[k]); }
  for (int f = 0; f < frames; f++) {
    const float t = 3 + float(f) / 30, turn = .5f + .15f * std::sin(t * .5f), far = size * 1.6f;
    const float eye[3] = {middle[0] + far * std::sin(turn), middle[1] + far * .12f, middle[2] + far * std::cos(turn)}, look[3] = {middle[0], middle[1] + size * .05f, middle[2]};
    scene.begin(sloppy::look_at(eye, look, .85f, far * .05f));
    scene.backdrop(0x1a2030);
    model.draw(scene, sloppy::identity());
    fire.draw(scene, low, high, turn, t);
    sloppy::Look plain; sloppy::apply(nullptr, plain, scene, far, t);
    sloppy::apply_colors(nullptr, scene, 0);
    Config config = settings_in([](uint32_t r) { return registers[r]; });
    config.mixing = rule;
    Golden g(W, H, size_t(layers)); g.memory = memory.data();
    for (uint32_t i = 0; i < scene.count(); i++) g.draw(triangle_at(&memory[scene.list_address() + i * 64]), config);
    char name[40]; snprintf(name, sizeof name, "/effects_%03d.ppm", f);
    std::ofstream out(argv[2] + std::string(name), std::ios::binary); out << "P6\n" << W << " " << H << "\n255\n";
    for (const Pixel& p : g.finish()) { out.put(char(p.r)); out.put(char(p.g)); out.put(char(p.b)); }
    if (!f) printf("%u triangles, %u see-through pixels, %u times two layers became one, %u pixels from recipes\n", scene.count(), g.n.layers, g.n.merged, g.n.cooked);
  }
}
