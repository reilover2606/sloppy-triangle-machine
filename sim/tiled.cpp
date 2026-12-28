// Test bench for the machine with outside memory. The picture ends up in the
// memory model, and every pixel and count must match the answer key.
//   tiled random [frames] [seed]          random triangles, with memory that stalls at random
//   tiled scale FILE OUTDIR LEVELS        a scene, at four budgets and four memory speeds
// Built with TEXTURE=1, triangles are 64 bytes and colors read textures.
#include <random>
#include <sys/mman.h>
#include <sys/wait.h>
#include <unistd.h>
#include "Vtiled_machine.h"
#include "memory.h"
#include "random_recipe.h"
#include "scene.h"
#include "verilated.h"

static Vtiled_machine* m;
static Memory<Vtiled_machine>* ram;
static void tick() {
  m->clk = 0; m->eval();
  ram->before(m);
  m->clk = 1; m->eval();
  if (!ram->problem.empty()) die("memory port: " + ram->problem);
}
static void settle(const Config& c) {
  m->budget = c.budget; m->use_lod = c.lod; m->use_coarse = c.coarse; m->use_soft = c.soft; m->use_coarse_light = c.coarse_light; set_style(m->style, c); set_sun(m->sun, c.sun); m->tone = tone_of(c); m->shade_clocks = c.shade_clocks;
  m->tex_count_log = c.textures == 4 ? 2 : c.textures == 2 ? 1 : 0;
}
// the picture, then sorted triangles, textures, and the lists the draws point to
static const uint32_t REC = TEXTURE ? 64 : 32, PICTURE = 0x1000, SORT = 0x800000, ART = SORT + CHUNKS * 64u,
                      LISTS = ART + (TEXTURE ? Textures::BYTES : 0);
