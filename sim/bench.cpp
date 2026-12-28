// Test bench for the Verilog machine. Every frame goes through both the circuit
// and the answer key (golden.h), and every pixel and every count must match.
//   bench random [frames] [seed]   random triangles in every mode
//   bench scene FILE OUTDIR        the simulator page's rocks, with the work table
//   bench scale FILE OUTDIR LEVELS a bigger scene, exact, 1-pixel triangles, and at 4 pixels
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <random>
#include <string>
#include <sys/mman.h>
#include <sys/wait.h>
#include <unistd.h>
#include "Vsloppy_machine.h"
#include "scene.h"
#include "verilated.h"

static Vsloppy_machine* m;
static void tick() { m->clk = 0; m->eval(); m->clk = 1; m->eval(); m->clk = 0; m->eval(); }

static void settle(const Config& c) {
  m->budget = c.budget; m->use_lod = c.lod; m->use_coarse = c.coarse; m->use_soft = c.soft; m->use_coarse_light = 0; set_style(m->style, c);
  m->shade_clocks = c.shade_clocks; m->eval();
}
static void wait_ready() {
  for (int i = 0; !m->ready_for_frame; i++) { if (i > 4000000) die("machine never became ready"); tick(); }
}
static void send(const Tri& t) {
  uint64_t x = 0, y = 0, z = 0;
  for (int i = 0; i < 3; i++) {
    x |= uint64_t(uint16_t(t.x[i])) << (16 * i); y |= uint64_t(uint16_t(t.y[i])) << (16 * i);
    z |= uint64_t(uint16_t(t.z[i])) << (16 * i);
  }
  m->tri_x = x; m->tri_y = y; m->tri_z = z; m->tri_tex = uint64_t(t.opacity) << 40 | uint64_t(t.shadow | t.adds << 1 | t.own_part << 2) << 48; for (int i = 0; i < 3; i++) m->tri_light[i] = 0;
  uint32_t w[3] = {0, 0, 0};                    // {c, b, a}, each {r, g, b}
  for (int i = 0; i < 3; i++) for (int k = 0; k < 3; k++) {
    const int bit = 24 * i + 8 * (2 - k);
    w[bit / 32] |= uint32_t(t.c[i][k]) << (bit % 32);
  }
  for (int i = 0; i < 3; i++) m->tri_rgb[i] = w[i];
  m->tri_valid = 1; m->eval();
  for (int i = 0; !m->tri_ready; i++) { if (i > 4000000) die("machine stopped taking triangles"); tick(); }
  tick();
  m->tri_valid = 0;
}
static std::vector<Pixel> finish(int size) {
  std::vector<Pixel> out(size); std::vector<bool> seen(size);
  int got = 0;
  m->end_frame = 1; tick(); m->end_frame = 0; m->eval();
  for (int i = 0;; i++) {
    if (i > 20000000) die("frame never finished");
    for (int lane = 0; lane < PIPES; lane++) if (m->pix_valid >> lane & 1) {
      const int at = int(uint64_t(m->pix_addr) >> 20 * lane & 0xfffff);
      if (at >= size || seen[at]) die("a pixel came twice, or from outside the picture");
      const uint32_t c = uint32_t(uint64_t(m->pix_rgb) >> 24 * lane);
      out[at] = {uint8_t(c >> 16), uint8_t(c >> 8), uint8_t(c), uint16_t(m->pix_back >> 9 * lane & 511)}; seen[at] = true; got++;
    }
    const bool done = m->frame_done;
    tick();
    if (done) break;
  }
  if (got != size) die("picture is incomplete");
  return out;
}
static void check(const std::vector<Pixel>& a, const Golden& g, const Config& c, const std::string& name) {
  const auto b = g.finish();
  int bad = 0, first = -1;
  for (size_t i = 0; i < a.size(); i++) if (!(a[i] == b[i])) { if (first < 0) first = i; bad++; }
  auto show = [](const Pixel& p) { char s[48]; snprintf(s, sizeof s, "(%d %d %d, back %d)", p.r, p.g, p.b, p.back); return std::string(s); };
  if (bad) die(name + ": " + std::to_string(bad) + " wrong pixels, first at " + std::to_string(first % g.W) + "," +
               std::to_string(first / g.W) + ": circuit " + show(a[first]) + ", answer key " + show(b[first]));
  const uint32_t hw[7] = {m->n_triangles, m->n_tiles, m->n_ztests, m->n_colors, m->n_solid, m->n_layers, m->n_merged};
  const uint32_t sw[7] = {g.n.triangles, g.n.tiles, g.n.ztests, g.n.colors, g.n.solid, g.n.layers, g.n.merged};
  static const char* what[7] = {"triangles", "tiles", "depth tests", "colors", "solid writes", "layers", "merged layers"};
  for (int i = 0; i < 7; i++) if (hw[i] != sw[i])
    die(name + ": " + what[i] + " is " + std::to_string(hw[i]) + ", answer key says " + std::to_string(sw[i]));
  if (m->n_clocks * uint64_t(PIPES) < uint64_t(g.n.colors) * c.shade_clocks) die(name + ": colors took too few clocks");
}

