// The new machine, as a model in whole numbers. It looks at squares of pixels, not at pixels.
//
// The old one visits every pixel that a triangle covers, one after the other, and sloppiness only saved it work inside a visit. Here a visit settles a whole
// square of 2x2 pixels, and a corrector goes back for those that it would get wrong. How many it may leave wrong is the budget.
//
//   guess   One pixel speaks for its square: is the triangle there, is it in front, what color is it. The corrector knows which squares have an edge or something
//           else crossing them, because the triangle's edges say so, and not the finished picture: a thin rail that falls between those pixels isn't in there.
//   mask    A visit works out all four depths and compares them with the four that are there, which takes adders and no multipliers. So shapes are always
//           right after one visit, and the corrector is only for colors.
//
// Colors: the other pixels of a square take the first one's, unless their texels look different. The four texels around are read together anyway, to blend them. With
// a budget of 0 all are corrected, and then the picture is the same as the old machine's exact one, bit by bit.
#pragma once
#include <algorithm>
#include <cstdint>
#include <cstring>
#include <memory>
#include <vector>
#include "../old/settings.h"

struct Dial {
  bool mask = true;
  int side = 2;              // of a square: 2, or 4 or 8 to see what that would do
  int edges = 0;             // guess: a square may have so many pixels wrong before it's corrected
  bool four = true;          // see-through pixels of a square are sorted in all at once. false: one by one
  bool look = true;          // blocks of 8x8 that are hidden altogether get no visits. false: they do
  // Three things that make the circuit smaller, see README.md. The circuit does all three
  bool late = false;         // a visit doesn't know yet what's hidden: that's decided when it writes. So hidden pixels are corrected too
  bool corner = false;       // a block is judged by the triangle's nearest corner, and not by how near it gets in that block
  bool slopes = false;       // pixels that share a color get their depth from the first one's, by how the triangle slopes, and not by dividing
  bool places = false;       // where the others of a square are on the texture goes by the first one's place and how the triangle slopes, and not by dividing for each. And only
                             // four texels are at hand: the first one's, and those next to it on one side, above or below, and between. A pixel that's on none of them is corrected
  bool own = false;          // each pixel takes its own texel with the first one's light, if it's at hand. Only the others are visited again. false: those whose texel is too different are
  bool blend = false;        // textures are blended between the four texels around a place, and don't show their texels as squares. All pixels of a square blend the first one's four, each
                             // at its own place. One that's outside of those blends them as if it were at the edge, and is corrected if they differ too much for how far outside it is
  bool same = false;         // not in the circuit: and then they all take the first one's color, and are judged by how far theirs would be off
  int colors = 0;            // colors may be so far off, of 255. 0: always corrected, 256: never. Of things marked SLOPPY_FINE, such as writing, only texels that are the same are shared
  int wobbly = 0;            // corners may be off too: see snapped. 1: by half a pixel, 2: by one, 3: by 2, and so on to 7
};
// Sloppy triangles: each corner goes to the nearest place where both x and y are multiples of 2^wobbly pixels, so it moves by up to half of that each way. Corners
// that were at the same place still are, so things that share them don't come apart, and small triangles end up with no area and are never drawn. Like rtl/corner_snap.v
inline Tri snapped(Tri t, int wobbly) {
  if (!wobbly || t.c[0][2] & 1) return t;                                // that bit: it stays, see sloppy_put_look
  const int step = 16 << wobbly;
  auto snap = [&](int v) { const int up = v + step / 2; return (up > 32767 ? v : up) & -step; };
  for (int k = 0; k < 3; k++) { t.x[k] = snap(t.x[k]); t.y[k] = snap(t.y[k]); }
  return t;
}
struct Work {
  uint64_t triangles = 0;
  uint64_t old_visits = 0;   // pixels covered by triangles: what the old machine visits
  uint64_t squares = 0;      // first visits
  uint64_t shapes = 0;       // corrections for edges, and where things cross
  uint64_t colors = 0;       // and for colors
  uint64_t clocks = 0;       // of all pixel lines together: a clock a visit, or more where memory (2x2 at a time) or see-through layers hold it up
  uint64_t hidden = 0;       // first visits that found everything hidden already
  uint64_t glass = 0;        // the clocks that see-through layers took on top of visits
  uint64_t merges = 0;       // see-through pixels that had a layer too many, so two became one. It takes multipliers, and a line has them for one a clock
  uint64_t blocks = 0;       // of 8x8 pixels, that triangles touch: the tester's work, beside the visits
  uint64_t skipped = 0;      // of those, hidden altogether
};

class Model {
 public:
  struct Solid { int z = 0; uint8_t c[3] = {0, 0, 0}; };
  struct Layer { int z, hides; uint8_t c[3]; bool shadow; };              // c: what it adds, times its part already
  Work work;
  Model(int w, int h, const uint8_t* m) : W(w), H(h), memory(m), solid(size_t(w * h)), layers(size_t(w * h)), far(size_t((w + 7) / 8 * ((h + 7) / 8))), stale(far.size()) {}

