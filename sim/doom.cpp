// Doom on the whole system: Doom's game code and doom/card.c make the triangles, and
// the circuit draws them through software/sloppy.h, as in system.cpp.
//   doom WAD OUTDIR [frames N] [skip N] [every N] [mhz N] [sloppy] [style plain|halftone|watercolor|dither|hatch] [lit PERCENT] [brighter PERCENT] [share] [quick] [compare] [movie N] [-- Doom's own arguments]
// Of the frames after the first `skip`, the circuit draws one in `every`, `frames`
// in all, each checked against the answer key and saved. quick: the answer key
// draws them alone. compare: Doom draws them its own way as well. movie N: it also saves every Nth frame in between.
#define main system_main
#include "system.cpp"
#undef main
#include <array>
#include <unistd.h>
#include "restyle.h"
extern "C" {
#include "../doom/card.h"
void doomgeneric_Create(int argc, char** argv);
void doomgeneric_Tick(void);
extern int singletics, wipegamestate, gamestate, screenblocks, gametic;
void R_SetViewSize(int blocks, int detail);
}

static const uint32_t LIST = LISTS, PAINT = LIST + 0x400000, PAINT_BYTES = 128u << 20, STYLE = PAINT + PAINT_BYTES, ALL = STYLE + Restyle::BYTES;
extern "C" void* card_memory(uint32_t a) { return ram->at(a); }
extern "C" void card_flush(uint32_t a, uint32_t n) { if (a + size_t(n) > ram->bytes.size()) die("Doom's side writes past the end of memory"); }

static std::string out_dir;
static int want = 3, skip = 100, every = 100, mhz = 150, movie = 0, seen_frames = 0, drawn = 0, movie_frames = 0, back = 0;
static std::unique_ptr<Restyle> style;        // recipes for its triangles, if one is asked for
static std::string style_name; static int lit = 100, brighter = 160;       // percent
static bool cheap = false, share = false, quick = false;
static double total_ms = 0, worst_ms = 0;

static void picture(const std::string& name, const std::vector<Pixel>& p) {
  std::ofstream f(out_dir + "/" + name, std::ios::binary); f << "P6\n" << WIDTH << " " << HEIGHT << "\n255\n";
  for (auto& q : p) { f.put(char(q.r)); f.put(char(q.g)); f.put(char(q.b)); }
}
// How far off Doom's own drawing of the same moment is. Its 320 columns are 2.8 of
// our pixels wide, in the middle of our view, and its 200 rows are 3.36 tall.
static std::vector<uint32_t> original(320 * 200);
static double compare(const std::string& name, const std::vector<Pixel>& p) {
  std::ofstream f(out_dir + "/" + name, std::ios::binary); f << "P6\n" << WIDTH << " " << HEIGHT << "\n255\n";
  std::vector<std::array<int, 4>> sum(320 * 200);
  for (int y = 0; y < HEIGHT; y++) for (int x = 0; x < WIDTH; x++) {
    const int cx = int(std::floor((x + .5 - WIDTH / 2) / 2.8 + 160)), cy = int((y + .5) * 200 / HEIGHT); uint32_t v = 0;
    if (cx >= 0 && cx < 320) {
      const Pixel& q = p[y * WIDTH + x]; auto& s = sum[cy * 320 + cx]; s[0] += q.r; s[1] += q.g; s[2] += q.b; s[3]++;
      if (original[cy * 320 + cx] != 0xffffffff) v = original[cy * 320 + cx];
    }
    f.put(char(v >> 16)); f.put(char(v >> 8)); f.put(char(v));
  }
  double off = 0; int n = 0;
  for (int i = 0; i < 320 * 200; i++) if (original[i] != 0xffffffff) for (int k = 0; k < 3; k++, n++)
    off += std::abs(sum[i][k] / double(sum[i][3]) - (original[i] >> (16 - 8 * k) & 255));
  return n ? off / n / 2.55 : 0;
}
static Config config() { Config c; c.textures = 1; if (cheap) { c.budget = 64; c.coarse = true; } else if (share) { c.budget = 16; c.coarse = true; } return c; }