static int run_random(int frames, unsigned seed) {
  Verilated::randSeed(int(seed));          // each seed starts from other junk
  std::mt19937 rng(seed);
  auto R = [&](int lo, int hi) { return lo + int(rng() % unsigned(hi - lo + 1)); };
  // two triangles sharing an edge must add up to exactly one whole pixel
  for (int i = 0; i < 2000000; i++) {
    const int64_t band = R(1, 1 << R(1, 23)), e = R(0, 1 << R(1, 24));
    if (golden_ramp(e, band) + golden_ramp(-e, band) != 256) die("soft edges don't add up");
  }
  // the triangle budget
  for (int i = 0; i < 20000; i++) {
    Config c; c.budget = R(0, 64); c.lod = R(0, 7) != 0;
    int e[3] = {R(0, 65535) >> R(0, 12), 0, 0}; e[1] = e[0] / R(1, 4); e[2] = e[1] / R(1, 4);
    const int scale = R(1, 65535) >> R(0, 8), dist = R(1, (1 << 20) - 1) >> R(0, 8);
    settle(c);
    m->obj_err0 = e[0]; m->obj_err1 = e[1]; m->obj_err2 = e[2]; m->obj_focal_scale = scale; m->obj_distance = dist; for (int t = 0; t < 4; t++) tick();
    if (m->obj_level != golden_level(c, e, scale, dist)) die("wrong level of detail");
  }
  Counts all; uint64_t shared = 0;
  for (int f = 0; f < frames; f++) {
    Config c;
    static const int budgets[] = {0, 4, 8, 15, 16, 17, 32, 47, 48, 64, 127};
    c.budget = budgets[R(0, 10)]; c.coarse = R(0, 1); c.soft = R(0, 1); c.shade_clocks = R(0, 3) ? 1 : R(1, 9);
    random_style(c, R); settle(c); wait_ready();
    Golden g(WIDTH, HEIGHT, LAYERS);
    std::vector<Tri> list;
    const int style = f % 6;
    auto shade = [&](Tri& t) { for (int i = 0; i < 3; i++) { t.z[i] = style == 1 ? 1000 + R(0, 2) : R(1, 65535);
                                                            for (int k = 0; k < 3; k++) t.c[i][k] = R(0, 255); }
                                 t.opacity = R(0, 2) ? 0 : R(1, 255); t.shadow = R(0, 1); t.adds = t.opacity && R(0, 2) == 0; t.own_part = t.opacity && R(0, 7) == 0; };
    if (style == 5) {
      // a jittered sheet of triangles: hard edges must cover every pixel exactly once. Glass has those even with soft edges on
      const int N = R(3, 9), pane = R(0, 1) ? R(1, 255) : 0; std::vector<int> px, py;
      for (int j = 0; j <= N; j++) for (int i = 0; i <= N; i++) {
        const bool rim = i == 0 || j == 0 || i == N || j == N;
        const int sx = WIDTH * 16 / N, sy = HEIGHT * 16 / N;
        px.push_back(i * sx + (rim ? (i == N ? 160 : i ? 0 : -160) : R(-sx / 4, sx / 4)));
        py.push_back(j * sy + (rim ? (j == N ? 160 : j ? 0 : -160) : R(-sy / 4, sy / 4)));
        if (!rim && R(0, 1)) { px.back() = px.back() / 16 * 16 + 8; py.back() = py.back() / 16 * 16 + 8; }  // on pixel centres
      }
      for (int j = 0; j < N; j++) for (int i = 0; i < N; i++) {
        const int a = j * (N + 1) + i, q[2][3] = {{a, a + 1, a + N + 2}, {a, a + N + 2, a + N + 1}};
        for (auto& v : q) { Tri t; shade(t); t.opacity = pane; for (int k = 0; k < 3; k++) { t.x[k] = px[v[k]]; t.y[k] = py[v[k]]; t.z[k] = 500; } list.push_back(t); }
      }
      c.soft = c.soft && pane; settle(c);
    } else for (int i = R(0, 150); i > 0; i--) {
      Tri t; shade(t);
      const int cx = R(-100, WIDTH * 16 + 100), cy = R(-100, HEIGHT * 16 + 100);
      const int r = style == 0 ? 60 : style == 1 ? 300 : style == 2 ? 1500 : style == 3 ? 16000 : 400;
      for (int k = 0; k < 3; k++) { t.x[k] = cx + R(-r, r); t.y[k] = cy + (style == 4 ? R(-6, 6) : R(-r, r)); }
      if (R(0, 3) == 0) for (int k = 0; k < 3; k++) { t.x[k] = t.x[k] / 16 * 16 + 8; t.y[k] = t.y[k] / 16 * 16 + 8; }
      // turn most of them to face the viewer
      if (R(0, 4) && int64_t(t.x[1] - t.x[0]) * (t.y[2] - t.y[0]) - int64_t(t.y[1] - t.y[0]) * (t.x[2] - t.x[0]) < 0) {
        std::swap(t.x[1], t.x[2]); std::swap(t.y[1], t.y[2]); }
      list.push_back(t);
    }
    for (auto& t : list) { for (int i = R(0, 9) ? 0 : R(1, 200); i > 0; i--) tick(); send(t); g.draw(t, c); }
    check(finish(WIDTH * HEIGHT), g, c, "frame " + std::to_string(f) + " (seed " + std::to_string(seed) + ")");
    if (style == 5) {
      if (g.n.ztests != uint32_t(WIDTH * HEIGHT)) die("shared edges leave gaps or overlaps");
      shared++;
    }
    all.triangles += g.n.triangles; all.solid += g.n.solid; all.layers += g.n.layers; all.merged += g.n.merged;
  }
  printf("PASSED: %d frames, %u triangles, %u solid writes, %u layers (%u merged), %llu gap-free sheets\n", frames,
         all.triangles, all.solid, all.layers, all.merged, (unsigned long long)shared);
  return 0;
}