  void draw(const Tri& tri, const Dial& dial) {
    Triangle t(snapped(tri, dial.wobbly), *this);
    t.blend = dial.blend;
    work.triangles++;
    if (t.area <= 0) return;
    const int S = dial.side;
    for (int Y = t.y0 / 8 * 8; Y <= t.y1; Y += 8) for (int X = t.x0 / 8 * 8; X <= t.x1; X += 8) {
      int covered = 0;
      for (int y = std::max(Y, t.y0); y <= std::min(Y + 7, t.y1); y++) for (int x = std::max(X, t.x0); x <= std::min(X + 7, t.x1); x++) covered += t.covers(x, y);
      work.old_visits += uint64_t(covered); work.blocks += covered > 0;
      if (dial.look && (dial.corner ? t.high : t.nearest(X, Y)) <= farthest(X, Y)) { work.skipped += covered > 0; continue; }
      for (int by = Y; by < Y + 8; by += S) for (int bx = X; bx < X + 8; bx += S) square(t, bx, by, dial);
    }
  }

  std::vector<Pixel> finish() const {
    std::vector<Pixel> out(size_t(W * H));
    for (size_t p = 0; p < out.size(); p++) {
      const Solid& s = solid[p];
      int left = 256, sum[3] = {0, 0, 0};
      for (const Layer& l : layers[p]) if (l.z > s.z) {
        for (int i = 0; i < 3; i++) sum[i] += left * l.c[i];
        left -= left * l.hides >> 8;
      }
      if (s.z) for (int i = 0; i < 3; i++) sum[i] += left * s.c[i];
      auto shown = [&](int i) { return uint8_t(std::min(255, sum[i] >> 8)); };
      out[p] = {shown(0), shown(1), shown(2), uint16_t(s.z ? 0 : left)};
    }
    return out;
  }

