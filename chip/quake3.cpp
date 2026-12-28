// Quake III: ioquake3's code draws with the small OpenGL in games/gl/card.c, which makes the triangles, and the model draws those.
//   quake3 DIRECTORY GAME OUTDIR [options, see game.h] [-- what goes on the game's command line]
// DIRECTORY/GAME is where its files are: baseq3 for Quake III, baseoa for OpenArena.
#include "game.h"
#include "recipe_text.h"
extern "C" {
#include "../games/gl/card.h"
#include "../games/quake3/host.h"
}

static Game game("quake3", (GL_CARD_LIST_BYTES + GL_CARD_EXTRA_BYTES + 4095) & ~4095u, 768u << 20);
extern "C" void* card_memory(uint32_t a) { return game.at(a); }
extern "C" void card_flush(uint32_t a, uint32_t n) { game.flush(a, n); }
extern "C" void card_frame(int n) { if (quake3_time()) game.frame(n); }

int main(int argc, char** argv) {
  if (argc < 4) { printf("usage: quake3 DIRECTORY GAME OUTDIR [frames N] [skip N] [every N] ... [-- the game's own]: see chip/game.h\n"); return 2; }
  game.out = argv[3];
  int i = game.options(argc, argv, 4);
  std::string commands = "+set fs_homepath " + game.out + "/home ";      // where it writes its settings: not the same place for two at once
  for (i++; i < argc; i++) commands += std::string(argv[i]) + " ";
  gl_card_veils = !game.check;                                           // the first machine doesn't know them
  sloppy::Recipe recipe;
  const std::string wrong = sloppy::write_recipe(GL_CARD_RECIPE, recipe);
  if (!wrong.empty()) die(wrong);
  const auto bytes = recipe.bytes();
  gl_card_setup(WIDTH, HEIGHT, game.list, game.list + GL_CARD_LIST_BYTES, game.paint, game.paint_bytes, bytes.data(), int(bytes.size()), 2);
  quake3_start(argv[1], argv[2], WIDTH, HEIGHT, commands.c_str());
  for (int f = 0;; f++) quake3_run(f % 3 ? 33 : 34);
}