static void put(uint32_t a, const Tri& t) {
  uint8_t* p = ram->at(a);
  memset(p, 0, REC);
  for (int i = 0; i < 3; i++) {
    const int16_t x = t.x[i], y = t.y[i]; const uint16_t z = t.z[i];
    memcpy(p + 2 * i, &x, 2); memcpy(p + 6 + 2 * i, &y, 2); memcpy(p + 21 + 2 * i, &z, 2);
    if (TEXTURE) { const uint16_t u = t.u[i], v = t.v[i]; memcpy(p + 32 + 2 * i, &u, 2); memcpy(p + 38 + 2 * i, &v, 2); }
    for (int k = 0; k < 3; k++) p[12 + 3 * i + k] = t.c[i][2 - k];
  }
  if (TEXTURE) { memcpy(p + 44, &t.texture, 4); p[48] = uint8_t(t.perspective | t.holes << 1 | t.fine << 2 | t.glow << 3 | t.surface << 4); p[49] = uint8_t(t.opacity); { const uint16_t s = uint16_t(t.shadow | t.sun[0] << 1 | t.sun[1] << 6 | t.sun[2] << 11); memcpy(p + 50, &s, 2); }
    memcpy(p + 52, &t.light, 4); memcpy(p + 56, &t.lu, 4); memcpy(p + 60, &t.lv, 4); }
}
static void draw(uint32_t a, uint32_t count) {
  m->draw_addr = a; m->draw_count = count; m->draw_valid = 1; m->clk = 0; m->eval();
  for (int i = 0; !m->draw_ready; i++) { if (i > 200000000) die("machine stopped taking draws"); tick(); m->clk = 0; m->eval(); }
  tick(); m->draw_valid = 0;
}
static std::vector<Pixel> finish(uint64_t limit) {
  m->end_frame = 1; tick(); m->end_frame = 0;
  for (uint64_t i = 0; !m->frame_done; i++) { if (i > limit) die("frame never finished"); tick(); }
  if (ram->writing()) die("frame_done came before the last write");
  if (m->out_of_room) die("sorted triangles didn't fit");
  std::vector<Pixel> out(WIDTH * HEIGHT);
  for (int y = 0; y < HEIGHT; y++) for (int x = 0; x < WIDTH; x++) {
    const uint8_t* p = ram->at(PICTURE + (y * ((WIDTH + 63) / 64 * 64) + x) * 4);
    out[y * WIDTH + x] = {p[2], p[1], p[0], p[3]};
  }
  return out;
}
static std::vector<Pixel> check(const std::vector<Pixel>& a, const Golden& g, const Config& c, const std::string& name) {
  const auto b = g.finish();
  for (size_t i = 0; i < a.size(); i++) {
    Pixel want = b[i]; want.back = std::min<int>(want.back, 255);
    if (!(a[i] == want)) die(name + ": wrong pixel at " + std::to_string(i % WIDTH) + "," + std::to_string(i / WIDTH) + ": circuit " +
      std::to_string(a[i].r) + " " + std::to_string(a[i].g) + " " + std::to_string(a[i].b) + " " + std::to_string(a[i].back) + ", answer key " +
      std::to_string(want.r) + " " + std::to_string(want.g) + " " + std::to_string(want.b) + " " + std::to_string(want.back));
  }
  const uint32_t hw[7] = {m->n_triangles, m->n_tiles, m->n_ztests, m->n_colors, m->n_solid, m->n_layers, m->n_merged};
  const uint32_t sw[7] = {g.n.triangles, g.n.tiles, g.n.ztests, g.n.colors, g.n.solid, g.n.layers, g.n.merged};
  static const char* what[7] = {"triangles", "tiles", "depth tests", "colors", "solid writes", "layers", "merged layers"};
  for (int i = 0; i < 7; i++) if (hw[i] != sw[i])
    die(name + ": " + what[i] + " is " + std::to_string(hw[i]) + ", answer key says " + std::to_string(sw[i]));
  if (m->n_clocks * uint64_t(PIPES) < uint64_t(g.n.colors) * c.shade_clocks) die(name + ": colors took too few clocks");
  if (m->n_misses > uint64_t(g.n.colors) * c.textures + 4 * uint64_t(g.n.lights) + 4 * uint64_t(g.n.lookups)) die(name + ": more textures were read than asked for");
  return b;
}
static void restart() {
  m->reset = 1; for (int i = 0; i < 4; i++) tick();
  m->reset = 0;
}
static void power_on(size_t lists, Speed s, const Textures* art) {
  ram = new Memory<Vtiled_machine>(LISTS + lists, s);
  Textures::address = ART;
  if (art) art->write(ram->at(ART));
  m = new Vtiled_machine;
  m->sort_base = SORT; m->tex_base = ART; m->tex_count_log = 0; m->picture_base = PICTURE; m->shade_clocks = 1; m->draw_valid = 0; m->end_frame = 0;
  restart();
}

// Recipes, all new for a frame: more programs and materials than there's room for at once
#ifndef RECIPES
#define RECIPES 0
#endif
struct Cooks {
  uint32_t extras, end; int left = 0; std::vector<uint32_t> materials;
  template <class R> Cooks(uint32_t from, uint32_t bytes, uint32_t art, std::mt19937& rng, R pick) : extras(from), end(from + bytes) {
    auto put = [&](uint32_t at, uint32_t v) { memcpy(ram->at(at), &v, 4); };
    uint32_t at = from + 64 * 1000; std::vector<uint32_t> programs;
    const bool nothing = pick(0, 1);                         // some may be nothing
    for (int n = pick(1, 10); n > 0; n--) {
      sloppy::Recipe r; std::string wrong;
      do wrong = sloppy::write_recipe(random_recipe(rng, pick(0, 2) ? 12 : 100), r); while (!wrong.empty() || (!nothing && r.kills()));
      const auto b = r.bytes();
      memcpy(ram->at(at), b.data(), b.size()); programs.push_back(at); at += uint32_t(b.size());
    }
    for (int n = pick(1, 30); n > 0; n--, at += 192) {
      put(at, programs[size_t(pick(0, int(programs.size()) - 1))]);
      for (uint32_t i = 0; i < 4; i++) put(at + 4 + 4 * i, art + 64 * uint32_t(pick(0, int(Textures::BYTES / 64) - 87381)) + uint32_t(pick(0, 8)) + 16 * uint32_t(pick(0, 1)));
      const int range = pick(0, 1) ? 131071 : 8192;
      for (uint32_t i = 0; i < 32; i++) put(at + 32 + 4 * i, uint32_t(pick(-range, range)));
      materials.push_back(at);
    }
    if (at > end) die("no room for recipes");
  }
  template <class R> void give(Tri& t, std::mt19937& rng, R pick) {
    for (uint32_t i = 0; i < 15; i++) { const uint32_t v = rng(); memcpy(ram->at(extras + 4 * i), &v, 4); }
    const uint32_t m = materials[size_t(pick(0, 3) ? int(extras / 64 / 16) % int(materials.size()) : pick(0, int(materials.size()) - 1))];
    memcpy(ram->at(extras + 60), &m, 4);
    t.light = extras | 15u | (rng() & 32); extras += 64;
  }
};