 private:
  struct Color { bool none = false; uint8_t c[3] = {0, 0, 0}; int hides = 0; };        // none: a hole
  // What a triangle needs worked out once, and what can be asked of it for a pixel
  struct Triangle {
    Tri t; const Model& m;
    int64_t area, recip, flat; int x0, y0, x1, y1, smaller, even, steps; bool owns[3];
    std::unique_ptr<Shaded> recipe;
    bool blend = false;
    bool veil = false;                                                    // its light is a picture of how much it hides, see hiding
    int ux = 0, uy = 0, vx = 0, vy = 0, zu = 0, zv = 0, up = 0;           // the same for its place on the texture, see beside_on
    int zx = 0, zy = 0, low = 0, high = 0;                                // depth for a pixel to the right and one down, in 1/16, and what it's between
    Triangle(const Tri& tri, const Model& model) : t(tri), m(model) {
      area = edge(0, 1, t.x[2], t.y[2]);
      if (area <= 0) return;
      x0 = std::max(0, floordiv(*std::min_element(t.x, t.x + 3) + 7, 16)); x1 = std::min(m.W - 1, floordiv(*std::max_element(t.x, t.x + 3) - 8, 16));
      y0 = std::max(0, floordiv(*std::min_element(t.y, t.y + 3) + 7, 16)); y1 = std::min(m.H - 1, floordiv(*std::max_element(t.y, t.y + 3) - 8, 16));
      for (int k = 0; k < 3; k++) { const int64_t dx = t.x[(k + 1) % 3] - t.x[k], dy = t.y[(k + 1) % 3] - t.y[k]; owns[k] = dy < 0 || (dy == 0 && dx < 0); }
      recip = golden_recip(uint64_t(area), 40);
      low = std::min(t.z[0], std::min(t.z[1], t.z[2])); high = std::max(t.z[0], std::max(t.z[1], t.z[2]));
      zx = slope(int64_t(t.z[1] - t.z[0]) * (t.y[2] - t.y[0]) + int64_t(t.z[2] - t.z[0]) * (t.y[0] - t.y[1]));
      zy = slope(int64_t(t.z[1] - t.z[0]) * (t.x[0] - t.x[2]) + int64_t(t.z[2] - t.z[0]) * (t.x[1] - t.x[0]));
      // Correct for distance, it's u * z and z that change evenly. Both are taken 2^up times, so that far things, whose z is small, don't lose what matters
      up = t.perspective ? 15 - highest_bit(uint64_t(high)) : 0;
      auto times = [&](const int* w, int q) { return int64_t(w[q]) * (t.perspective ? t.z[q] : 1); };
      auto right = [&](int64_t a, int64_t b, int64_t c) { return (b - a) * (t.y[2] - t.y[0]) + (c - a) * (t.y[0] - t.y[1]); };
      auto down = [&](int64_t a, int64_t b, int64_t c) { return (b - a) * (t.x[0] - t.x[2]) + (c - a) * (t.x[1] - t.x[0]); };
      const int less = t.perspective ? 12 - up : 0;
      ux = slope(right(times(t.u, 0), times(t.u, 1), times(t.u, 2)), less, 0xffffff); uy = slope(down(times(t.u, 0), times(t.u, 1), times(t.u, 2)), less, 0xffffff);
      vx = slope(right(times(t.v, 0), times(t.v, 1), times(t.v, 2)), less, 0xffffff); vy = slope(down(times(t.v, 0), times(t.v, 1), times(t.v, 2)), less, 0xffffff);
      zu = slope(right(t.z[0], t.z[1], t.z[2]), -up); zv = slope(down(t.z[0], t.z[1], t.z[2]), -up);
      flat = int64_t(t.u[1] - t.u[0]) * (t.v[2] - t.v[0]) - int64_t(t.v[1] - t.v[0]) * (t.u[2] - t.u[0]);
      smaller = t.texture & 15; even = std::min(8 - smaller, golden_shrink(flat, area));
      steps = golden_log(uint64_t(flat < 0 ? -flat : flat)) - golden_log(uint64_t(area)) + golden_log(uint64_t(t.z[0])) + golden_log(uint64_t(t.z[1])) + golden_log(uint64_t(t.z[2]));
      if ((t.light & 31) == 15) recipe.reset(new Shaded(m.memory, t.light & ~63u));
      veil = (t.light & 28) == 28;
    }
    // 256 * n / area, with 18 bits of each: one multiplier. n is a sixteenth of what depth changes by, times the area
    // less: that many halvings more
    int slope(int64_t n, int less = 0, int64_t most = 0xfffff) const {
      const uint64_t m = uint64_t(n < 0 ? -n : n);
      if (!m) return 0;
      const int top = highest_bit(uint64_t(area)), at = highest_bit(m), down = 26 + top - at + less;
      const uint64_t p = (at > 17 ? m >> (at - 17) : m << (17 - at)) * uint64_t(golden_recip(uint64_t(area), top + 21) >> 4);
      const int64_t s = down <= 0 ? most : std::min<int64_t>(most, int64_t(p >> std::min(down, 63)));
      return int(n < 0 ? -s : s);
    }
    int beside(int z, int dx, int dy) const { return std::min(high, std::max(low, (z * 16 + 8 + dx * zx + dy * zy) >> 4)); }
    int64_t edge(int a, int b, int64_t px, int64_t py) const { return int64_t(t.x[b] - t.x[a]) * (py - t.y[a]) - int64_t(t.y[b] - t.y[a]) * (px - t.x[a]); }
    bool covers(int x, int y) const {
      for (int k = 0; k < 3; k++) { const int64_t e = edge(k, (k + 1) % 3, x * 16 + 8, y * 16 + 8); if (e < 0 || (!e && !owns[k])) return false; }
      return true;
    }
    // of a block of 8x8, no pixel of the triangle is nearer than this. Depths are rounded, by up to 2
    int nearest(int X, int Y) const {
      int64_t best = 0;
      for (int k = 0; k < 4; k++) {
        const int px = (X + k % 2 * 7) * 16 + 8, py = (Y + k / 2 * 7) * 16 + 8;
        const __int128 sum = __int128(edge(1, 2, px, py)) * t.z[0] + __int128(edge(2, 0, px, py)) * t.z[1] + __int128(edge(0, 1, px, py)) * t.z[2];
        if (sum > 0) best = std::max(best, int64_t(sum / area) + 3);
      }
      return int(std::min<int64_t>(best, *std::max_element(t.z, t.z + 3)));
    }
    struct At { int x = 0, y = 0, z = 0; int64_t wa = 0, wb = 0, wc = 0; int u = 0, v = 0; uint64_t zs = 0; };
    // also for a pixel just outside, which gets what's nearest
    At at(int x, int y) const {
      auto share = [&](int64_t e) { return e <= 0 ? int64_t(0) : e >= area ? int64_t(65536) : int64_t((unsigned __int128)uint64_t(e) * uint64_t(recip) >> 24); };
      At p; p.x = x; p.y = y; p.zs = 0;
      p.wa = share(edge(1, 2, x * 16 + 8, y * 16 + 8)); p.wb = std::min(share(edge(2, 0, x * 16 + 8, y * 16 + 8)), 65536 - p.wa); p.wc = 65536 - p.wa - p.wb;
      p.z = mix(p, t.z[0], t.z[1], t.z[2]);
      if (!t.perspective) { p.u = mix(p, t.u[0], t.u[1], t.u[2]); p.v = mix(p, t.v[0], t.v[1], t.v[2]); return p; }
      const uint64_t w[3] = {uint64_t(p.wa), uint64_t(p.wb), uint64_t(p.wc)};
      uint64_t uz = 0, vz = 0;
      for (int q = 0; q < 3; q++) { const uint64_t s = w[q] * uint64_t(t.z[q]); uz += s * uint64_t(t.u[q]); vz += s * uint64_t(t.v[q]); p.zs += s; }
      p.u = int(uz / p.zs); p.v = int(vz / p.zs);
      return p;
    }
    static int mix(const At& p, int a, int b, int c) { return int((a * p.wa + b * p.wb + c * p.wc) >> 16); }
    int size(const At& p) const {
      int shrink = even;
      if (t.perspective) { const int here = steps + 3 * 16 * 8 - 3 * golden_log(p.zs); shrink = std::min(8, here < 0 ? 0 : here / 16); }
      return std::min(8 - smaller, shrink);
    }
    // which texel it is, in a size of the texture
    void place(const At& p, int shrink, int& x, int& y) const { const int side = 1024 >> (shrink + smaller); x = (p.u / 16 % 1024 >> shrink) % side; y = (p.v / 16 % 1024 >> shrink) % side; }
    uint32_t texel(int shrink, int x, int y) const { return (t.texture & 16 ? squeezed_texel : texture_texel)(m.memory, t.texture & ~63u, shrink + smaller, x, y); }

