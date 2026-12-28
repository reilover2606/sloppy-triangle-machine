// Doom on the whole system: Doom's game code and doom/card.c make the triangles, and the circuit draws them through software/sloppy.h, as in system.cpp.
//   doom WAD OUTDIR [options, see game.h] [-- Doom's own arguments]
// compare: Doom draws the same moments its own way as well.
#include "game.h"
extern "C" {
#include "../doom/card.h"
void doomgeneric_Create(int argc, char** argv);
void doomgeneric_Tick(void);
extern int singletics, wipegamestate, gamestate, screenblocks, gametic;
void R_SetViewSize(int blocks, int detail);
}

static Game game("doom", 0x400000, 128u << 20);
extern "C" void* card_memory(uint32_t a) { return ram->at(a); }
extern "C" void card_flush(uint32_t a, uint32_t n) { game.flush(a, n); }
extern "C" void DG_DrawFrame() { game.frame(card_frame()); }
// time stands still but for Doom's own clock ticks: one a frame
extern "C" void DG_Init() {}
extern "C" void DG_SleepMs(uint32_t) {}
extern "C" uint32_t DG_GetTicksMs() { static uint32_t ms = 0; return ms += 1; }
extern "C" int DG_GetKey(int*, unsigned char*) { return 0; }
extern "C" void DG_SetWindowTitle(const char*) {}

int main(int argc, char** argv) {
  if (argc < 3) { printf("usage: doom WAD OUTDIR [frames N] [skip N] [every N] ... [-- Doom's own]: see sim/game.h\n"); return 2; }
  game.out = argv[2]; game.skip = 100;
  int i = game.options(argc, argv, 3);
  game.power();
  static std::vector<uint32_t> own(320 * 200);
  if (game.compare) {
    card_original = own.data();
    game.original = [](const std::string& file, const std::vector<Pixel>& p) { return game.against(file, p, own.data(), 320, 200); };
  }
  card_setup(WIDTH, HEIGHT, game.list, game.paint, game.paint_bytes);
  static std::vector<char*> args{argv[0], (char*)"-iwad", argv[1]};
  for (i++; i < argc; i++) args.push_back(argv[i]);
  args.push_back(nullptr);
  singletics = 1;                                    // one step of the game for every frame
  doomgeneric_Create(int(args.size()) - 1, args.data());
  R_SetViewSize(screenblocks = 10, 0);
  for (;;) { wipegamestate = gamestate; doomgeneric_Tick(); }
}
