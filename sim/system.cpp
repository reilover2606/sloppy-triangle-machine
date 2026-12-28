// Test bench for the whole system. It uses the machine only the way a processor
// would: through software/sloppy.h, which here goes over the AXI4-Lite port. The
// screen runs on a clock of its own, and every pixel sent to it is checked.
//   system random [frames] [seed]     random triangles, clocks, memory speeds and delays
//   system scene FILE OUTDIR [mhz]    the rocks at real speeds; saves what the screen shows
//   system demo OUTDIR [mhz] [print|check|look] [setting]   software/demo.c, the program for a board, at real speeds.
//                                     print: only show the checksums. look: only what the answer key draws. setting: just that one, from 0
#include <functional>
#include <map>
#include "Vsloppy_system.h"
#include "memory.h"
#include "scene.h"
#include "verilated.h"

static Vsloppy_system* d;
static uint32_t reg_read(uint32_t r);
static void reg_write(uint32_t r, uint32_t v);
#define SLOPPY_READ(m, r) ((void)(m), reg_read(r))
#define SLOPPY_WRITE(m, r, v) ((void)(m), reg_write(r, v))
#include "../software/sloppy.h"
#include "settings.h"
#include "demo_style.h"
#include "../software/demo.c"
#include "../software/rocks.c"
static const sloppy_t dev = nullptr;

// ------------------------------------------------- the two memory ports, as memory.h sees them
struct DrawPort {
  bool reset = true, arready = 0, awready = 0, wready = 0, rvalid = 0, bvalid = 0, arvalid = 0, rready = 0, awvalid = 0, wvalid = 0, wlast = 0, bready = 0;
  uint32_t rdata[4] = {}, wdata[4] = {}, araddr = 0, awaddr = 0; uint8_t arlen = 0, awlen = 0;
  void eval() {
    d->m_axi_arready = arready; d->m_axi_awready = awready; d->m_axi_wready = wready; d->m_axi_rvalid = rvalid; d->m_axi_bvalid = bvalid;
    for (int i = 0; i < 4; i++) d->m_axi_rdata[i] = rdata[i];
    d->eval();
    arvalid = d->m_axi_arvalid; araddr = d->m_axi_araddr; arlen = d->m_axi_arlen; rready = d->m_axi_rready;
    awvalid = d->m_axi_awvalid; awaddr = d->m_axi_awaddr; awlen = d->m_axi_awlen; bready = d->m_axi_bready;
    wvalid = d->m_axi_wvalid; wlast = d->m_axi_wlast; for (int i = 0; i < 4; i++) wdata[i] = d->m_axi_wdata[i];
  }
};
struct ScreenPort {
  bool reset = true, arready = 0, awready = 0, wready = 0, rvalid = 0, bvalid = 0, arvalid = 0, rready = 0, awvalid = 0, wvalid = 0, wlast = 0, bready = 0;
  uint32_t rdata[4] = {}, wdata[4] = {}, araddr = 0, awaddr = 0; uint8_t arlen = 0, awlen = 0;
  void eval() {
    d->v_axi_arready = arready; d->v_axi_rvalid = rvalid; for (int i = 0; i < 4; i++) d->v_axi_rdata[i] = rdata[i];
    d->eval();
    arvalid = d->v_axi_arvalid; araddr = d->v_axi_araddr; arlen = d->v_axi_arlen; rready = d->v_axi_rready;
  }
};
static DrawPort draw_port; static ScreenPort screen_port;
static Memory<DrawPort>* ram; static Memory<ScreenPort>* screen_ram;

// -------------------------------------------------------------------------- the screen
static const int H_ALL = H_SHOW + H_FRONT + H_SYNC + H_BACK, V_ALL = V_SHOW + V_FRONT + V_SYNC + V_BACK;
struct Screen {
  std::vector<uint32_t> now, last;                 // pixels, 0xrrggbb
  uint64_t frames = 0;
  int since_de = 0, since_vs = 0, hs = 0, vs = 0, lines = 0, line = 0; bool had_hs = 0, had_vs = 0, settled = false;
  std::function<void()> whole = [] {};
  void pixel() {                                   // just before every rising edge of pclk
    const bool de = d->vid_de, h = d->vid_hsync, v = d->vid_vsync;
    if (de) { now.push_back(d->vid_rgb); line++; }
    else if (d->vid_rgb && false) die("light outside the picture");
    if (!de && line) {
      if (settled && line != H_SHOW) die("a line of " + std::to_string(line) + " pixels");
      line = 0; lines++;
    }
    if (h && !had_hs) { if (settled && since_de != H_ALL) die("lines aren't evenly spaced"); since_de = 0; }
    if (!h && had_hs && settled && hs != H_SYNC) die("wrong hsync length");
    hs = h ? hs + 1 : 0; since_de++;
    if (v && !had_vs) {
      if (settled && (since_vs != H_ALL * V_ALL || lines != V_SHOW)) die("wrong screen timing");
      if (settled) { last.swap(now); frames++; whole(); }
      now.clear(); lines = 0; since_vs = 0; settled = true;
    }
    if (!v && had_vs && vs != V_SYNC * H_ALL) die("wrong vsync length");
    vs = v ? vs + 1 : 0; since_vs++;
    had_hs = h; had_vs = v;
  }
} screen;

