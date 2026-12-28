// Quake III on the whole system: ioquake3's code draws with the small OpenGL in gl/card.c, which makes the triangles, and the circuit draws those
// through software/sloppy.h, as in system.cpp.
//   quake3 DIRECTORY GAME OUTDIR [options, see game.h] [-- what goes on the game's command line]
// DIRECTORY/GAME is where its files are: baseq3 for Quake III, baseoa for OpenArena.
#include "game.h"
extern "C" {
#include "../gl/card.h"
#include "../quake3/host.h"
}

static Game game("quake3", (GL_CARD_LIST_BYTES + GL_CARD_EXTRA_BYTES + 4095) & ~4095u, 768u << 20);
extern "C" void* card_memory(uint32_t a) { return ram->at(a); }
extern "C" void card_flush(uint32_t a, uint32_t n) { game.flush(a, n); }
extern "C" void card_frame(int n) {
  if (!quake3_time()) return;
  const gl_card_counts& c = gl_card_last;
  static int told = 0;
  if (game.seen >= game.skip && (game.seen - game.skip) % game.every == 0 && told != game.seen) {
    told = game.seen;
    printf("at %.1f s: %d solid, %d added, %d glass, %d from the recipe; %d cut, %d left out, %d unknown, %.0f MB of textures\n", quake3_time() / 1e3, c.solid, c.added, c.glass, c.mixed, c.split, c.dropped, c.unknown, c.texture_bytes / 1048576.);
  }
  game.frame(n);
}

int main(int argc, char** argv) {
  if (argc < 4) { printf("usage: quake3 DIRECTORY GAME OUTDIR [frames N] [skip N] [every N] ... [-- the game's own]: see sim/game.h\n"); return 2; }
  game.out = argv[3];
  int i = game.options(argc, argv, 4);
  std::string commands = "+set fs_homepath " + game.out + "/home ";      // where it writes its settings: not the same place for two at once
  for (i++; i < argc; i++) commands += std::string(argv[i]) + " ";
  game.power();
  if (!game.quick && !sloppy_has_recipes(dev)) die("Quake III needs a machine with recipes: make with RECIPES=1");
  sloppy::Recipe recipe;
  const std::string wrong = sloppy::write_recipe(GL_CARD_RECIPE, recipe);
  if (!wrong.empty()) die(wrong);
  const auto bytes = recipe.bytes();
  gl_card_setup(WIDTH, HEIGHT, game.list, game.list + GL_CARD_LIST_BYTES, game.paint, game.paint_bytes, bytes.data(), int(bytes.size()), 2);
  static std::vector<uint32_t> plain(size_t(WIDTH) * HEIGHT);
  if (game.compare) game.original = [](const std::string& file, const std::vector<Pixel>& p) {
    double off = 0;
    std::vector<Pixel> q(p);
    for (size_t i = 0; i < p.size(); i++) {
      const uint32_t v = plain[i];
      off += std::abs(int(v >> 16 & 255) - int(p[i].r)) + std::abs(int(v >> 8 & 255) - int(p[i].g)) + std::abs(int(v & 255) - int(p[i].b));
      q[i].r = v >> 16 & 255; q[i].g = v >> 8 & 255; q[i].b = v & 255;
    }
    game.picture(file, q);
    return off / double(p.size() * 3) / 2.55;
  };
  quake3_start(argv[1], argv[2], WIDTH, HEIGHT, commands.c_str());
  // the exact drawing is slow: only for the frames that are compared
  for (int f = 0;; f++) { gl_card_plain = game.compare && game.seen >= game.skip && (game.seen - game.skip) % game.every == 0 ? plain.data() : nullptr; quake3_run(f % 3 ? 33 : 34); }
}