static int run_scene(const char* file, const std::string& dir, bool scale, int levels) {
  const Scene scene(file, levels);
  const auto& [W, H, back, objs] = scene;
  const auto ref = scene.reference();
  if (W != WIDTH || H != HEIGHT) die("scene and machine sizes differ");
  save(dir + "/reference.ppm", ref, W, H);
  struct Row { const char* name; Config c; };
  std::vector<Row> rows = {{"exact", {}}};
  static const char* names[4][3] = {{"lod_1px", "lod_2px", "lod_4px"}, {"coarse_1px", "coarse_2px", "coarse_4px"},
                                    {"both_1px", "both_2px", "both_4px"}, {"soft_1px", "soft_2px", "soft_4px"}};
  for (int k = 0; k < 4; k++) for (int b = 0; b < 3; b++) {
    Config c; c.budget = 16 << b; c.lod = k == 0 || k == 2; c.coarse = k == 1 || k == 2; c.soft = k == 3;
    if (!scale || (k < 3 && b == 2) || (k == 0 && b == 0)) rows.push_back({names[k][b], c});
  }
  // Settings are independent, so each gets its own process and its own machine.
  struct Result { bool ok; Counts n; uint32_t clocks[2]; double work, err; };
  auto* res = static_cast<Result*>(mmap(nullptr, sizeof(Result) * rows.size(), PROT_READ | PROT_WRITE,
                                        MAP_SHARED | MAP_ANONYMOUS, -1, 0));
  if (res == MAP_FAILED) die("out of memory");
  auto measure = [&](Row r, Result& out) {
    for (int pass = 0; pass < 2; pass++) {
      r.c.shade_clocks = pass ? 60 : 1;
      settle(r.c); wait_ready();
      Golden g(W, H, LAYERS);
      for (auto& o : objs) {
        const int l = ask_level(m, tick, r.c, o);
        for (size_t i = 0; i < o.level[l].size(); i += TRIANGLE) { const Tri t = quantize(&o.level[l][i], 1); send(t); g.draw(t, r.c); }
      }
      const auto px = finish(W * H);
      check(px, g, r.c, r.name);
      out.clocks[pass] = m->n_clocks;
      if (pass) continue;
      const Counts& n = out.n = g.n;
      const auto img = compose(px, back, W, 1);
      out.err = picture_error(img, ref);
      save(dir + "/" + r.name + ".ppm", img, W, H);
      // the write-up's prices: 50 a triangle, 1 a pixel check, 60 a color, 2 a byte
      out.work = 50. * n.triangles + 64. * n.tiles + 60. * n.colors + 2. * (4. * n.ztests + 8. * n.solid + 32. * n.layers);
    }
    out.ok = true;
  };
  const long cpus = std::max(1L, sysconf(_SC_NPROCESSORS_ONLN));
  long running = 0;
  fflush(stdout);
  for (size_t i = rows.size(); i-- > 0; running++) {        // the slowest settings are last, so start with them
    if (running == cpus) { wait(nullptr); running--; }
    const pid_t pid = fork();
    if (pid < 0) die("cannot start a process");
    if (!pid) { measure(rows[i], res[i]); fflush(stdout); _exit(0); }
  }
  while (wait(nullptr) > 0) {}
  if (scale) {
    // clocks for the whole frame: drawing, then a clock per pixel to read it out
    printf("%dx%d, %zu rocks\n", W, H, objs.size());
    for (size_t i = 0; i < rows.size(); i++) {
      const Result &q = res[i], &e = res[0];
      if (!q.ok) die(std::string(rows[i].name) + " did not finish");
      const double fast = q.clocks[0] + double(W * H), slow = q.clocks[1] + double(W * H);
      printf("%-10s %8u triangles %8u tests %8u colors | work %4.0f%% | error %5.2f%% | %10.0f clocks %4.0f%% | 60-clock colors %10.0f %4.0f%%\n",
             rows[i].name, q.n.triangles, q.n.ztests, q.n.colors, 100 * q.work / e.work, q.err, fast,
             100 * fast / (e.clocks[0] + double(W * H)), slow, 100 * slow / (e.clocks[1] + double(W * H)));
    }
    printf("PASSED: all %zu settings match the answer key, pixel for pixel\n", rows.size());
    return 0;
  }
  printf("%-10s %9s %6s %8s %8s %8s %8s | %5s %6s | %9s %5s | %9s %5s\n", "", "", "", "depth", "", "", "merged", "", "",
         "1-clock", "", "60-clock", "");
  printf("%-10s %9s %6s %8s %8s %8s %8s | %5s %6s | %9s %5s | %9s %5s\n", "setting", "triangles", "tiles", "tests", "colors",
         "layers", "layers", "work", "error", "colors", "", "colors", "");
  for (size_t i = 0; i < rows.size(); i++) {
    const Result &q = res[i], &e = res[0];
    if (!q.ok) die(std::string(rows[i].name) + " did not finish");
    printf("%-10s %9u %6u %8u %8u %8u %8u | %4.0f%% %5.2f%% | %9u %4.0f%% | %9u %4.0f%%\n", rows[i].name, q.n.triangles, q.n.tiles,
           q.n.ztests, q.n.colors, q.n.layers, q.n.merged, 100 * q.work / e.work, q.err, q.clocks[0],
           100. * q.clocks[0] / e.clocks[0], q.clocks[1], 100. * q.clocks[1] / e.clocks[1]);
  }
  printf("PASSED: all %zu settings match the answer key, pixel for pixel\n", rows.size());
  return 0;
}

int main(int argc, char** argv) {
  Verilated::commandArgs(argc, argv);
  Verilated::randReset(2);              // memories and registers start with random values
  m = new Vsloppy_machine;
  m->reset = 1; m->shade_clocks = 1; m->tri_valid = 0; m->end_frame = 0;
  m->x_first = 0; m->x_last = WIDTH - 1; m->y_first = 0; m->y_last = HEIGHT - 1; m->pix_hold = 0;
  m->tex_ask_ready = 0; m->tex_rvalid = 0;
  for (int i = 0; i < 4; i++) tick();
  m->reset = 0; m->eval();
  const std::string mode = argc > 1 ? argv[1] : "random";
  if (mode == "scene" && argc == 4) return run_scene(argv[2], argv[3], false, 4);
  if (mode == "scale" && argc == 5) return run_scene(argv[2], argv[3], true, atoi(argv[4]));
  if (mode == "random") return run_random(argc > 2 ? atoi(argv[2]) : 300, argc > 3 ? strtoul(argv[3], nullptr, 10) : 1);
  printf("usage: bench random [frames] [seed] | bench scene FILE OUTDIR | bench scale FILE OUTDIR LEVELS\n");
  return 2;
}