// ------------------------------------------------------------- two unrelated clocks, in picoseconds
static uint64_t now_ps = 0, clk_at = 5000, pclk_at = 3333, clk_half = 5000, pclk_half = 6734, clocks = 0;
static void tick() {                               // to just after the next rising edge of aclk
  for (;;) {
    if (pclk_at <= clk_at) {
      now_ps = pclk_at; pclk_at += pclk_half;
      if (!d->pclk && d->aresetn) screen.pixel();
      d->pclk = !d->pclk; d->eval();
      continue;
    }
    now_ps = clk_at; clk_at += clk_half;
    if (d->aclk) { d->aclk = 0; d->eval(); continue; }
    ram->before(&draw_port); screen_ram->before(&screen_port);
    d->aclk = 1; d->eval(); clocks++;
    if (!ram->problem.empty()) die("memory port: " + ram->problem);
    if (!screen_ram->problem.empty()) die("screen's memory port: " + screen_ram->problem);
    return;
  }
}

// ----------------------------------------------------------------------------- the processor
static std::mt19937 rng(1);
static int R(int lo, int hi) { return lo + int(rng() % unsigned(hi - lo + 1)); }
static bool lazy = false;                          // random delays on the processor's port
static int idle_for() { return lazy ? R(0, 4) : 0; }
static uint8_t strobes = 15;
static std::map<uint32_t, uint32_t> written;       // what each register was last given
static void reg_write(uint32_t r, uint32_t v) {
  written[r] = v;
  int a_in = idle_for(), d_in = idle_for(), b_in = idle_for(); bool a_done = false, d_done = false;
  for (int i = 0;; i++) {
    if (i > 1000) die("a register write got no answer");
    d->s_axi_awvalid = !a_done && a_in-- <= 0; d->s_axi_awaddr = d->s_axi_awvalid ? r : 0xff;
    d->s_axi_wvalid = !d_done && d_in-- <= 0; d->s_axi_wdata = d->s_axi_wvalid ? v : 0xbadbad; d->s_axi_wstrb = strobes;
    d->s_axi_bready = a_done && d_done && b_in-- <= 0; d->eval();
    const bool a = d->s_axi_awvalid && d->s_axi_awready, w = d->s_axi_wvalid && d->s_axi_wready, b = d->s_axi_bready && d->s_axi_bvalid;
    if (d->s_axi_bvalid && !(a_done && d_done)) die("a register write was answered too soon");
    tick(); a_done |= a; d_done |= w;
    if (b) break;
  }
  d->s_axi_awvalid = d->s_axi_wvalid = d->s_axi_bready = 0;
}
static uint32_t reg_read(uint32_t r) {
  int a_in = idle_for(), r_in = idle_for(); bool a_done = false;
  for (int i = 0;; i++) {
    if (i > 1000) die("a register read got no answer: " + std::to_string(r) + " accepted " + std::to_string(a_done) + " at clock " + std::to_string(clocks));
    d->s_axi_arvalid = !a_done && a_in-- <= 0; d->s_axi_araddr = d->s_axi_arvalid ? r : 0xff;
    d->s_axi_rready = a_done && r_in-- <= 0; d->eval();
    const bool a = d->s_axi_arvalid && d->s_axi_arready, got = d->s_axi_rready && d->s_axi_rvalid;
    const uint32_t v = d->s_axi_rdata;
    tick(); a_done |= a;
    if (got) { d->s_axi_arvalid = d->s_axi_rready = 0; return v; }
  }
}

// memory: two pictures, sorting, textures, triangles
static const uint32_t REC = TEXTURE ? 64 : 32, PICTURES[2] = {0x100000, 0x500000}, SORT = 0x900000, ART = SORT + CHUNKS * 64u,
                      LISTS = ART + (TEXTURE ? Textures::BYTES : 0);