extern "C" void DG_DrawFrame() {
  const int n = card_frame(), at = seen_frames++ - skip;
  if (at < 0) return;
  const bool draw = at % every == 0, film = movie && at % movie == 0;
  if (!draw && !film) return;
  const Config c = config();
  if (style) style->rewrite(LIST, uint32_t(n));
  Golden g(WIDTH, HEIGHT, LAYERS); g.memory = ram->at(0);
  for (int i = 0; i < n; i++) g.draw(get(LIST + uint32_t(i) * 64), c);
  char name[64];
  if (film) { snprintf(name, sizeof name, "movie_%05d.ppm", movie_frames++); picture(name, g.finish()); }
  if (!draw) return;
  snprintf(name, sizeof name, "doom_%03d.ppm", drawn); picture(name, g.finish());
  if (card_original) { snprintf(name, sizeof name, "doom_%03d_original.ppm", drawn); printf("%.1f%% from Doom's own drawing. ", compare(name, g.finish())); }
  if (g.n.cooked) printf("%u pixels from recipes, %.1f steps and %.1f lookups each. ", g.n.cooked, double(g.n.steps) / g.n.cooked, double(g.n.lookups) / g.n.cooked);
  if (quick) printf("frame %5d: %5d triangles, %7u depth tests, %7u colors\n", seen_frames, n, g.n.ztests, g.n.colors);
  else {
    sloppy_textures(dev, PAINT, 1); configure(c); sloppy_picture(dev, PICTURES[back]);
    const uint64_t start = now_ps;
    sloppy_draw(dev, LIST, uint32_t(n)); sloppy_end(dev);
    while (!sloppy_done(dev)) for (int i = 0; i < 50; i++) tick();
    const double ms = double(now_ps - start) / 1e9;
    total_ms += ms; worst_ms = std::max(worst_ms, ms);
    snprintf(name, sizeof name, "frame %d", seen_frames); check(PICTURES[back], g, name);
    if (sloppy_status(dev) & (SLOPPY_NO_ROOM | SLOPPY_MEMORY_ERROR | SLOPPY_REFUSED)) die("wrong status after a frame");
    if (!drawn) {                                    // the screen side takes the longest to simulate: once is enough
      sloppy_show(dev, PICTURES[back]); sloppy_screen(dev, 1, 0);
      while (!sloppy_showing(dev, PICTURES[back])) tick();
      for (const uint64_t until = screen.frames + 2; screen.frames < until;) tick();
      if (screen.last != on_screen(g, 0)) die("the screen shows something else");
      if (reg_read(SLOPPY_MISSED)) die("screen frames were missed");
      sloppy_screen(dev, 0, 0);
    }
    printf("frame %5d: %5d triangles, %7u depth tests, %7u colors, %6u texture blocks, %5.1f ms\n", seen_frames, n, g.n.ztests, g.n.colors,
           sloppy_count(dev, SLOPPY_TEXTURE_READS), ms);
    back ^= 1;
  }
  fflush(stdout);
  if (++drawn == want) {
    if (quick) printf("%d frames drawn by the answer key alone\n", drawn);
    else printf("PASSED: %d frames, every pixel is right. On average %.1f ms, at worst %.1f ms, at %d MHz\n", drawn, total_ms / drawn, worst_ms, mhz);
    fflush(stdout); _exit(0);
  }
}
// time stands still but for Doom's own clock ticks: one a frame
extern "C" void DG_Init() {}
extern "C" void DG_SleepMs(uint32_t) {}
extern "C" uint32_t DG_GetTicksMs() { static uint32_t ms = 0; return ms += 1; }
extern "C" int DG_GetKey(int*, unsigned char*) { return 0; }
extern "C" void DG_SetWindowTitle(const char*) {}

int main(int argc, char** argv) {
  if (argc < 3) { printf("usage: doom WAD OUTDIR [frames N] [skip N] [every N] [mhz N] [sloppy] [style plain|halftone|watercolor|dither|hatch] [lit PERCENT] [brighter PERCENT] [share] [quick] [compare] [movie N] [-- Doom's arguments]\n"); return 2; }
  out_dir = argv[2];
  int i = 3;
  for (; i < argc && std::string(argv[i]) != "--"; i++) {
    const std::string a = argv[i]; auto number = [&] { return i + 1 < argc ? std::max(0, atoi(argv[++i])) : 0; };
    if (a == "frames") want = std::max(1, number()); else if (a == "skip") skip = number(); else if (a == "every") every = std::max(1, number());
    else if (a == "mhz") mhz = std::max(50, number()); else if (a == "movie") movie = number(); else if (a == "sloppy") cheap = true; else if (a == "share") share = true; else if (a == "quick") quick = true; else if (a == "style") { if (i + 1 < argc) style_name = argv[++i]; if (!Restyle::exists(style_name)) die("there is no style " + style_name); } else if (a == "lit") lit = number(); else if (a == "brighter") brighter = number(); else if (a == "compare") card_original = original.data();
    else die("don't know what " + a + " means");
  }
  Verilated::randReset(2);
  const Speed speed{"", (mhz * 250 + 999) / 1000, (mhz * 50 + 999) / 1000, 1};
  clk_half = 500000 / mhz;
  if (quick) ram = new Memory<DrawPort>(ALL, speed); else power_on(ALL - LISTS, speed, nullptr);
  if (!style_name.empty()) {
    if (!quick && !sloppy_has_recipes(dev)) die("styles need a machine with recipes: make with RECIPES=1");
    style.reset(new Restyle(ram->at(0), STYLE, style_name, float(lit) / 100, float(brighter) / 100, cheap || share));
  }
  card_setup(WIDTH, HEIGHT, LIST, PAINT, PAINT_BYTES);
  static std::vector<char*> args{argv[0], (char*)"-iwad", argv[1]};
  for (i++; i < argc; i++) args.push_back(argv[i]);
  args.push_back(nullptr);
  singletics = 1;                                    // one step of the game for every frame
  doomgeneric_Create(int(args.size()) - 1, args.data());
  R_SetViewSize(screenblocks = 10, 0);
  for (;;) { wipegamestate = gamestate; doomgeneric_Tick(); }
}
