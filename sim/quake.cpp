// Quake on the whole system: Quake's game code and quake/card.c make the triangles, and
// the circuit draws them through software/sloppy.h, as in system.cpp.
//   quake DIRECTORY OUTDIR [frames N] [skip N] [every N] [mhz N] [budget N] [soft] [colors] [light] [sharp] [smooth] [flatten N] [bands N] [far N N N] [ink] [from N] [thick N] [pen RRGGBB] [paper N] [fade N] [sheet RRGGBB] [wobble N] [style plain|halftone|watercolor|dither|hatch] [lit PERCENT] [brighter PERCENT] [share] [quick] [movie N] [-- commands for Quake]
// DIRECTORY is the one that has id1 in it. Counting from when the level starts, 30
// frames a second, and after the first `skip`, the circuit draws one frame in `every`,
// `frames` in all, each checked against the answer key and saved. quick: the answer key
// draws them alone. Commands after an @60 wait until the 60th frame. share: 2x2 pixels have one light, the same as colors budget 16. budget: how sloppy, in 1/16 pixel; colors and light: be sloppy with
// those; the ones from smooth on are styles, see sloppy.h: pen is the ink's color, sheet the paper's; sharp: but not with the colors of monsters and things. movie N: it also saves every Nth frame in between.
#define main system_main
#include "system.cpp"
#undef main
#include <array>
#include <unistd.h>
#include "restyle.h"
extern "C" {
#include "../quake/card.h"
}

static const uint32_t LIST = LISTS, PAINT = LIST + 0x400000, PAINT_BYTES = 256u << 20, STYLE = PAINT + PAINT_BYTES, ALL = STYLE + Restyle::BYTES;
extern "C" void* card_memory(uint32_t a) { return ram->at(a); }
extern "C" void card_flush(uint32_t a, uint32_t n) { if (a + size_t(n) > ram->bytes.size()) die("Quake's side writes past the end of memory"); }

static std::string out_dir;
static int want = 3, skip = 30, every = 100, mhz = 150, movie = 0, seen_frames = 0, drawn = 0, movie_frames = 0, back = 0;
static std::unique_ptr<Restyle> style;        // recipes for its triangles, if one is asked for
static std::string style_name; static int lit = 75, brighter = 230;       // percent
static bool quick = false;
static double total_ms = 0, worst_ms = 0;
static Config config;

static void picture(const std::string& name, const std::vector<Pixel>& p) {
  std::ofstream f(out_dir + "/" + name, std::ios::binary); f << "P6\n" << WIDTH << " " << HEIGHT << "\n255\n";
  for (auto& q : p) { f.put(char(q.r)); f.put(char(q.g)); f.put(char(q.b)); }
}
// How far off Quake's own drawing of the same moment is. Its pixels are HEIGHT/240 of
// ours, in the middle.
static double compare(const std::string& name, const std::vector<Pixel>& p) {
  std::ofstream f(out_dir + "/" + name, std::ios::binary); f << "P6\n" << WIDTH << " " << HEIGHT << "\n255\n";
  std::vector<std::array<int, 4>> sum(320 * 240);
  const double scale = HEIGHT / 240.;
  for (int y = 0; y < HEIGHT; y++) for (int x = 0; x < WIDTH; x++) {
    const int cx = int(std::floor((x + .5 - WIDTH / 2) / scale + 160)), cy = int((y + .5) / scale); uint32_t v = 0;
    if (cx >= 0 && cx < 320) {
      const Pixel& q = p[y * WIDTH + x]; auto& s = sum[cy * 320 + cx]; s[0] += q.r; s[1] += q.g; s[2] += q.b; s[3]++;
      if (card_original[cy * 320 + cx] != 0xffffffff) v = card_original[cy * 320 + cx];
    }
    f.put(char(v >> 16)); f.put(char(v >> 8)); f.put(char(v));
  }
  double off = 0; int n = 0;
  for (int i = 0; i < 320 * 240; i++) if (card_original[i] != 0xffffffff) for (int k = 0; k < 3; k++, n++)
    off += std::abs(sum[i][k] / double(sum[i][3]) - (card_original[i] >> (16 - 8 * k) & 255));
  return n ? off / n / 2.55 : 0;
}

