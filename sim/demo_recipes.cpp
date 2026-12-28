// Writes software/demo_recipes.h: the styles that the board's program shows, as the machine reads them. That program is in C, and
// can't turn text into recipes itself.
#include <cstdio>
#include "demo_style.h"

int main() {
  printf("/* Made by sim/demo_recipes.cpp from engine/recipes.h: make demo-recipes. make demo says if it's out of date. */\n"
         "typedef struct { const char *name; uint32_t bytes; const uint32_t *words; } demo_recipe;\n");
  const char* names[] = {"dither", "hatch", "halftone", "watercolor"};
  for (const char* name : names) {
    sloppy::Recipe r;
    const std::string wrong = sloppy::write_recipe(demo_style(name), r);
    if (!wrong.empty()) { fprintf(stderr, "%s\n", wrong.c_str()); return 1; }
    const auto b = r.bytes();
    printf("static const uint32_t demo_%s[] = {", name);
    for (size_t i = 0; i < b.size(); i += 4) { uint32_t w; memcpy(&w, &b[i], 4); printf("%s0x%x,", i % 32 ? " " : "\n  ", w); }
    printf("\n};\n");
  }
  printf("static const demo_recipe demo_recipes[DEMO_STYLES] = {\n");
  for (const char* name : names) printf("  {\"%s\", sizeof demo_%s, demo_%s},\n", name, name, name);
  printf("};\n");
}
