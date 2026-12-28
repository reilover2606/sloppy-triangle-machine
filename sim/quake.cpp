// Quake on the whole system: Quake's game code and quake/card.c make the triangles, and the circuit draws them through software/sloppy.h, as in system.cpp.
//   quake DIRECTORY OUTDIR [options, see game.h] [-- commands for Quake's console]
// DIRECTORY is the one that has id1 in it. Commands after an @60 wait until the 60th frame. If nothing is said, a triangle's edge can be 4 pixels off (budget 64).
#include "game.h"
extern "C" {
#include "../quake/card.h"
}

static Game game("quake", 0x400000, 256u << 20);
extern "C" void* card_memory(uint32_t a) { return ram->at(a); }
extern "C" void card_flush(uint32_t a, uint32_t n) { game.flush(a, n); }
extern "C" void card_frame(int n) { if (quake_time()) game.frame(n); }

int main(int argc, char** argv) {
  if (argc < 3) { printf("usage: quake DIRECTORY OUTDIR [frames N] [skip N] [every N] ... [-- commands]: see sim/game.h\n"); return 2; }
  game.out = argv[2]; game.config.budget = 64; game.lit = 75; game.brighter = 230;
  int i = game.options(argc, argv, 3);
  card_sharp = game.sharp;
  std::string commands; std::vector<std::pair<int, std::string>> later;
  for (i++; i < argc; i++) {
    if (argv[i][0] == '@') later.push_back({atoi(argv[i] + 1), ""});
    else (later.empty() ? commands : later.back().second) += std::string(argv[i]) + " ";
  }
  game.power();
  game.original = [](const std::string& file, const std::vector<Pixel>& p) { return game.against(file, p, card_original, 320, 240); };
  card_setup(WIDTH, HEIGHT, game.list, game.paint, game.paint_bytes);
  quake_start(argv[1], commands.c_str());
  for (size_t next = 0;;) {
    for (; next < later.size() && game.seen >= later[next].first; next++) quake_command(later[next].second.c_str());
    quake_run(1 / 30.);
  }
}