    Color shade(const At& p) const {
      return recipe ? cook(p) : with(p, !t.texture ? 0xff808080u : blend ? smooth(cell_of(p), middle(p.u, p), middle(p.v, p)) : point(p));
    }
    Color with(const At& p, uint32_t s) const {
      Color out;
      if (t.texture && t.holes && !(s >> 31)) { out.none = true; return out; }
      const bool glows = t.texture && t.glow && !(s >> 24 & 1);
      int light[3] = {128, 128, 128};
      if (veil) out.hides = hiding(p); else if (t.light && !glows) lit(p, light);
      for (int i = 0; i < 3; i++) {
        int c = glows ? 128 : mix(p, t.c[0][i], t.c[1][i], t.c[2][i]);
        if (t.texture) c = std::min(255, c * int(s >> (16 - 8 * i) & 255) / 128);
        if (t.light && !glows && !veil) c = std::min(255, t.light & 32 ? c + light[i] : c * light[i] >> 7);
        out.c[i] = uint8_t(c);
      }
      return out;
    }
    // Blended textures. A place in 1/256 texel of the size that's read, from the middle of a texel
    int middle(int u, const At& p) const { return ((u * 16 + 8) >> size(p)) - 128; }
    struct Cell { uint32_t s[4]; int x, y; };                             // four texels, and where the first one is
    Cell cell_of(const At& p) const {
      Cell c; const int shrink = size(p), side = 1024 >> (shrink + smaller);
      c.x = middle(p.u, p) >> 8; c.y = middle(p.v, p) >> 8;
      for (int k = 0; k < 4; k++) c.s[k] = texel(shrink, (c.x + k % 2) & (side - 1), (c.y + k / 2) & (side - 1));
      return c;
    }
    // What's there. Whether it's a hole, or glows, is up to the nearest texel, and holes don't bring their color into others
    uint32_t smooth(const Cell& c, int u, int v) const {
      const int fu = std::min(255, std::max(0, u - c.x * 256)), fv = std::min(255, std::max(0, v - c.y * 256));
      const uint32_t near = c.s[(fv >> 7) * 2 + (fu >> 7)]; uint32_t out = near & 0xff000000u;
      for (int k = 0; k < 24; k += 8) {
        auto of = [&](int i) { return int((c.s[i] >> 31 || !t.holes ? c.s[i] : near) >> k & 255); };
        out |= uint32_t(((of(0) * (256 - fu) + of(1) * fu) * (256 - fv) + (of(2) * (256 - fu) + of(3) * fu) * fv) >> 16) << k;
      }
      return out;
    }
    // how far off that may be for a place outside of the cell, as in apart
    int stretched(const Cell& cell, uint32_t s, const Color& c, int u, int v) const {
      auto over = [](int w) { return std::min(256, std::max(0, std::max(-w, w - 256))); };
      const int out = std::max(over(u - cell.x * 256), over(v - cell.y * 256));
      if (!out) return 0;
      // Then the nearest texel isn't one of them. It may be a hole, or glow, if some of these four are, or do, and others not
      uint32_t all = 0xffffffffu, any = 0; for (uint32_t q : cell.s) { all &= q; any |= q; }
      if (out > 128 && ((t.holes && (all ^ any) >> 31) || (t.glow && ((all ^ any) >> 24 & 1)))) return 256;
      return scaled(spread(cell) * out >> 8, s, c);
    }
    static int spread(const Cell& cell) {
      int far = 0;
      for (int k = 0; k < 24; k += 8) { int lo = 255, hi = 0; for (uint32_t s : cell.s) { lo = std::min(lo, int(s >> k & 255)); hi = std::max(hi, int(s >> k & 255)); } far = std::max(far, hi - lo); }
      return far;
    }
    static int scaled(int far, uint32_t s, const Color& c) {              // from texels to colors: a dark thing's differ less
      int top = 1; for (int k = 0; k < 24; k += 8) top = std::max(top, int(s >> k & 255));
      return c.none ? far : std::min(255, far * std::max({int(c.c[0]), int(c.c[1]), int(c.c[2]), 1}) / top);
    }
    // where the others of a square are, by the first one's place and how the triangle slopes
    void beside_on(const At& p, int ox, int oy, int& u, int& v) const {
      const int shrink = size(p);
      auto of = [&](int at, int a, int b) { return ((at * 16 + 8 + ox * (a >> 17 ? a - 0x40000 : a) + oy * (b >> 17 ? b - 0x40000 : b)) >> shrink) - 128; };
      // from the first one's cell, and only what's left of whole textures of 1024 texels
      auto near = [&](int at, int from) { const int all = 1 << (18 - shrink), d = (at - from * 256) & (all - 1); return from * 256 + (d >= all / 2 ? d - all : d); };
      u = near(of(p.u, on_texture(p, p.u, ux, zu), on_texture(p, p.u, uy, zv)), middle(p.u, p) >> 8); v = near(of(p.v, on_texture(p, p.v, vx, zu), on_texture(p, p.v, vy, zv)), middle(p.v, p) >> 8);
    }
    uint32_t point(const At& p) const { const int shrink = size(p); int x, y; place(p, shrink, x, y); return texel(shrink, x, y); }
    // light, from its own picture: at the texture's place, at a place of its own, or by which way a bump leans. Always blended between four of its texels
    void four(bool squeezed, int size, int pu, int pv, int o[3]) const {
      const int x = pu >> 8, y = pv >> 8, fu = pu & 255, fv = pv & 255, side = 1024 >> size;
      uint32_t s[4];
      for (int k = 0; k < 4; k++) s[k] = (squeezed ? squeezed_texel : texture_texel)(m.memory, t.light & ~63u, size, (x + k % 2) & (side - 1), (y + k / 2) & (side - 1));
      for (int i = 0; i < 3; i++) {
        auto of = [&](int k) { return int(s[k] >> (16 - 8 * i) & 255); };
        o[i] = ((of(0) * (256 - fu) + of(1) * fu) * (256 - fv) + (of(2) * (256 - fu) + of(3) * fu) * fv) >> 16;
      }
    }
    // Of smoke, glass and writing: how much of what's behind they hide. A second picture says so, in its red, with the size, versions and places of the texture. That times
    // how much there is at the corners: three times 10 bits in lu. See SLOPPY_VEIL in sloppy.h
    int hiding(const At& p) const {
      const int shrink = size(p); int red[3];
      four(t.light & 1, shrink + smaller, (p.u << 4 >> shrink) - 128, (p.v << 4 >> shrink) - 128, red);
      const int part = mix(p, t.lu & 1023, t.lu >> 10 & 1023, t.lu >> 20 & 1023);
      return red[0] * (part + (part >> 9)) >> 10;
    }
    void lit(const At& p, int out[3]) const {
      if ((t.light & 24) == 24) {
        const int shrink = size(p); int lean[3];
        four(t.light & 1, shrink + smaller, (p.u << 4 >> shrink) - 128, (p.v << 4 >> shrink) - 128, lean);
        auto by = [&](int c) { return mix(p, c & 1023, c >> 10 & 1023, c >> 20 & 1023) - 512; };
        const int l = lean[2] + (((lean[0] - 128) * by(t.lu) + (lean[1] - 128) * by(t.lv)) >> 7);
        for (int i = 0; i < 3; i++) out[i] = std::min(255, std::max(0, l));
      } else if (t.light & 16) {
        auto own = [&](int c) { return int((int64_t(c & 1023) * p.wa + int64_t(c >> 10 & 1023) * p.wb + int64_t(c >> 20 & 1023) * p.wc) >> 8) >> (t.light & 15); };
        four(false, 0, own(t.lu), own(t.lv), out);
      } else {
        auto along = [&](int c, int off) { return int32_t(uint32_t((c << 4 >> (t.light & 15)) + off) << 11) >> 11; };
        four(false, 0, along(p.u, t.lu), along(p.v, t.lv), out);
      }
    }
    Color cook(const At& p) const {
      ShaderInputs in;
      const int side = 1024 >> smaller;
      in.u = p.u; in.v = p.v; in.smaller = smaller; in.glow = t.glow; in.halvings = smaller + size(p);
      in.uv = {{Shader::keep(int64_t(p.u) * 256 / side), Shader::keep(int64_t(p.v) * 256 / side), 0, 0}};
      for (int i = 0; i < 3; i++) in.color.v[i] = int((t.c[0][i] * p.wa + t.c[1][i] * p.wb + t.c[2][i] * p.wc) >> 11);
      in.color.v[3] = t.opacity ? 0 : int((t.sun[0] * p.wa + t.sun[1] * p.wb + t.sun[2] * p.wc) >> 9);
      in.pos = {{p.x * 64 + 32, p.y * 64 + 32, p.z >> 4, 4096}};
      int64_t part[3] = {p.wa, p.wb, p.wc};
      if (t.perspective) { part[0] = int64_t((uint64_t(p.wa) * uint64_t(t.z[0]) << 16) / p.zs); part[1] = int64_t((uint64_t(p.wb) * uint64_t(t.z[1]) << 16) / p.zs); part[2] = 65536 - part[0] - part[1]; }
      for (int i = 0; i < 16; i++) { int64_t sum = 0; for (int q = 0; q < 3; q++) sum += recipe->in[q][i] * part[q]; in.in[i / 4].v[i % 4] = int(sum * 513 >> 22); }
      Registers first, now; uint32_t a = 0, b = 0;
      Shader::run(recipe->block, *recipe, m.memory, in, first, first, a, b);
      now.gone = first.gone;
      if (!now.gone) Shader::run(recipe->pixel, *recipe, m.memory, in, first, now, a, b);
      if (!(recipe->needs >> 16 & 1)) now.r[8].v[3] = in.color.v[3];
      Color out; out.none = now.gone;
      for (int i = 0; i < 3; i++) out.c[i] = uint8_t(std::min(255, std::max(0, (now.r[8].v[i] * 255 + 2048) >> 12)));
      out.hides = recipe->needs >> 16 & 1 ? std::min(255, std::max(0, now.r[8].v[3] >> 4)) : 0;
      return out;
    }
    // How much u or v changes for a pixel to the side or down, in 1/256 texel. a: that of u * z, b: that of z. One division, 1 / z, does for all four.
    // Only what's left of whole textures of 1024 texels: they repeat
    int on_texture(const At& p, int u, int a, int b) const {
      int64_t d = a;
      if (t.perspective) {
        const int top = highest_bit(p.zs), one = int((int64_t(1) << 31) - 1) / int(p.zs >> (top - 15));
        d = (a - (int64_t(u) * b >> 12)) * one >> (top + up - 12);
      }
      return int(d & 0x3ffff);
    }
    // Which texel each pixel of a square is on, in the size that the first one reads, as steps from the first one's: 0, 1 or -1
    struct Steps { int x[4] = {}, y[4] = {}; bool far[4] = {}; };         // far: none of the four that are at hand
    Steps steps_from(const At& p, int first, const bool there[4]) const {
      Steps s;
      const int shrink = size(p), side = 1024 >> (shrink + smaller);
      const int du[2] = {on_texture(p, p.u, ux, zu), on_texture(p, p.u, uy, zv)}, dv[2] = {on_texture(p, p.v, vx, zu), on_texture(p, p.v, vy, zv)};
      int x, y, sx = 0, sy = 0; place(p, shrink, x, y);
      for (int i = first + 1; i < 4; i++) if (there[i]) {
        const int ox = i % 2 - first % 2, oy = i / 2 - first / 2;
        auto of = [&](int at, int from, const int d[2]) {
          const int to = ((at * 16 + 8 + ox * d[0] + oy * d[1]) >> 8 & 1023) >> shrink, by = (to - from) & (side - 1);
          return !by ? 0 : by >= side / 2 ? -1 : 1;
        };
        s.x[i] = of(p.u, x, du); s.y[i] = of(p.v, y, dv);
        if (!sx) sx = s.x[i];
        if (!sy) sy = s.y[i];
        s.far[i] = (s.x[i] && s.x[i] != sx) || (s.y[i] && s.y[i] != sy);
      }
      return s;
    }
    // how far off a pixel would be with the first one's color, as far as the texels around say. A dark thing's texels differ less
    int differs(const At& first, const Color& c, const At& p) const {
      if (!t.texture) return 0;
      const int shrink = size(first), side = 1024 >> (shrink + smaller); int x, y, X, Y;
      place(first, shrink, x, y); place(p, shrink, X, Y);
      auto step = [&](int from, int to) { int d = (to - from) & (side - 1); if (d >= side / 2) d -= side; return std::min(1, std::max(-1, d)); };      // only those next to it are at hand
      return apart(c, shrink, x, y, step(x, X), step(y, Y));
    }
    int apart(const Color& c, int shrink, int x, int y, int dx, int dy) const {
      const int side = 1024 >> (shrink + smaller);
      if (!dx && !dy) return 0;
      const uint32_t a = texel(shrink, x, y), b = texel(shrink, (x + dx) & (side - 1), (y + dy) & (side - 1));
      if ((t.holes && (a ^ b) >> 31) || (t.glow && ((a ^ b) >> 24 & 1))) return 256;
      if (t.holes && !(a >> 31)) return 0;                                // both are holes
      int far = 0, top = 1;
      for (int k = 0; k < 24; k += 8) { far = std::max(far, std::abs(int(a >> k & 255) - int(b >> k & 255))); top = std::max(top, int(a >> k & 255)); }
      const int bright = std::max(c.c[0], std::max(c.c[1], c.c[2]));
      return c.none ? far : std::min(255, far * std::max(bright, 1) / top);
    }
  };