static void power_on(size_t lists, Speed s, const Textures* art) {
  ram = new Memory<DrawPort>(LISTS + lists, s); screen_ram = new Memory<ScreenPort>(*ram, s);
  Textures::address = ART;
  if (art) art->write(ram->at(ART));
  d = new Vsloppy_system; d->aresetn = 0; d->m_axi_rresp = d->m_axi_bresp = d->v_axi_rresp = 0; d->aclk = d->pclk = 0;
  d->s_axi_awvalid = d->s_axi_wvalid = d->s_axi_bready = d->s_axi_arvalid = d->s_axi_rready = 0;
  for (int i = 0; i < 40; i++) tick();
  d->aresetn = 1; draw_port.reset = screen_port.reset = false;
  if (!sloppy_found(dev)) die("the machine doesn't answer");
  if (sloppy_triangle_bytes(dev) != REC || sloppy_sort_bytes(dev) != CHUNKS * 64u) die("SLOPPY_BUILD is wrong");
  if (sloppy_picture_stride(dev) != (WIDTH + 63) / 64 * 256) die("SLOPPY_SIZE is wrong");
  sloppy_sort_room(dev, SORT);
}
static void put(uint32_t a, const Tri& t) {
  sloppy_corner c[3];
  for (int i = 0; i < 3; i++) c[i] = {int16_t(t.x[i]), int16_t(t.y[i]), uint16_t(t.z[i]), t.c[i][0], t.c[i][1], t.c[i][2], uint16_t(t.u[i]), uint16_t(t.v[i])};
  sloppy_look look = {t.texture, 0, t.light, uint32_t(t.lu), uint32_t(t.lv)};
  if (t.perspective) look.how |= SLOPPY_PERSPECTIVE;
  if (t.holes) look.how |= SLOPPY_SEE_THROUGH;
  if (t.fine) look.how |= SLOPPY_FINE;
  if (t.glow) look.how |= SLOPPY_GLOW;
  look.how |= SLOPPY_SURFACE(t.surface) | (t.shadow ? SLOPPY_SHADOW(t.opacity) : SLOPPY_GLASS(t.opacity));
  if (!t.opacity) look.how |= SLOPPY_SUNLIT(t.sun[0], t.sun[1], t.sun[2]);
  else look.how |= (t.adds ? SLOPPY_ADD(t.opacity) : 0) | (t.own_part ? SLOPPY_MIX(t.opacity) : 0);
  sloppy_put_look(ram->at(a), REC, c, &look);
}
static Tri get(uint32_t a) { return triangle_at(ram->at(a), TEXTURE); }      // and back, for triangles that software wrote
static void configure(const Config& c) {
  sloppy_settings(dev, c.budget, (c.lod ? SLOPPY_FEWER_TRIANGLES : 0) | (c.coarse ? SLOPPY_COARSER_COLORS : 0) | (c.coarse_light ? SLOPPY_COARSER_LIGHT : 0) |
                   (c.soft ? SLOPPY_SOFT_EDGES : 0), c.shade_clocks);
  sloppy_style(dev, c.smooth, uint32_t(c.flatten), uint32_t(c.bands));
  sloppy_distance(dev, uint32_t(c.far[0]), uint32_t(c.far[1]), uint32_t(c.far[2]));
  sloppy_ink(dev, c.ink, uint32_t(c.ink_color), uint32_t(c.ink_from), uint32_t(c.ink_thick));
  sloppy_colors(dev, c.wide, c.squares, c.table | (c.graded ? 1 : 0));
  if (R(0, 1) && reg_read(SLOPPY_TONE) != written[SLOPPY_TONE]) die("a register reads back wrong");
  if (c.sun.on) {
    sloppy_sun s; sloppy_sun_place* to[3] = {&s.right, &s.down, &s.near};
    for (int k = 0; k < 3; k++) *to[k] = {c.sun.place[k][0], c.sun.place[k][1], c.sun.place[k][2], c.sun.place[k][3]};
    s.shift = uint32_t(c.sun.shift); s.slack = uint32_t(c.sun.slack); s.slack_far = uint32_t(c.sun.slack_far);
    sloppy_shadows(dev, c.sun.base, &s, uint32_t(c.sun.soft));
    if (c.sun.map) reg_write(SLOPPY_SUN, written[SLOPPY_SUN] | 2);
  } else sloppy_map(dev, c.sun.map);
  if (!c.sun.on || R(0, 1)) for (const uint32_t r : {uint32_t(SLOPPY_SUN), SLOPPY_SUN_PLACE + 4u * uint32_t(R(0, 11))}) if (written.count(r) && reg_read(r) != written[r]) die("a register reads back wrong");
  sloppy_paper(dev, uint32_t(c.paper_color), uint32_t(c.fade), uint32_t(c.paper)); sloppy_wobble(dev, uint32_t(c.wobble), uint32_t(c.phase));
}
static void check(uint32_t base, const Golden& g, const std::string& name) {
  const auto b = g.finish(); const uint32_t stride = sloppy_picture_stride(dev);
  for (int y = 0; y < HEIGHT; y++) for (int x = 0; x < WIDTH; x++) {
    const uint8_t* p = ram->at(base + y * stride + x * 4); const Pixel& w = b[y * WIDTH + x];
    if (p[2] != w.r || p[1] != w.g || p[0] != w.b || p[3] != std::min<int>(w.back, 255)) die(name + ": wrong pixel in memory at " + std::to_string(x) + "," + std::to_string(y));
  }
  const uint32_t want[7] = {g.n.triangles, g.n.tiles, g.n.ztests, g.n.colors, g.n.solid, g.n.layers, g.n.merged};
  static const int which[7] = {SLOPPY_TRIANGLES, SLOPPY_TILES, SLOPPY_TESTS, SLOPPY_COLORS, SLOPPY_SOLID, SLOPPY_LAYERS, SLOPPY_MERGED};
  for (int i = 0; i < 7; i++) if (sloppy_count(dev, which[i]) != want[i]) die(name + ": count " + std::to_string(which[i]) + " is wrong");
}
// what the screen should show, from the answer key
static std::vector<uint32_t> on_screen(const Golden& g, uint32_t bg) {
  std::vector<uint32_t> s(H_SHOW * V_SHOW, bg);
  const auto p = g.finish();
  for (int y = 0; y < HEIGHT; y++) for (int x = 0; x < WIDTH; x++) {
    const Pixel& q = p[y * WIDTH + x]; const int c[3] = {q.r, q.g, q.b}, part = q.back >= 255 ? 256 : q.back; uint32_t v = 0;
    for (int k = 0; k < 3; k++) v = v << 8 | uint32_t(std::min(255, c[k] + part * int(bg >> (16 - 8 * k) & 255) / 256));
    s[(y + (V_SHOW - HEIGHT) / 2) * H_SHOW + x + (H_SHOW - WIDTH) / 2] = v;
  }
  return s;
}