static int run_random(int frames, unsigned seed) {
  Verilated::randSeed(int(seed));          // each seed starts from other junk
  std::mt19937 rng(seed);
  auto R = [&](int lo, int hi) { return lo + int(rng() % unsigned(hi - lo + 1)); };
  static const Textures* sets[2] = {TEXTURE ? new Textures(true, 1) : nullptr, TEXTURE ? new Textures(true, 2) : nullptr};
  const Textures* art = sets[0];
  power_on(RECIPES ? 2 << 20 : 1 << 20, {"", 20, 5, 1}, art);
  uint64_t triangles = 0, copies = 0, longest = 0, misses = 0, lookups = 0, all_cooked = 0, steps = 0;
  for (int f = 0; f < frames; f++) {
    Config c;
    static const int budgets[] = {0, 4, 8, 15, 16, 17, 32, 47, 48, 64, 127};
    c.budget = budgets[R(0, 10)]; c.coarse = R(0, 1); c.soft = R(0, 1); c.shade_clocks = R(0, 3) ? 1 : R(1, 9); c.coarse_light = R(0, 1);
    random_style(c, R);
    if (TEXTURE) { random_sun(c, R, ART, WIDTH, HEIGHT); random_tone(c, R, ART); }
    if (TEXTURE) c.textures = 1 << R(0, 2);
    ram->speed = {"", R(1, 60), R(0, 10), R(0, 2) ? R(1, 4) : R(5, 12)}; ram->chaos = R(0, 1);
    settle(c);
    for (int i = R(0, 5); i > 0; i--) tick();
    while (!m->ready_for_frame) tick();
    if (TEXTURE && f % 10 == 9) { art = sets[f / 10 % 2 ^ 1]; art->write(ram->at(ART)); restart(); }     // other textures
    while (!m->ready_for_frame) tick();
    Golden g(WIDTH, HEIGHT, LAYERS, art); g.memory = ram->at(0); g.settings(c);
    // a few big, many small, a long list in one place, or nothing at all
    const int style = f % 5, n = style == 0 ? R(0, 120) : style == 4 ? R(0, 1) : R(100, 900);
    const int hx = R(0, WIDTH * 16), hy = R(0, HEIGHT * 16);
    uint32_t at = LISTS + REC * R(0, 31);
    std::unique_ptr<Cooks> cooks;
    if (RECIPES && f % 4) cooks.reset(new Cooks(LISTS + (1 << 20), 1 << 20, ART, rng, R));
    const int share = R(0, 4);                                  // how many triangles have one, of 4
    uint64_t cooked = 0;
    for (int left = n; left > 0;) {
      const int count = std::min(left, R(1, 70));
      for (int i = 0; i < count; i++) {
        Tri t;
        const int cx = style == 2 ? hx + R(-300, 300) : R(-200, WIDTH * 16 + 200), cy = style == 2 ? hy + R(-300, 300) : R(-200, HEIGHT * 16 + 200);
        const int tu = R(0, 65535), tv = R(0, 65535), tr = 1 << R(0, 16);
        const int r = style == 0 ? 16000 : style == 1 ? 1200 : style == 2 ? 120 : 300;
        for (int k = 0; k < 3; k++) {
          t.x[k] = cx + R(-r, r); t.y[k] = cy + R(-r, r); t.z[k] = R(1, 65535);
          if (style == 3) { t.x[k] = t.x[k] / 1024 * 1024 + 8 * R(-1, 1); }      // along the squares' borders
          for (int q = 0; q < 3; q++) t.c[k][q] = R(0, 255);
          if (TEXTURE) { t.u[k] = std::min(65535, std::max(0, tu + R(-tr, tr))); t.v[k] = std::min(65535, std::max(0, tv + R(-tr, tr))); }
        }
        if (TEXTURE && f % 3) random_texture(t, R, ART);
        if (R(0, 4) && int64_t(t.x[1] - t.x[0]) * (t.y[2] - t.y[0]) - int64_t(t.y[1] - t.y[0]) * (t.x[2] - t.x[0]) < 0) {
          std::swap(t.x[1], t.x[2]); std::swap(t.y[1], t.y[2]); }
        if (cooks && R(1, 4) <= share) cooks->give(t, rng, R);
        put(at + REC * i, t); g.draw(t, c);
      }
      draw(at, count);
      at += REC * (count + R(0, 20)); left -= count;
    }
    check(finish(5000000), g, c, "frame " + std::to_string(f) + " (seed " + std::to_string(seed) + ")");
    cooked = g.n.cooked; all_cooked += cooked; steps += g.n.steps;
    triangles += g.n.triangles; copies += m->n_copies; 
    if (f % 3 == 0 && !cooks) { misses += m->n_misses; lookups += uint64_t(g.n.colors) * c.textures; } longest = std::max<uint64_t>(longest, n);
  }
  // about one in sixteen, unless the cache has stopped working
  if (TEXTURE && frames >= 50 && misses * 10 > lookups) die("too many textures were read from memory");
  printf("PASSED: %d frames, %llu triangles, %llu sorted copies", frames, (unsigned long long)triangles, (unsigned long long)copies);
  if (TEXTURE) printf(", %llu texture lookups (%llu from memory)", (unsigned long long)lookups, (unsigned long long)misses);
  if (RECIPES) printf(", %llu pixels from recipes with %llu steps", (unsigned long long)all_cooked, (unsigned long long)steps);
  printf("\n");
  return 0;
}

