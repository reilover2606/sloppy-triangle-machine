// A GLB file on the whole system: engine/ makes the triangles, and the circuit draws them
// through software/sloppy.h, as in system.cpp. Every pixel is checked against the answer
// key. For the options see engine/viewer.h; for pictures without the circuit, engine/preview.cpp.
#define main system_main
#include "system.cpp"
#undef main
#include "../engine/viewer.h"
#include "as_recipes.h"
#ifndef RECIPES
#define RECIPES 0
#endif

int main(int argc, char** argv) {
  Viewer view(argc, argv);
  const uint32_t MOST = 1 << 20;
  const size_t room = size_t(MOST) * 64 + (256u << 20), more = RECIPES ? 96u << 20 : 0;
  Verilated::randReset(2);
  clk_half = 500000 / view.mhz;
  power_on(room + more, {"", (view.mhz * 250 + 999) / 1000, (view.mhz * 50 + 999) / 1000, view.slower}, nullptr);
  sloppy::Scene scene(ram->at(LISTS), LISTS, room, WIDTH, HEIGHT, MOST);
  if (!RECIPES && (!view.recipe.empty() || view.as_recipes || view.burns)) { printf("FAILED: this machine was built without recipes. Add RECIPES=1\n"); return 1; }
  AsRecipes recipes(ram->at(0), uint32_t(LISTS + room));
  view.load(scene);
  sloppy_textures(dev, ART, 1);
  if (sloppy_has_recipes(dev) != RECIPES) die("SLOPPY_BUILD is wrong");
  ram->from = LISTS + MOST * 64; ram->to = scene.set_aside(16);            // the textures
  const uint32_t graded = view.stage ? scene.set_aside(SLOPPY_TABLE_BYTES) : 0;
  if (graded) sloppy::write_table(scene.memory(graded), view.grade);
  const uint32_t map = view.shadows >= 0 ? scene.set_aside(sloppy_picture_bytes(dev)) : 0;
  double total = 0, worst = 0;
  for (int i = 0; i < view.frames; i++) {
    double map_ms = 0;
    ram->beats_between = 0;
    if (map) {
      view.cast(scene, i); sloppy::apply_map(dev, scene, map);
      Golden g(WIDTH, HEIGHT, LAYERS); g.memory = ram->at(0);
      const Config config = settings_in([](uint32_t r) { return written[r]; });
      g.settings(config);
      for (uint32_t t = 0; t < scene.count(); t++) g.draw(get(scene.list_address() + t * 64), config);
      const uint64_t start = now_ps;
      sloppy_draw(dev, scene.list_address(), scene.count()); sloppy_end(dev);
      while (!sloppy_done(dev)) for (int k = 0; k < 50; k++) tick();
      map_ms = double(now_ps - start) / 1e9;
      check(map, g, "shadow map " + std::to_string(i));
    }
    view.draw(scene, i);
    sloppy::apply(dev, view.look, scene, view.distance, view.seconds(i));
    if (map && !sloppy::apply_shadows(dev, scene, map)) die("no shadows, the numbers don't fit");
    sloppy::apply_colors(dev, scene, graded);
    if (view.as_recipes) recipes.rewrite(scene.list_address(), scene.count(), view.stage >= 2);
    const Config config = settings_in([](uint32_t r) { return written[r]; });
    Golden g(WIDTH, HEIGHT, LAYERS); g.memory = ram->at(0);
    g.settings(config);
    for (uint32_t t = 0; t < scene.count(); t++) g.draw(get(scene.list_address() + t * 64), config);
    const uint32_t to = PICTURES[i & 1];
    sloppy_picture(dev, to);
    const uint64_t start = now_ps;
    sloppy_draw(dev, scene.list_address(), scene.count()); sloppy_end(dev);
    while (!sloppy_done(dev)) for (int k = 0; k < 50; k++) tick();
    const double ms = double(now_ps - start) / 1e9 + map_ms;
    if (map) printf("(of which the shadow map: %.1f ms)\n", map_ms);
    if (sloppy_status(dev) & SLOPPY_NO_ROOM) die("the machine ran out of room for sorting: too many triangles");
    if (sloppy_status(dev) & (SLOPPY_MEMORY_ERROR | SLOPPY_REFUSED)) die("wrong status after a frame");
    check(to, g, "frame " + std::to_string(i));
    view.save(g.finish(), WIDTH, HEIGHT, i);
    printf("frame %3d: %6u triangles, %7u depth tests, %7u colors, %4.1f ms, %.2f MB of textures read\n", i, scene.count(), g.n.ztests, g.n.colors, ms, double(ram->beats_between) * 16e-6);
    if (g.n.steps) printf("           %u pixels from recipes, %.1f steps and %.1f lookups each\n", g.n.cooked, double(g.n.steps) / g.n.cooked, double(g.n.lookups) / g.n.cooked);
    if (g.n.layers) printf("           %u see-through pixels, %u times two layers became one\n", g.n.layers, g.n.merged);
    fflush(stdout);
    total += ms; worst = std::max(worst, ms);
  }
  printf("PASSED: %d frames, every pixel is right. On average %.1f ms, at worst %.1f ms, at %d MHz\n", view.frames, total / view.frames, worst, view.mhz);
}
