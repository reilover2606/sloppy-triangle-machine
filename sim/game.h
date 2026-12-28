// What the benches of all games have in common: their options, drawing a frame with the answer key and the circuit, comparing the two, timing it, and saving
// pictures. Doom, Quake and Quake III are timed in exactly the same way.
//
// Counting from when the game starts, 30 frames a second, and after the first `skip`, the circuit draws one frame in `every`, `frames` in all, each checked against
// the answer key and saved. screen: and once, that a monitor would show it. quick: the answer key draws them alone, which is much faster, and right just as well. movie N: it also saves every Nth frame in between.
//   how sloppy   budget N, in 1/16 pixel, and what that's for: colors, light, soft edges; sharp: but not with the colors of monsters and things
//                sloppy: colors with 4 pixels. share: 2x2 pixels have one color, the same as colors budget 16
//   looks        smooth, flatten N, bands N, far N N N, ink, from N, thick N, pen RRGGBB, paper N, fade N, sheet RRGGBB, wobble N: see sloppy.h; pen is the ink's color, sheet the paper's
//   recipes      style plain|etched|halftone|watercolor|dither|hatch, lit PERCENT, brighter PERCENT
#pragma once
#define main system_main
#include "system.cpp"
#undef main
#include <unistd.h>
#include "restyle.h"

struct Game {
  const char* name;
  std::string out, style_name;
  int want = 3, skip = 30, every = 100, mhz = 150, movie = 0, lit = 100, brighter = 160, seen = 0, drawn = 0, filmed = 0, back = 0;
  bool quick = false, sharp = false, compare = false, screen_too = false;
  double total_ms = 0, worst_ms = 0;
  uint32_t list, paint, paint_bytes, style_at;
  Config config;
  std::unique_ptr<Restyle> style;
  std::function<double(const std::string&, const std::vector<Pixel>&)> original;      // saves the game's own drawing, and says how far off ours is, in percent

  // list_bytes: for the triangles, and what goes with them
  Game(const char* name, uint32_t list_bytes, uint32_t paint_bytes) : name(name), list(LISTS), paint(LISTS + list_bytes), paint_bytes(paint_bytes), style_at(paint + paint_bytes) { config.textures = 1; }