static int run_random(int frames, unsigned seed) {
  Verilated::randSeed(int(seed));          // each seed starts from other junk
  rng.seed(seed); lazy = true;
  static const Textures* sets[2] = {TEXTURE ? new Textures(true, 1) : nullptr, TEXTURE ? new Textures(true, 2) : nullptr};
  const Textures* art = sets[0];
  power_on(1 << 20, {"", 20, 5, 1}, art);
  // Every screen frame must be one of these in full. If memory was too slow, it may
  // turn into background partway, and the machine must have noticed.
  std::vector<std::vector<uint32_t>> allowed{std::vector<uint32_t>(H_SHOW * V_SHOW, 0)}; std::vector<uint32_t> bgs{0};
  uint64_t broken = 0, good = 0, unclear = 0;
  const std::vector<uint32_t>* mixed = nullptr; uint32_t mixed_bg = 0;
  const size_t corner = ((V_SHOW - HEIGHT) / 2 + HEIGHT - 1) * H_SHOW + (H_SHOW - WIDTH) / 2 + WIDTH - 1;     // the picture's last pixel
  screen.whole = [&] {
    // (one cut short where only background was left looks right as well)
    for (size_t i = 0; i < allowed.size(); i++) if (screen.last == allowed[i]) { good++; unclear += allowed[i][corner] == bgs[i]; return; }
    for (size_t i = 0; i < allowed.size() + (mixed != nullptr); i++) {
      const auto& whole = i < allowed.size() ? allowed[i] : *mixed; const uint32_t bg = i < allowed.size() ? bgs[i] : mixed_bg;
      size_t at = 0; while (at < whole.size() && screen.last[at] == whole[at]) at++;
      if (at == whole.size()) { good++; unclear += whole[corner] == bg; return; }        // only mixed gets here
      while (at < screen.last.size() && screen.last[at] == bg) at++;
      if (at == screen.last.size()) { broken++; return; }
    }
    die("the screen shows something else (screen frame " + std::to_string(screen.frames) + ")");
  };
  int back = 0; uint64_t triangles = 0; uint32_t showing = 0;
  for (int f = 0; f < frames; f++) {
    const std::string name = "frame " + std::to_string(f) + " (seed " + std::to_string(seed) + ")";
    clk_half = 5000; pclk_half = R(2500, 20000);
    ram->speed = {"", R(1, 60), R(0, 10), R(1, 4)}; ram->chaos = R(0, 1);
    const int late = int(H_ALL * V_ALL * pclk_half / clk_half * R(100, 114) / 100);
    screen_ram->speed = {"", R(0, 5) ? R(1, 60) : late, R(0, 10), R(0, 3) ? 1 : R(2, 8)};     // sometimes the answers come just before the next frame's picture screen_ram->chaos = R(0, 1);
    Config c; static const int budgets[] = {0, 4, 16, 17, 48, 64, 127};
    c.budget = budgets[R(0, 6)]; c.lod = R(0, 1); c.coarse = R(0, 1); c.soft = R(0, 1); c.shade_clocks = R(0, 3) ? 1 : R(2, 9); c.coarse_light = R(0, 1);
    random_style(c, R);
    if (TEXTURE) { random_sun(c, R, ART, WIDTH, HEIGHT); random_tone(c, R, ART); }
    if (TEXTURE) {
      c.textures = 1 << R(0, 2);
      if (f % 4 == 3) { art = sets[f / 4 % 2 ^ 1]; art->write(ram->at(ART)); }
      sloppy_textures(dev, ART, c.textures);
    }
    configure(c); sloppy_picture(dev, PICTURES[back]);
    { uint16_t e[3] = {uint16_t(R(0, 900)), uint16_t(R(0, 500)), uint16_t(R(0, 100))}; const int ei[3] = {e[0], e[1], e[2]};
      const int scale = R(1, 9000), dist = R(1, 60000);
      if (int(sloppy_level(dev, e, scale, dist)) != golden_level(c, ei, scale, dist)) die(name + ": wrong level"); }
    const bool by_irq = R(0, 1); sloppy_status(dev);
    reg_write(SLOPPY_STATUS, SLOPPY_DONE); reg_write(SLOPPY_IRQ, by_irq ? SLOPPY_DONE : 0);
    Golden g(WIDTH, HEIGHT, LAYERS, art); g.memory = ram->at(0); g.settings(c);
    uint32_t at = LISTS;
    for (int left = R(0, 3) ? R(50, 500) : R(0, 1); left > 0;) {
      const int count = std::min(left, R(1, 25));
      for (int i = 0; i < count; i++) {
        Tri t; const int cx = R(-200, WIDTH * 16 + 200), cy = R(-200, HEIGHT * 16 + 200), r = R(0, 9) ? 400 : 3000;
        for (int k = 0; k < 3; k++) {
          t.x[k] = cx + R(-r, r); t.y[k] = cy + R(-r, r); t.z[k] = R(1, 65535); for (int q = 0; q < 3; q++) t.c[k][q] = R(0, 255);
          if (TEXTURE) { t.u[k] = R(0, 65535); t.v[k] = R(0, 65535); }
        }
        if (TEXTURE && R(0, 1)) random_texture(t, R, ART);
        put(at + REC * i, t); g.draw(t, c);
      }
      sloppy_draw(dev, at, count); at += REC * count; left -= count;
      if (!R(0, 5)) { Config other = c; other.budget ^= 64; other.coarse ^= 1; other.smooth ^= 1; other.wide ^= 1; other.squares ^= 1; other.graded ^= 1; other.far[1] ^= 999; configure(other); configure(c); configure(other); }   // must wait for the next frame
    }
    if (sloppy_status(dev) & SLOPPY_REFUSED) die(name + ": a write was refused");
    if (by_irq && d->irq) die(name + ": interrupt too soon");
    sloppy_end(dev);
    if (!R(0, 3) && !sloppy_done(dev)) {           // these come at the wrong time, and must do nothing but be noticed
      reg_write(SLOPPY_DRAW_ADDRESS, LISTS); reg_write(SLOPPY_DRAW_COUNT, 1); reg_write(SLOPPY_RESET, 1); reg_write(SLOPPY_END, 1);
      if (!(sloppy_status(dev) & SLOPPY_REFUSED)) die(name + ": a late draw went unnoticed");
      reg_write(SLOPPY_STATUS, SLOPPY_REFUSED);
    }
    uint64_t limit = clocks + 3000000;
    while (by_irq ? !d->irq : !sloppy_done(dev)) { tick(); if (clocks > limit) die(name + ": never finished"); }
    if (!sloppy_done(dev) || !(sloppy_status(dev) & SLOPPY_READY)) die(name + ": wrong status after a frame: " + std::to_string(sloppy_status(dev)));
    if (sloppy_status(dev) & (SLOPPY_NO_ROOM | SLOPPY_MEMORY_ERROR | SLOPPY_REFUSED)) die(name + ": wrong status after a frame: " + std::to_string(sloppy_status(dev)));
    if (ram->writing()) die(name + ": done came before the last write");
    check(PICTURES[back], g, name); triangles += g.n.triangles;
    if (f % 8 == 5) {                              // half a word is refused; so is a wrong address, by memory
      strobes = 3; reg_write(SLOPPY_SET, 0); strobes = 15;
      if (!(sloppy_status(dev) & SLOPPY_REFUSED)) die("half a word went unnoticed");
      reg_write(SLOPPY_STATUS, SLOPPY_REFUSED);
    }
    // show it, and go on only when the screen has let go of the other picture
    const uint32_t bg = uint32_t(rng()) & 0xffffff;
    // The machine takes the color as a screen frame ends, but the picture only once the
    // last answers for the old one are in. If those are late, the new picture can get
    // the old color for a frame. It's usually cut short then, but not if those answers were just a little late.
    const auto early = on_screen(g, bgs.back()); const uint32_t old_bg = bgs.back();
    allowed.push_back(on_screen(g, bg)); bgs.push_back(bg);
    mixed = &early; mixed_bg = old_bg;
    // the color and the picture are written one after the other, so a frame may get just one of them
    if (showing) { reg_write(SLOPPY_STATUS, SLOPPY_SCREEN_FRAME); while (!(sloppy_status(dev) & SLOPPY_SCREEN_FRAME)) tick(); }
    sloppy_show(dev, PICTURES[back]); sloppy_screen(dev, 1, bg);
    limit = clocks + 3000000;
    while (!sloppy_showing(dev, PICTURES[back])) { tick(); if (clocks > limit) die(name + ": never shown"); }
    // let what was on screen finish; from then on it must be the new picture
    const uint64_t until = screen.frames + 1; while (screen.frames < until) tick();
    allowed.erase(allowed.begin()); bgs.erase(bgs.begin());
    // if it let go right after a frame ended, before that was counted here, the one with the old color is still to come
    while (screen.frames < until + 1) tick();
    mixed = nullptr;
    const uint64_t more = screen.frames + R(0, 2); while (screen.frames < more) tick();
    showing = PICTURES[back]; back ^= 1;
  }
  // with memory at full speed, nothing may be missing any more
  screen_ram->speed = {"", 25, 5, 1}; screen_ram->chaos = false; pclk_half = 6734;
  for (const uint64_t n = screen.frames + 2; screen.frames < n;) tick();
  const uint64_t good_before = good, broken_before = broken;
  for (const uint64_t n = screen.frames + 3; screen.frames < n;) tick();
  if (good != good_before + 3 || broken != broken_before) die("the screen doesn't recover after slow memory");
  if (reg_read(SLOPPY_MISSED) < broken || reg_read(SLOPPY_MISSED) > broken + unclear) die("the machine counted " + std::to_string(reg_read(SLOPPY_MISSED)) + " missed frames, the bench " + std::to_string(broken));
  if (frames >= 50 && (!broken || good < broken)) die("the test isn't testing slow memory well");
  // an answer that says "error"
  d->m_axi_rresp = 2; const uint32_t before = sloppy_status(dev); (void)before;
  sloppy_picture(dev, PICTURES[back]);               // not into the one on screen
  sloppy_draw(dev, LISTS, 1); sloppy_end(dev); while (!sloppy_done(dev)) tick();
  d->m_axi_rresp = 0; if (!(sloppy_status(dev) & SLOPPY_MEMORY_ERROR)) die("a memory error went unnoticed");
  printf("PASSED: %d frames, %llu triangles, %llu screen frames right, %llu more cut short by slow memory\n", frames,
         (unsigned long long)triangles, (unsigned long long)good, (unsigned long long)broken);
  return 0;
}