static int run_scale(const char* file, const std::string& dir, int levels) {
  const Scene scene(file, levels);
  const auto& [W, H, back, objs] = scene;
  if (W != WIDTH || H != HEIGHT) die("scene and machine sizes differ");
  // At 100 MHz: a Kria-like port to itself; a quarter of it; an eighth.
  static const Speed speeds[] = {{"ideal", 1, 0, 1}, {"board", 25, 5, 1}, {"1/4", 40, 5, 4}, {"1/8", 60, 5, 8}};
  static const Textures* art = TEXTURE ? new Textures(false) : nullptr;
  struct Row { const char* name; Config c; int shade; const std::vector<float>* ref; };
  std::vector<Row> rows;
  // clocks per color, and textures
  struct Work { int shade, textures; };
  const std::vector<Work> works = TEXTURE ? std::vector<Work>{{1, 1}, {1, 4}, {60, 4}} : std::vector<Work>{{1, 0}, {60, 0}};
  const auto ref_one = scene.reference(art, TEXTURE), ref_four = TEXTURE ? scene.reference(art, 4) : ref_one;
  for (auto [shade, textures] : works) for (int k = 0; k < 4; k++) {
    Config c; c.textures = textures; c.budget = k == 0 ? 0 : k == 1 ? 16 : 64; c.lod = k > 0 && k != 2; c.coarse = k >= 2; c.shade_clocks = shade;
    static const char* names[] = {"exact", "lod_1px", "coarse_4px", "both_4px"};
    rows.push_back({names[k], c, shade, textures == 4 ? &ref_four : &ref_one});
  }
  struct Result { bool ok; uint32_t clocks, sort, copies, triangles, misses; uint64_t beats; double err; };
  const size_t S = 4, total = rows.size() * S;
  auto* res = static_cast<Result*>(mmap(nullptr, sizeof(Result) * total, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANONYMOUS, -1, 0));
  if (res == MAP_FAILED) die("out of memory");
  const long cpus = std::max(1L, sysconf(_SC_NPROCESSORS_ONLN));
  long running = 0;
  fflush(stdout);
  for (size_t j = 0; j < total; j++, running++) {
    if (running == cpus) { wait(nullptr); running--; }
    const pid_t pid = fork();
    if (pid < 0) die("cannot start a process");
    if (pid) continue;
    const Row& r = rows[j / S]; Result& q = res[j];
    size_t count = 0;
    for (auto& o : objs) count += o.level[right_level(r.c, o)].size() / TRIANGLE;
    power_on((count + 16) * REC, speeds[j % S], art);
    settle(r.c);
    Golden g(W, H, LAYERS, art);
    // the lists are written beforehand; the clocks start with the first draw
    std::vector<std::pair<uint32_t, uint32_t>> draws;
    uint32_t at = LISTS;
    for (auto& o : objs) {
      const auto& l = o.level[ask_level(m, tick, r.c, o)];
      draws.push_back({at, uint32_t(l.size() / TRIANGLE)});
      for (size_t i = 0; i < l.size(); i += TRIANGLE, at += REC) { const Tri t = quantize(&l[i], 1); put(at, t); g.draw(t, r.c); }
    }
    while (!m->ready_for_frame) tick();
    for (auto& d : draws) draw(d.first, d.second);
    const auto px = check(finish(4000000000), g, r.c, r.name);
    const auto img = compose(px, back, W, 1);
    if (j % S == 0 && r.shade == 1) save(dir + "/" + r.name + (r.c.textures > 1 ? "_4_textures" : "") + ".ppm", img, W, H);
    q = {true, m->n_clocks, m->n_sort_clocks, m->n_copies, m->n_triangles, m->n_misses, ram->read_beats + ram->write_beats, picture_error(img, *r.ref)};
    fflush(stdout); _exit(0);
  }
  while (wait(nullptr) > 0) {}
  printf("%dx%d, %zu rocks\n", W, H, objs.size());
  printf("%-10s %5s %8s %9s %9s %7s %7s %8s", "setting", "color", "textures", "triangles", "copies", "MB", "tex MB", "error");
  for (auto& s : speeds) printf(" | %-8s %4s %4s", s.name, "", "sort");
  printf("\n");
  for (size_t i = 0; i < rows.size(); i++) {
    const Result* q = res + i * S; const Result* e = res + i / 4 * 4 * S;
    for (size_t s = 0; s < S; s++) if (!q[s].ok) die(std::string(rows[i].name) + " did not finish");
    printf("%-10s %5d %8d %9u %9u %7.2f %7.2f %7.2f%%", rows[i].name, rows[i].shade, rows[i].c.textures, q->triangles, q->copies,
           q->beats * 16 / 1e6, q->misses * 64 / 1e6, q->err);
    for (size_t s = 0; s < S; s++) printf(" | %8u %3.0f%% %3.0f%%", q[s].clocks, 100. * q[s].clocks / e[s].clocks, 100. * q[s].sort / q[s].clocks);
    printf("\n");
  }
  printf("PASSED: all %zu runs match the answer key, pixel for pixel\n", total);
  return 0;
}

int main(int argc, char** argv) {
  Verilated::commandArgs(argc, argv);
  Verilated::randReset(2);              // memories and registers start with random values
  const std::string mode = argc > 1 ? argv[1] : "random";
  if (mode == "scale" && argc == 5) return run_scale(argv[2], argv[3], atoi(argv[4]));
  if (mode == "random") return run_random(argc > 2 ? atoi(argv[2]) : 100, argc > 3 ? strtoul(argv[3], nullptr, 10) : 1);
  printf("usage: tiled random [frames] [seed] | tiled scale FILE OUTDIR LEVELS\n");
  return 2;
}
