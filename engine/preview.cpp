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
#include "../sim/as_recipes.h"

int main(int argc, char** argv) {
  Viewer view(argc, argv);
  const int W = 1008, H = 672;
  std::vector<uint8_t> memory((256u + 64u + 64u + 96u) << 20);
  const size_t room = memory.size() - (96u << 20);
  AsRecipes recipes(memory.data(), uint32_t(room));
  sloppy::Scene scene(memory.data(), 0, room, W, H, 1 << 20);
  view.load(scene);
  const uint32_t map = view.shadows >= 0 ? scene.set_aside(1024 * 4 * 704) : 0;
  const uint32_t graded = view.stage && view.table == 17 ? scene.set_aside(SLOPPY_TABLE_BYTES) : 0;
  if (graded) sloppy::write_table(scene.memory(graded), view.grade);
  // the machine only has tables with 17 points
  sloppy::ColorTable table;
  if (view.table) table.make(view.grade, view.table);
  const std::function<void(const int*, uint8_t*)> grade = [&](const int* in, uint8_t* out) {
    if (view.table) { table.look(in, out); return; }
    float a[3], b[3];
    for (int k = 0; k < 3; k++) a[k] = float(in[k]) / 510;
    sloppy::graded(view.grade, a, b);
    for (int k = 0; k < 3; k++) out[k] = uint8_t(b[k] * 255 + .5f);
  };
  for (int i = 0; i < view.frames; i++) {
    if (map) {
      view.cast(scene, i); sloppy::apply_map(nullptr, scene, map);
      Golden g(W, H, 2); g.memory = memory.data();
      const Config config = settings_in([](uint32_t r) { return registers[r]; });
      for (uint32_t t = 0; t < scene.count(); t++) g.draw(triangle_at(&memory[scene.list_address() + t * 64]), config);
      g.write(&memory[map]);
    }
    view.draw(scene, i);
    sloppy::apply(nullptr, view.look, scene, view.distance, view.seconds(i));
    if (map && !sloppy::apply_shadows(nullptr, scene, map)) printf("note: no shadows, the numbers don't fit\n");
    sloppy::apply_colors(nullptr, scene, graded);
    Config config = settings_in([](uint32_t r) { return registers[r]; });
    if (view.stage && !graded) config.grade = &grade;
    Golden g(W, H, 2); g.memory = memory.data();
    if (view.as_recipes) recipes.rewrite(scene.list_address(), scene.count(), view.stage >= 2);
    for (uint32_t t = 0; t < scene.count(); t++) g.draw(triangle_at(&memory[scene.list_address() + t * 64]), config);
    if (g.n.steps) printf("frame %d: %u pixels, %u colors, %.1f steps and %.1f lookups a pixel, %.1f million steps\n", i, g.n.cooked, g.n.colors, double(g.n.steps) / g.n.cooked, double(g.n.lookups) / g.n.cooked, g.n.steps * 1e-6);
    view.save(g.finish(), W, H, i);
  }
  printf("%d pictures in %s\n", view.frames, view.out.c_str());
}