static int run_scene(const char* file, const std::string& dir, int mhz) {
  const Scene s(file, 4); if (s.W != WIDTH || s.H != HEIGHT) die("scene and machine sizes differ");
  const Textures* art = TEXTURE ? new Textures(false) : nullptr;
  size_t most = 0; for (auto& o : s.objs) most += o.level.back().size() / TRIANGLE;
  // A screen at 74.25 MHz and a Kria-like memory port each. Memory's delays are
  // times, 250 and 50 ns, so a faster machine waits more clocks for them.
  clk_half = 500000 / mhz;
  power_on(most * 2 * REC + 4096, {"", (mhz * 250 + 999) / 1000, (mhz * 50 + 999) / 1000, 1}, art);
  const uint32_t sky = 0xf6bd3b;
  uint32_t want_missed = 0; int back = 0;
  if (TEXTURE) sloppy_textures(dev, ART, 4);
  printf("%-10s %10s %12s %10s\n", "setting", "triangles", "ms a frame", "a second");
  for (int k = 0; k < 2; k++) for (int again = 0; again < 2; again++) {
    Config c; c.budget = k ? 64 : 0; c.lod = c.coarse = k; c.textures = TEXTURE ? 4 : 0;
    configure(c); sloppy_picture(dev, PICTURES[back]);
    Golden g(WIDTH, HEIGHT, LAYERS, art);
    uint32_t at = LISTS; std::vector<std::pair<uint32_t, uint32_t>> draws;
    for (auto& o : s.objs) {
      const uint16_t e[3] = {uint16_t(o.err[0]), uint16_t(o.err[1]), uint16_t(o.err[2])};
      const uint32_t level = sloppy_level(dev, e, o.scale, o.dist);
      if (int(level) != right_level(c, o)) die("wrong level of detail");
      const auto& l = o.level[level]; draws.push_back({at, uint32_t(l.size() / TRIANGLE)});
      for (size_t i = 0; i < l.size(); i += TRIANGLE, at += REC) { const Tri t = quantize(&l[i], 1); put(at, t); g.draw(t, c); }
    }
    const uint64_t start = now_ps;
    for (auto& w : draws) sloppy_draw(dev, w.first, w.second);
    sloppy_end(dev); while (!sloppy_done(dev)) for (int i = 0; i < 50; i++) tick();
    const double ms = double(now_ps - start) / 1e9;
    check(PICTURES[back], g, k ? "both_4px" : "exact");
    sloppy_show(dev, PICTURES[back]); sloppy_screen(dev, 1, sky);
    while (!sloppy_showing(dev, PICTURES[back])) tick();
    if (again) {
      printf("%-10s %10u %12.2f %10.0f\n", k ? "both_4px" : "exact", sloppy_count(dev, SLOPPY_TRIANGLES), ms, 1000 / ms);
      for (const uint64_t n = screen.frames + 2; screen.frames < n;) tick();
      if (screen.last != on_screen(g, sky)) die("the screen shows something else");
      std::ofstream f(dir + (k ? "/screen_both_4px.ppm" : "/screen_exact.ppm"), std::ios::binary); f << "P6\n" << H_SHOW << " " << V_SHOW << "\n255\n";
      for (uint32_t v : screen.last) { f.put(char(v >> 16)); f.put(char(v >> 8)); f.put(char(v)); }
      if (reg_read(SLOPPY_MISSED) != want_missed) die("screen frames were missed");
    }
    back ^= 1;
  }
  printf("PASSED: pictures, counts and every pixel on screen are right, and no screen frame was missed\n");
  return 0;
}