  void square(const Triangle& t, int bx, int by, const Dial& dial) {
    typedef Triangle::At At;
    const int S = dial.side, speaks = (S / 2) * (S + 1);
    struct One { bool there, covered, passes; At p; } one[64];
    int covered = 0, passing = 0, first = -1;
    for (int i = 0; i < S * S; i++) {
      One& o = one[i]; const int x = bx + i % S, y = by + i / S;
      o.there = x < W && y < H; o.covered = o.there && x >= t.x0 && x <= t.x1 && y >= t.y0 && y <= t.y1 && t.covers(x, y); o.passes = false;
      covered += o.covered;
    }
    if (!covered) return;
    const bool fine = t.t.fine;
    uint64_t visits = 0; merged = placed = 0;
    if (!dial.mask) {                                                    // one speaks for all, if the others would mostly say the same
      int all = 0, right = 0;                                            // right: that should be drawn
      for (int i = 0; i < S * S; i++) if (one[i].there) {
        One& o = one[i];
        o.p = t.at(bx + i % S, by + i / S); o.passes = o.covered && o.p.z > solid[at(o.p)].z;
        all++; right += o.passes;
      }
      const One& s = one[speaks];
      const int wrong = s.passes ? all - right : right;
      if (wrong <= dial.edges && !fine && s.there) {
        if (!s.covered) return;                                          // nothing here, as far as anybody can tell: not even a visit
        visits = 1; work.squares++; work.hidden += !s.passes;
        if (s.passes) {
          const At p = s.p; const Color c = t.shade(p);
          for (int i = 0; i < S * S; i++) if (one[i].there) {
            const One& o = one[i];
            const bool again = i != speaks && (dial.colors == 0 || t.differs(p, c, o.p) > dial.colors);
            if (again) { visits++; work.colors++; }                    // drawn even if it's outside: the triangle next to it counts on that, or there would be a hole
            put(t, o.p, again ? t.shade(o.p) : c);
          }
        }
        spend(t, visits, dial); return;
      }
      // the corrector does each by itself
      for (int i = 0; i < S * S; i++) if (one[i].covered) {
        const At q = t.at(bx + i % S, by + i / S);
        visits++; if (visits == 1) work.squares++; else work.shapes++;
        if (q.z > solid[at(q)].z) { put(t, q, t.shade(q)); }
      }
      spend(t, visits, dial); return;
    }
    visits = 1; work.squares++;
    for (int i = 0; i < S * S; i++) if (one[i].covered) {
      One& o = one[i];
      o.p = t.at(bx + i % S, by + i / S); o.passes = o.p.z > solid[at(o.p)].z;
      if (o.passes || dial.late) { passing++; if (first < 0) first = i; }
    }
    work.hidden += !passing;
    if (passing && dial.blend && t.t.texture && S == 2 && !t.recipe) {
      const At p = one[first].p; const Triangle::Cell cell = t.cell_of(p);
      const uint32_t mine = t.smooth(cell, t.middle(p.u, p), t.middle(p.v, p)); const Color c = t.with(p, mine);
      for (int i = first; i < 4; i++) if (one[i].passes || (dial.late && one[i].covered)) {
        Color its = c; bool again = false;
        if (i != first) {
          int u, v; t.beside_on(p, i % 2 - first % 2, i / 2 - first / 2, u, v);
          const uint32_t s = t.smooth(cell, u, v);
          int off = t.stretched(cell, mine, c, u, v);
          if (dial.same) {
            if ((t.t.holes && (s ^ mine) >> 31) || (t.t.glow && ((s ^ mine) >> 24 & 1))) off = 256;
            int far = 0; for (int k = 0; k < 24; k += 8) far = std::max(far, std::abs(int(s >> k & 255) - int(mine >> k & 255)));
            off += t.scaled(far, mine, c);
          } else its = t.with(p, s);
          again = dial.colors == 0 || off > (fine ? 0 : dial.colors) || (fine && t.veil);      // writing: its shape is in the veil, and that's the first one's for all
        }
        if (again) { visits++; work.colors++; }
        if (dial.slopes && i != first && !again) one[i].p.z = t.beside(p.z, i % 2 - first % 2, i / 2 - first / 2);
        if ((dial.late || dial.slopes) && one[i].p.z <= solid[at(one[i].p)].z) continue;
        put(t, one[i].p, again ? t.shade(one[i].p) : its);
      }
    } else if (passing) {
      const At p = one[first].p; const Color c = t.shade(p);
      const bool near = dial.places && S == 2 && t.t.texture; Triangle::Steps steps; const int shrink = near ? t.size(p) : 0; int x = 0, y = 0;
      if (near) { const bool there[4] = {one[0].covered, one[1].covered, one[2].covered, one[3].covered}; steps = t.steps_from(p, first, there); t.place(p, shrink, x, y); }
      auto off = [&](int i) { return !near ? t.differs(p, c, one[i].p) : steps.far[i] ? 256 : t.apart(c, shrink, x, y, steps.x[i], steps.y[i]); };
      for (int i = first; i < S * S; i++) if (one[i].passes || (dial.late && one[i].covered)) {
        const bool own = dial.own && near && !t.recipe, again = i != first && (dial.colors == 0 || (own ? steps.far[i] || (fine && t.veil) : off(i) > (fine ? 0 : dial.colors)));
        if (own && !again && i != first) {
          if (dial.slopes) one[i].p.z = t.beside(p.z, i % 2 - first % 2, i / 2 - first / 2);
          if (one[i].p.z <= solid[at(one[i].p)].z) continue;
          put(t, one[i].p, t.with(p, t.texel(shrink, (x + steps.x[i]) & ((1024 >> (shrink + t.smaller)) - 1), (y + steps.y[i]) & ((1024 >> (shrink + t.smaller)) - 1)))); continue; }
        if (again) { visits++; work.colors++; }
        if (dial.slopes && !again) one[i].p.z = t.beside(p.z, i % S - first % S, i / S - first / S);
        if (dial.late || dial.slopes) { if (one[i].p.z <= solid[at(one[i].p)].z) continue; }
        put(t, one[i].p, again ? t.shade(one[i].p) : c);
      }
    }
    spend(t, visits, dial);
  }
  void spend(const Triangle& t, uint64_t visits, const Dial& dial) {
    uint64_t clocks = std::max(visits, (placed + 3) / 4);
    if (t.t.opacity) clocks = std::max(clocks, dial.four ? merged : placed);
    work.glass += t.t.opacity ? clocks - visits : 0; work.merges += merged; work.clocks += clocks;
  }
  // the farthest solid thing in a block of 8x8. Solid things only ever get nearer, so a circuit may be late with this and still never hides too much
  int farthest(int X, int Y) {
    const size_t b = size_t(Y / 8 * ((W + 7) / 8) + X / 8);
    if (stale[b]) {
      stale[b] = false; far[b] = 65535;
      for (int y = Y; y < std::min(Y + 8, H); y++) for (int x = X; x < std::min(X + 8, W); x++) far[b] = std::min(far[b], solid[size_t(y * W + x)].z);
    }
    return far[b];
  }
  size_t at(const Triangle::At& p) const { return size_t(p.y * W + p.x); }