extern "C" void card_frame(int n) {
  if (!quake_time()) return;
  const int at = seen_frames++ - skip;
  if (at < 0) return;
  const bool draw = at % every == 0, film = movie && at % movie == 0;
  if (!draw && !film) return;
  config.phase = seen_frames / 4 * 11 & 255;
  if (style) style->rewrite(LIST, uint32_t(n));
  Golden g(WIDTH, HEIGHT, LAYERS); g.memory = ram->at(0);
  for (int i = 0; i < n; i++) g.draw(get(LIST + uint32_t(i) * 64), config);
  char name[64];
  if (film) { snprintf(name, sizeof name, "movie_%05d.ppm", movie_frames++); picture(name, g.finish()); }
  if (!draw) return;
  snprintf(name, sizeof name, "quake_%03d.ppm", drawn); picture(name, g.finish());
  snprintf(name, sizeof name, "quake_%03d_original.ppm", drawn);
  printf("%4.1f%% from Quake's own drawing. ", compare(name, g.finish()));
  if (g.n.cooked) printf("%u pixels from recipes, %.1f steps and %.1f lookups each. ", g.n.cooked, double(g.n.steps) / g.n.cooked, double(g.n.lookups) / g.n.cooked);
  if (quick) printf("frame %5d: %5d triangles, %7u depth tests, %7u colors, %7u lights\n", seen_frames, n, g.n.ztests, g.n.colors, g.n.lights);
  else {
    sloppy_textures(dev, PAINT, 1); configure(config); sloppy_picture(dev, PICTURES[back]);
    const uint64_t start = now_ps;
    sloppy_draw(dev, LIST, uint32_t(n)); sloppy_end(dev);
    while (!sloppy_done(dev)) for (int i = 0; i < 50; i++) tick();
    const double ms = double(now_ps - start) / 1e9;
    total_ms += ms; worst_ms = std::max(worst_ms, ms);
    snprintf(name, sizeof name, "frame %d", seen_frames); check(PICTURES[back], g, name);
    if (sloppy_status(dev) & (SLOPPY_NO_ROOM | SLOPPY_MEMORY_ERROR | SLOPPY_REFUSED)) die("wrong status after a frame");
    printf("frame %5d: %5d triangles, %7u depth tests, %7u colors, %7u lights, %6u blocks read, %5.1f ms\n", seen_frames, n, g.n.ztests, g.n.colors,
           g.n.lights, sloppy_count(dev, SLOPPY_TEXTURE_READS), ms);
    back ^= 1;
  }
  fflush(stdout);
  if (++drawn == want) {
    if (quick) printf("%d frames drawn by the answer key alone\n", drawn);
    else printf("PASSED: %d frames, every pixel is right. On average %.1f ms, at worst %.1f ms, at %d MHz\n", drawn, total_ms / drawn, worst_ms, mhz);
    fflush(stdout); _exit(0);
  }
}

int main(int argc, char** argv) {
  if (argc < 3) { printf("usage: quake DIRECTORY OUTDIR [frames N] [skip N] [every N] [mhz N] [budget N] [soft] [colors] [light] [sharp] [smooth] [flatten N] [bands N] [far N N N] [ink] [from N] [thick N] [pen RRGGBB] [paper N] [fade N] [sheet RRGGBB] [wobble N] [style plain|halftone|watercolor|dither|hatch] [lit PERCENT] [brighter PERCENT] [share] [quick] [movie N] [-- commands for Quake]\n"); return 2; }
  out_dir = argv[2]; config.textures = 1; config.budget = 64;
  int i = 3;
  for (; i < argc && std::string(argv[i]) != "--"; i++) {
    const std::string a = argv[i]; auto number = [&] { return i + 1 < argc ? std::max(0, atoi(argv[++i])) : 0; };
    auto color = [&] { return i + 1 < argc ? int(strtol(argv[++i], nullptr, 16) & 0xffffff) : 0; };
    if (a == "frames") want = std::max(1, number()); else if (a == "skip") skip = number(); else if (a == "every") every = std::max(1, number());
    else if (a == "mhz") mhz = std::max(50, number()); else if (a == "movie") movie = number(); else if (a == "quick") quick = true; else if (a == "style") { if (i + 1 < argc) style_name = argv[++i]; if (!Restyle::exists(style_name)) die("there is no style " + style_name); } else if (a == "lit") lit = number(); else if (a == "brighter") brighter = number();
    else if (a == "budget") config.budget = std::min(127, number()); else if (a == "soft") config.soft = true;
    else if (a == "colors") config.coarse = true; else if (a == "share") { config.coarse = true; config.budget = 16; } else if (a == "light") config.coarse_light = true;
    else if (a == "sharp") card_sharp = 1;
    else if (a == "smooth") config.smooth = true; else if (a == "flatten") config.flatten = std::min(3, number());
    else if (a == "bands") config.bands = std::min(7, number());
    else if (a == "far") for (int& f : config.far) f = std::min(65535, number());
    else if (a == "ink") config.ink = true; else if (a == "from") config.ink_from = number(); else if (a == "thick") config.ink_thick = number();
    else if (a == "pen") config.ink_color = color(); else if (a == "sheet") config.paper_color = color(); else if (a == "fade") config.fade = std::min(7, number());
    else if (a == "wobble") config.wobble = std::min(15, number()); else if (a == "paper") config.paper = std::min(7, number());
    else die("don't know what " + a + " means");
  }
  std::string commands; std::vector<std::pair<int, std::string>> later;
  for (i++; i < argc; i++) {
    if (argv[i][0] == '@') later.push_back({atoi(argv[i] + 1), ""});
    else (later.empty() ? commands : later.back().second) += std::string(argv[i]) + " ";
  }
  Verilated::randReset(2);
  const Speed speed{"", (mhz * 250 + 999) / 1000, (mhz * 50 + 999) / 1000, 1};
  clk_half = 500000 / mhz;
  if (quick) ram = new Memory<DrawPort>(ALL, speed); else power_on(ALL - LISTS, speed, nullptr);
  if (!style_name.empty()) {
    if (!quick && !sloppy_has_recipes(dev)) die("styles need a machine with recipes: make with RECIPES=1");
    style.reset(new Restyle(ram->at(0), STYLE, style_name, float(lit) / 100, float(brighter) / 100, config.coarse && config.budget >= 16));
  }
  card_setup(WIDTH, HEIGHT, LIST, PAINT, PAINT_BYTES);
  quake_start(argv[1], commands.c_str());
  for (size_t next = 0;;) {
    for (; next < later.size() && seen_frames >= later[next].first; next++) quake_command(later[next].second.c_str());
    quake_run(1 / 30.);
  }
}
