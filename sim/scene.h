// The rocks as the benches use them: reading the file scene.js writes, turning
// corners into the machine's numbers, and measuring picture error.
#pragma once
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <string>
#include <vector>
#include "golden.h"
#ifndef TEXTURE
#define TEXTURE 0
#endif
const int CORNER = TEXTURE ? 8 : 6, TRIANGLE = 3 * CORNER;     // numbers in the scene file

[[noreturn]] inline void die(const std::string& s) { printf("FAILED: %s\n", s.c_str()); exit(1); }
// Some random triangles get a texture of their own, somewhere in the frame's.
template <class R> void random_texture(Tri& t, R pick, uint32_t art) {
  if (pick(0, 1)) {
    static const int smaller[] = {0, 1, 2, 3, 4, 4, 5, 6, 7, 8};
    const int s = smaller[pick(0, 9)];
    t.texture = art + 64 * uint32_t(pick(0, int(Textures::BYTES / 64) - 87381)) + uint32_t(s) + 16 * uint32_t(pick(0, 1));
  }
  t.perspective = pick(0, 1); t.holes = pick(0, 2) == 0; t.fine = pick(0, 3) == 0;
  t.glow = pick(0, 2) == 0; t.surface = pick(0, 1) ? pick(0, 15) : 3; t.opacity = pick(0, 2) ? 0 : pick(1, 255); t.shadow = pick(0, 1); t.adds = t.opacity && pick(0, 2) == 0; t.own_part = t.opacity && pick(0, 1);
  if (pick(0, 3)) {
    t.light = art + 64 * uint32_t(pick(0, 3) * 7) + uint32_t(pick(0, 7)); t.lu = pick(0, 0x3ffff); t.lv = pick(0, 0x3ffff);
    if (pick(0, 2) == 0) t.light |= 32;
    if (pick(0, 1)) { t.light |= pick(0, 1) ? 16 : 24; t.lu = pick(0, 0x3fffffff); t.lv = pick(0, 0x3fffffff); }
  }
  if (pick(0, 3)) for (int& s : t.sun) s = pick(0, 31);
  if (pick(0, 3) == 0) for (int& z : t.z) z = z >> 8 | 1;                     // far away
}
// distance limits, light steps and the rest, some of the time
template <class R> void random_style(Config& c, R pick) {
  if (pick(0, 1)) { for (int& f : c.far) f = pick(0, 65535); if (pick(0, 1)) std::sort(c.far, c.far + 3, [](int a, int b) { return a > b; }); }
  if (pick(0, 1)) { c.ink = true; c.ink_color = pick(0, 0xffffff); c.ink_from = pick(0, 1) ? pick(0, 40000) : 0; c.ink_thick = pick(0, 65535); }
  if (pick(0, 1)) { c.paper = pick(0, 7); c.fade = pick(0, 7); c.paper_color = pick(0, 0xffffff); }
  if (pick(0, 1)) { c.wobble = pick(0, 15); c.phase = pick(0, 255); }
  if (!TEXTURE) return;
  c.smooth = pick(0, 1); c.flatten = pick(0, 1) ? pick(0, 3) : 0; c.bands = pick(0, 1) ? pick(0, 7) : 0;
}
// Shadows from a map, which is any piece of memory from art on. Half the time most of the picture is somewhere on it.
template <class R> void random_sun(Config& c, R pick, uint32_t art, int w, int h) {
  if (!pick(0, 2)) return;
  Sun& s = c.sun;
  s.on = true; s.map = pick(0, 4) == 0; s.soft = pick(0, 7); s.shift = pick(15, 31); s.base = (art + 4095) / 4096 * 4096 + 4096 * uint32_t(pick(0, 1000));
  s.slack = pick(0, 1) ? pick(0, 65535) : pick(0, 30); s.slack_far = pick(0, 255);
  for (auto& p : s.place) for (int& v : p) v = pick(-(1 << 26), (1 << 26) - 1);
  if (!pick(0, 3)) return;
  // seen at about this depth, the picture covers the map, turned some way
  s.shift = pick(15, 24);
  const double z = pick(0, 3) ? pick(300, 65535) : pick(1, 300), scale = z * std::pow(2., s.shift - 23), turn = pick(0, 628) / 100., big = pick(20, 200) / 100. * 16;
  const double along[2][2] = {{std::cos(turn) * big, std::sin(turn) * big}, {-std::sin(turn) * big, std::cos(turn) * big}};
  for (int k = 0; k < 2; k++) {
    s.place[k][0] = int(along[k][0] * scale); s.place[k][1] = int(along[k][1] * scale); s.place[k][2] = pick(-3000, 3000);
    s.place[k][3] = int((k ? h : w) * 8 - along[k][0] * w / 2 - along[k][1] * h / 2);
  }
  for (int i = 0; i < 2; i++) s.place[2][i] = int(pick(-100, 100) * scale);
  s.place[2][2] = 0; s.place[2][3] = pick(0, 65535);
}
// How colors are kept, added and graded. The table is any piece of memory from art on.
template <class R> void random_tone(Config& c, R pick, uint32_t art) {
  c.wide = pick(0, 2); c.squares = pick(0, 2); c.graded = pick(0, 1);
  c.table = (art + 4095) / 4096 * 4096 + 4096 * uint32_t(pick(0, 1000));
}
inline uint32_t tone_of(const Config& c) { return c.table >> 12 << 3 | uint32_t(c.graded) << 2 | uint32_t(c.squares) << 1 | uint32_t(c.wide); }
// the machine's sun input, 378 bits
template <class Wide> void set_sun(Wide& to, const Sun& s) {
  for (int i = 0; i < 12; i++) to[i] = 0;
  int at = 0;
  auto put = [&](uint32_t v, int bits) { for (int i = 0; i < bits; i++, at++) if (v >> i & 1) to[at / 32] |= 1u << at % 32; };
  put(s.base >> 12, 20); put(s.on, 1); put(s.map, 1); put(uint32_t(s.soft), 3); put(uint32_t(s.shift), 5); put(uint32_t(s.slack), 16); put(uint32_t(s.slack_far), 8);
  for (auto& p : s.place) for (int v : p) put(uint32_t(v), 27);
}
// the machine's style input, 153 bits
template <class Wide> void set_style(Wide& to, const Config& c) {
  for (int i = 0; i < 5; i++) to[i] = 0;
  int at = 0;
  auto put = [&](uint32_t v, int bits) { for (int i = 0; i < bits; i++, at++) if (v >> i & 1) to[at / 32] |= 1u << at % 32; };
  put(c.smooth, 1); put(uint32_t(c.flatten), 2); put(uint32_t(c.bands), 3); for (int f : c.far) put(uint32_t(f), 16);
  put(uint32_t(c.ink_color), 24); put(c.ink, 1); put(uint32_t(c.ink_from), 16); put(uint32_t(c.ink_thick), 16);
  put(uint32_t(c.paper_color), 24); put(uint32_t(c.fade), 3); put(uint32_t(c.paper), 3); put(uint32_t(c.wobble), 4); put(uint32_t(c.phase), 8);
}
struct Object { std::vector<int> err; int scale, dist; std::vector<std::vector<float>> level; };
inline Tri quantize(const float* v, int up) {
  Tri t;
  for (int i = 0; i < 3; i++, v += CORNER) {
    t.x[i] = int(std::lround(v[0] * 16 * up)); t.y[i] = int(std::lround(v[1] * 16 * up));
    if (up == 1 && (std::abs(t.x[i]) > 32767 || std::abs(t.y[i]) > 32767)) die("corner is too far off screen");
    t.z[i] = std::min(65535, std::max(1, int(std::lround(v[2] * 65535))));
    for (int k = 0; k < 3; k++) t.c[i][k] = uint8_t(std::min(255L, std::max(0L, std::lround(v[3 + k]))));
    if (TEXTURE) { t.u[i] = int(std::lround(v[6] * 16)); t.v[i] = int(std::lround(v[7] * 16)); }
    if (t.u[i] < 0 || t.u[i] > 65535 || t.v[i] < 0 || t.v[i] > 65535) die("corner is off the texture");
  }
  return t;
}
inline std::vector<float> compose(const std::vector<Pixel>& p, const std::vector<float>& back, int W, int up) {
  std::vector<float> o(p.size() * 3);
  const int w = W * up;
  for (size_t i = 0; i < p.size(); i++) {
    const size_t b = ((i / w) / up * W + (i % w) / up) * 3;
    const uint8_t c[3] = {p[i].r, p[i].g, p[i].b};
    for (int k = 0; k < 3; k++) o[i * 3 + k] = c[k] + back[b + k] * p[i].back / 256.f;
  }
  return o;
}
inline void save(const std::string& file, const std::vector<float>& a, int W, int H) {
  std::ofstream f(file, std::ios::binary);
  f << "P6\n" << W << " " << H << "\n255\n";
  for (float v : a) f.put(char(uint8_t(std::min(255.f, std::max(0.f, v)))));
}
struct Scene {
  int W, H;
  std::vector<float> back;          // the background
  std::vector<Object> objs;
  Scene(const char* file, int levels) {
  std::ifstream f(file, std::ios::binary);
  std::vector<char> raw((std::istreambuf_iterator<char>(f)), {});
  if (raw.empty()) die("no scene file");
  const float* p = reinterpret_cast<const float*>(raw.data());
    W = int(*p++); H = int(*p++);
    back.assign(p, p + W * H * 3); p += W * H * 3;
    objs.resize(size_t(*p++));
  for (auto& o : objs) {
    o.err.resize(levels - 1); o.level.resize(levels);
    for (int& e : o.err) e = int(std::ceil(*p++ * 4096));     // round the error up, never down
    o.scale = int(std::ceil(*p++ * 16)); o.dist = int(*p++ * 4096);
    for (auto& l : o.level) { const int n = int(*p++); l.assign(p, p + n * TRIANGLE); p += n * TRIANGLE; }
  }
  }
  // the reference picture: nine samples per pixel, full detail
  std::vector<float> reference(const Textures* art = nullptr, int textures = 0) const {
    std::vector<float> ref(W * H * 3, 0.f);
    Config c; c.textures = textures;
    Golden big(W * 3, H * 3, 1, art);
    for (auto& o : objs) for (size_t i = 0; i < o.level.back().size(); i += TRIANGLE) big.draw(quantize(&o.level.back()[i], 3), c);
    const auto px = compose(big.finish(), back, W, 3);
    for (int y = 0; y < H * 3; y++) for (int x = 0; x < W * 3; x++) for (int k = 0; k < 3; k++)
      ref[(y / 3 * W + x / 3) * 3 + k] += px[(y * W * 3 + x) * 3 + k] / 9;
    return ref;
  }
};
// average difference per color, in percent
inline double picture_error(const std::vector<float>& a, const std::vector<float>& b) {
  double err = 0;
  for (size_t i = 0; i < a.size(); i++) err += std::fabs(a[i] - b[i]);
  return err / (a.size() * 2.55);
}
// The simplest version of an object that stays within the budget.
inline int right_level(const Config& c, const Object& o) {
  const int last = int(o.err.size());
  int want = last;
  if (c.lod && c.budget) for (int l = last - 1; l >= 0; l--) if (int64_t(o.err[l]) * o.scale <= int64_t(c.budget) * o.dist) want = l;
  return want;
}
// The circuit compares three simpler versions with the full one. With more
// versions than that, "none of the three" means ask again about the next three.
template <class M, class Tick> int ask_level(M* m, Tick tick, const Config& c, const Object& o) {
  const int last = int(o.err.size());
  int got = last;
  for (int at = 0; at < last; at += 3) {
    auto e = [&](int i) { return at + i < last ? o.err[at + i] : 65535; };
    m->obj_err0 = e(0); m->obj_err1 = e(1); m->obj_err2 = e(2);
    m->obj_focal_scale = o.scale; m->obj_distance = o.dist;
    for (int t = 0; t < 4; t++) tick();
    if (m->obj_level != 3) { got = std::min(last, at + int(m->obj_level)); break; }
  }
  if (got != right_level(c, o)) die("wrong level of detail");
  return got;
}