  void put(const Triangle& tr, const Triangle::At& p, const Color& c) {
    const Tri& t = tr.t;
    if (c.none) return;
    Solid& s = solid[at(p)];
    if (!t.opacity) { s.z = p.z; memcpy(s.c, c.c, 3); placed++; stale[size_t(p.y / 8 * ((W + 7) / 8) + p.x / 8)] = true; return; }
    const int part = t.opacity + (t.opacity >> 7);                       // 255 is all of it
    Layer it{p.z, t.opacity, {0, 0, 0}, t.shadow};
    if ((tr.recipe || tr.veil) && t.own_part) it.hides = c.hides * part >> 8; else if (t.adds) it.hides = 0;
    for (int i = 0; i < 3; i++) it.c[i] = uint8_t((c.c[i] * part + 128) >> 8);
    if (!it.hides && !it.c[0] && !it.c[1] && !it.c[2]) return;           // nothing to add: the empty corners of a puff
    placed++;
    auto& l = layers[at(p)];
    l.erase(std::remove_if(l.begin(), l.end(), [&](const Layer& q) { return q.z <= s.z; }), l.end());
    if (it.shadow) for (Layer& q : l) if (q.shadow) { q.hides = std::max(q.hides, it.hides); return; }
    l.insert(std::find_if(l.begin(), l.end(), [&](const Layer& q) { return q.z < it.z; }), it);
    if (l.size() < 3) return;
    merged++;
    const size_t j = l[1].z - l[2].z <= l[0].z - l[1].z ? 1 : 0;         // the two closest become one
    Layer &near = l[j], &far = l[j + 1];
    for (int i = 0; i < 3; i++) near.c[i] = uint8_t(std::min(255, near.c[i] + ((far.c[i] * (256 - near.hides) + 128) >> 8)));
    near.hides = std::min(255, near.hides + far.hides - (near.hides * far.hides >> 8)); near.shadow |= far.shadow;
    l.erase(l.begin() + long(j) + 1);
  }

  int W, H; const uint8_t* memory;
  std::vector<Solid> solid;
  std::vector<std::vector<Layer>> layers;
  std::vector<int> far; std::vector<bool> stale;
  uint64_t placed = 0, merged = 0;                                       // pixels of the square at hand
};
