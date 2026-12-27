// Shows a GLB file the way the machine would draw it, without the machine: the
// answer key that the circuit is checked against draws it. Needs only a C++ compiler.
#include <map>
#include <cstdint>
// the driver's register writes land in a table, which the answer key's settings are read from
static std::map<uint32_t, uint32_t> registers;
#define SLOPPY_READ(m, r) ((void)(m), registers[r])
#define SLOPPY_WRITE(m, r, v) ((void)(m), registers[r] = (v))
#include "viewer.h"
#include "../sim/golden.h"
#include "../sim/settings.h"

int main(int argc, char** argv) {
  Viewer view(argc, argv);
  const int W = 1008, H = 672;
  std::vector<uint8_t> memory((256u + 64u) << 20);
  sloppy::Scene scene(memory.data(), 0, memory.size(), W, H, 1 << 20);
  view.load(scene);
  for (int i = 0; i < view.frames; i++) {
    view.draw(scene, i);
    sloppy::apply(nullptr, view.look, scene, view.distance, view.seconds(i));
    const Config config = settings_in([](uint32_t r) { return registers[r]; });
    Golden g(W, H, 2); g.memory = memory.data();
    for (uint32_t t = 0; t < scene.count(); t++) g.draw(triangle_at(&memory[scene.list_address() + t * 64]), config);
    view.save(g.finish(), W, H, i);
  }
  printf("%d pictures in %s\n", view.frames, view.out.c_str());
}