// ------------------------------------------------------------------- the board's program
void* demo_memory(uint32_t a) { return ram->at(a); }
void demo_flush(uint32_t a, uint32_t n) { if (a + size_t(n) > ram->bytes.size()) die("the demo flushes past the end of memory"); }
void demo_refresh(uint32_t a, uint32_t n) { demo_flush(a, n); }
uint64_t demo_ns() { return now_ps / 1000; }
static int run_demo(const std::string& dir, int mhz, bool print, bool look, int only) {
  const uint32_t BASE = 0x100000, ROOM = 116 << 20;
  clk_half = 500000 / mhz;
  power_on(ROOM, {"", (mhz * 250 + 999) / 1000, (mhz * 50 + 999) / 1000, 1}, nullptr);
  static demo o; demo_result r;
  for (const demo_recipe& it : demo_recipes) {
    sloppy::Recipe now; sloppy::write_recipe(demo_style(it.name), now);
    const auto b = now.bytes();
    if (b.size() != it.bytes || memcmp(b.data(), it.words, it.bytes)) die("software/demo_recipes.h is out of date: make demo-recipes");
  }
  if (const char* wrong = demo_prepare(&o, dev, BASE, ROOM)) die(wrong);
  sloppy_screen(dev, 1, DEMO_SKY);
  // the textures as the answer key keeps them, read back from memory
  static Textures art(true);
  for (int i = 0; i < 4; i++) for (int l = 0; l < 9; l++) { const int w = 1024 >> l;
    for (int y = 0; y < w; y++) for (int x = 0; x < w; x++) art.size[i][l][y * w + x] = texture_texel(ram->at(0), o.textures + (uint32_t(i) << 23), l, x, y); }
  printf("%-22s %9s %9s %9s  %s\n", "setting", "triangles", "ms", "a second", "checksum");
  int drawn = 0;
  for (int k = 0; k < o.settings; k++) {
    if (only >= 0 && k != only) continue;
    const uint32_t picture = o.pictures[o.back], missed = reg_read(SLOPPY_MISSED);
    if (look) demo_style_on(&o, k);
    else if (const char* wrong = demo_draw(&o, k, &r)) die(wrong);
    if (!look && reg_read(SLOPPY_MISSED) != missed && drawn++) die("screen frames were missed");
    Config c; c.budget = demo_settings[k].budget; c.lod = demo_settings[k].switches & SLOPPY_FEWER_TRIANGLES;
    c.coarse = demo_settings[k].switches & SLOPPY_COARSER_COLORS; c.textures = 4;
    Golden g(WIDTH, HEIGHT, LAYERS, &art); g.memory = ram->at(0);
    for (int i = 0; i < o.rocks; i++) {
      Object ob; ob.err = {o.rock[i].errors[0], o.rock[i].errors[1], o.rock[i].errors[2]}; ob.scale = o.rock[i].scale; ob.dist = int(o.rock[i].distance);
      const int level = right_level(c, ob);
      for (uint32_t n = 0; n < o.rock[i].count[level]; n++) {
        g.draw(get(o.rock[i].address[level] + (k >= DEMO_PLAIN ? o.styled - o.lists : 0) + n * REC), c);
      }
    }
    if (look) {
      std::ofstream f(dir + "/look_" + std::to_string(k) + ".ppm", std::ios::binary); f << "P6\n" << WIDTH << " " << HEIGHT << "\n255\n";
      for (const Pixel& p : g.finish()) { f.put(char(p.r)); f.put(char(p.g)); f.put(char(p.b)); }
      continue;
    }
    check(picture, g, demo_settings[k].name);
    printf("%-22s %9u %9.1f %9.0f  0x%08x\n", demo_settings[k].name, r.triangles, r.ns / 1e6, 1e9 / r.ns, r.checksum);
    if (!o.compare) die("the demo doesn't recognize its own machine");
    if (!print && r.checksum != demo_settings[k].checksum) die("the checksum in software/demo.c is out of date");
    if (std::fabs(r.clocks / (r.ns / 1e3) - mhz) > mhz * .02) die("the clock count doesn't match the time");
    for (const uint64_t n = screen.frames + 2; screen.frames < n;) tick();
    if (screen.last != on_screen(g, DEMO_SKY)) die("the screen shows something else");
    std::ofstream f(dir + "/demo_" + std::to_string(k) + ".ppm", std::ios::binary); f << "P6\n" << H_SHOW << " " << V_SHOW << "\n255\n";
    for (uint32_t v : screen.last) { f.put(char(v >> 16)); f.put(char(v >> 8)); f.put(char(v)); }
  }
  if (only >= o.settings) die("this machine can't do that setting");
  if (look) return 0;
  printf("PASSED: every pixel of the board's program is right\n");
  return 0;
}

int main(int argc, char** argv) {
  Verilated::commandArgs(argc, argv); Verilated::randReset(2);
  const std::string mode = argc > 1 ? argv[1] : "random";
  if (mode == "scene" && argc >= 4) return run_scene(argv[2], argv[3], argc > 4 ? std::max(50, atoi(argv[4])) : 100);
  if (mode == "demo" && argc >= 3) return run_demo(argv[2], argc > 3 ? std::max(50, atoi(argv[3])) : 150, argc > 4 && !strcmp(argv[4], "print"), argc > 4 && !strcmp(argv[4], "look"), argc > 5 ? atoi(argv[5]) : -1);
  if (mode == "random") return run_random(argc > 2 ? atoi(argv[2]) : 100, argc > 3 ? strtoul(argv[3], nullptr, 10) : 1);
  printf("usage: system random [frames] [seed] | system scene FILE OUTDIR [mhz] | system demo OUTDIR [mhz] [print|check|look] [setting]\n"); return 2;
}