  // Reads options from i on, up to --, and returns where that was
  int options(int argc, char** argv, int i) {
    for (; i < argc && std::string(argv[i]) != "--"; i++) {
      const std::string a = argv[i];
      auto number = [&] { return i + 1 < argc ? std::max(0, atoi(argv[++i])) : 0; };
      auto color = [&] { return i + 1 < argc ? int(strtol(argv[++i], nullptr, 16) & 0xffffff) : 0; };
      if (a == "frames") want = std::max(1, number()); else if (a == "skip") skip = number(); else if (a == "every") every = std::max(1, number());
      else if (a == "mhz") mhz = std::max(50, number()); else if (a == "movie") movie = number(); else if (a == "quick") quick = true; else if (a == "compare") compare = true; else if (a == "screen") screen_too = true;
      else if (a == "style") { if (i + 1 < argc) style_name = argv[++i]; if (!Restyle::exists(style_name)) die("there is no style " + style_name); }
      else if (a == "lit") lit = number(); else if (a == "brighter") brighter = number();
      else if (a == "budget") config.budget = std::min(127, number()); else if (a == "soft") config.soft = true;
      else if (a == "colors") config.coarse = true; else if (a == "light") config.coarse_light = true; else if (a == "sharp") sharp = true;
      else if (a == "share") { config.coarse = true; config.budget = 16; } else if (a == "sloppy") { config.coarse = true; config.budget = 64; }
      else if (a == "smooth") config.smooth = true; else if (a == "flatten") config.flatten = std::min(3, number()); else if (a == "bands") config.bands = std::min(7, number());
      else if (a == "far") for (int& f : config.far) f = std::min(65535, number());
      else if (a == "ink") config.ink = true; else if (a == "from") config.ink_from = number(); else if (a == "thick") config.ink_thick = number();
      else if (a == "pen") config.ink_color = color(); else if (a == "sheet") config.paper_color = color(); else if (a == "fade") config.fade = std::min(7, number());
      else if (a == "wobble") config.wobble = std::min(15, number()); else if (a == "paper") config.paper = std::min(7, number());
      else die("don't know what " + a + " means");
    }
    return i;
  }
  void power() {
    Verilated::randReset(2);
    const Speed speed{"", (mhz * 250 + 999) / 1000, (mhz * 50 + 999) / 1000, 1};
    const uint32_t all = style_at + Restyle::BYTES;
    clk_half = 500000 / mhz;
    if (quick) ram = new Memory<DrawPort>(all, speed); else power_on(all - LISTS, speed, nullptr);
    if (style_name.empty()) return;
    if (!quick && !sloppy_has_recipes(dev)) die("styles need a machine with recipes: make with RECIPES=1");
    style.reset(new Restyle(ram->at(0), style_at, style_name, float(lit) / 100, float(brighter) / 100, config.coarse && config.budget >= 16));
  }
  void flush(uint32_t a, uint32_t n) const { if (a + size_t(n) > ram->bytes.size()) die(std::string(name) + "'s side writes past the end of memory"); }
  void picture(const std::string& file, const std::vector<Pixel>& p) const {
    std::ofstream f(out + "/" + file, std::ios::binary); f << "P6\n" << WIDTH << " " << HEIGHT << "\n255\n";
    for (auto& q : p) { f.put(char(q.r)); f.put(char(q.g)); f.put(char(q.b)); }
    if (!f) die("can't write to " + out);
  }
  // the game has finished a frame, with n triangles in the list
  void frame(int n) {
    const int at = seen++ - skip;
    if (at < 0) return;
    const bool draw = at % every == 0, film = movie && at % movie == 0;
    if (!draw && !film) return;
    config.phase = seen / 4 * 11 & 255;
    if (style) style->rewrite(list, uint32_t(n));
    Golden g(WIDTH, HEIGHT, LAYERS); g.memory = ram->at(0);
    for (int i = 0; i < n; i++) g.draw(get(list + uint32_t(i) * 64), config);
    char file[64];
    if (film) { snprintf(file, sizeof file, "movie_%05d.ppm", filmed++); picture(file, g.finish()); }
    if (!draw) return;
    snprintf(file, sizeof file, "%s_%03d.ppm", name, drawn); picture(file, g.finish());
    snprintf(file, sizeof file, "%s_%03d_original.ppm", name, drawn);
    if (original) printf("%4.1f%% from the game's own drawing. ", original(file, g.finish()));
    if (g.n.cooked) printf("%u pixels from recipes, %.1f steps and %.1f lookups each. ", g.n.cooked, double(g.n.steps) / g.n.cooked, double(g.n.lookups) / g.n.cooked);
    if (quick) printf("frame %5d: %5d triangles, %7u depth tests, %7u colors, %7u lights, %7u see-through\n", seen, n, g.n.ztests, g.n.colors, g.n.lights, g.n.layers);
    else {
      sloppy_textures(dev, paint, 1); configure(config); sloppy_picture(dev, PICTURES[back]);
      const uint64_t start = now_ps;
      sloppy_draw(dev, list, uint32_t(n)); sloppy_end(dev);
      while (!sloppy_done(dev)) for (int i = 0; i < 50; i++) tick();
      const double ms = double(now_ps - start) / 1e9;
      total_ms += ms; worst_ms = std::max(worst_ms, ms);
      snprintf(file, sizeof file, "frame %d", seen); check(PICTURES[back], g, file);
      if (sloppy_status(dev) & (SLOPPY_NO_ROOM | SLOPPY_MEMORY_ERROR | SLOPPY_REFUSED)) die("wrong status after a frame");
      if (screen_too && !drawn) {                      // the screen side takes the longest to simulate: once is enough
        sloppy_show(dev, PICTURES[back]); sloppy_screen(dev, 1, 0);
        while (!sloppy_showing(dev, PICTURES[back])) tick();
        for (const uint64_t until = screen.frames + 2; screen.frames < until;) tick();
        if (screen.last != on_screen(g, 0)) die("the screen shows something else");
        if (reg_read(SLOPPY_MISSED)) die("screen frames were missed");
        sloppy_screen(dev, 0, 0);
      }
      printf("frame %5d: %5d triangles, %7u depth tests, %7u colors, %7u lights, %7u see-through, %6u blocks read, %5.1f ms\n", seen, n, g.n.ztests, g.n.colors, g.n.lights, g.n.layers,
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
  // Saves the game's own drawing, across by down colors 0xrrggbb or 0xffffffff where the view isn't, in the middle of ours and stretched to its height
  double against(const std::string& file, const std::vector<Pixel>& p, const uint32_t* own, int across, int down) const {
    std::ofstream f(out + "/" + file, std::ios::binary); f << "P6\n" << WIDTH << " " << HEIGHT << "\n255\n";
    std::vector<std::array<int, 4>> sum(size_t(across * down));
    const double wide = HEIGHT / 240.;                 // both games were made for screens of 4 by 3, on which 320 across are 240 down
    for (int y = 0; y < HEIGHT; y++) for (int x = 0; x < WIDTH; x++) {
      const int cx = int(std::floor((x + .5 - WIDTH / 2) / wide + across / 2)), cy = int((y + .5) * down / HEIGHT); uint32_t v = 0;
      if (cx >= 0 && cx < across) {
        const Pixel& q = p[size_t(y * WIDTH + x)]; auto& s = sum[size_t(cy * across + cx)]; s[0] += q.r; s[1] += q.g; s[2] += q.b; s[3]++;
        if (own[cy * across + cx] != 0xffffffff) v = own[cy * across + cx];
      }
      f.put(char(v >> 16)); f.put(char(v >> 8)); f.put(char(v));
    }
    double off = 0; int n = 0;
    for (size_t i = 0; i < sum.size(); i++) if (own[i] != 0xffffffff) for (int k = 0; k < 3; k++, n++) off += std::abs(sum[i][size_t(k)] / double(sum[i][3]) - (own[i] >> (16 - 8 * k) & 255));
    return n ? off / n / 2.55 : 0;
  }
};
