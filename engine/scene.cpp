#include "scene.h"
#include "squeeze.h"
#include "recipes.h"
#include <algorithm>
#include <cmath>
#include <cstring>
#include <map>
#include <numeric>
#include <set>
#include <tuple>

namespace sloppy {

Matrix identity() { return {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1}; }
Matrix operator*(const Matrix& a, const Matrix& b) {
  Matrix m;
  for (int c = 0; c < 4; c++) for (int r = 0; r < 4; r++) {
    m[c * 4 + r] = 0;
    for (int k = 0; k < 4; k++) m[c * 4 + r] += a[k * 4 + r] * b[c * 4 + k];
  }
  return m;
}
static float dot(const float* a, const float* b) { return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]; }
static void cross(const float* a, const float* b, float* o) {
  o[0] = a[1] * b[2] - a[2] * b[1]; o[1] = a[2] * b[0] - a[0] * b[2]; o[2] = a[0] * b[1] - a[1] * b[0];
}
static void normalize(float* v) {
  const float l = std::sqrt(dot(v, v));
  if (l > 0) for (int k = 0; k < 3; k++) v[k] /= l;
}

Camera look_at(const float eye[3], const float target[3], float field_of_view, float near_distance) {
  float back[3], right[3], up[3];
  for (int k = 0; k < 3; k++) back[k] = eye[k] - target[k];
  normalize(back);
  const float sky[3] = {0, std::abs(back[1]) > .999f ? 0.f : 1.f, std::abs(back[1]) > .999f ? -1.f : 0.f};
  cross(sky, back, right); normalize(right); cross(back, right, up);
  Camera c;
  const float* rows[3] = {right, up, back};
  for (int r = 0; r < 3; r++) { for (int k = 0; k < 3; k++) c.view[k * 4 + r] = rows[r][k]; c.view[12 + r] = -dot(rows[r], eye); }
  c.field_of_view = field_of_view; c.near_distance = near_distance;
  return c;
}

// ------------------------------------------------------------------- surface numbers
void number_surfaces(Mesh& mesh, float crease) {
  const size_t n = mesh.indices.size() / 3;
  mesh.surfaces.assign(n, 0);
  if (!n) return;
  // corners in the same place count as one, whatever else differs
  std::map<std::tuple<float, float, float>, uint32_t> places;
  std::vector<uint32_t>& place = mesh.places;
  place.assign(mesh.vertices.size(), 0);
  for (size_t i = 0; i < place.size(); i++) {
    const float* p = mesh.vertices[i].position;
    place[i] = places.insert({{p[0], p[1], p[2]}, uint32_t(places.size())}).first->second;
  }
  std::vector<std::array<float, 3>> facing(n);
  std::map<std::pair<uint32_t, uint32_t>, std::vector<uint32_t>> edges;
  for (size_t t = 0; t < n; t++) {
    const uint32_t* q = &mesh.indices[t * 3];
    float a[3], b[3];
    for (int k = 0; k < 3; k++) {
      a[k] = mesh.vertices[q[1]].position[k] - mesh.vertices[q[0]].position[k];
      b[k] = mesh.vertices[q[2]].position[k] - mesh.vertices[q[0]].position[k];
    }
    cross(a, b, facing[t].data()); normalize(facing[t].data());
    for (int k = 0; k < 3; k++) {
      const uint32_t u = place[q[k]], v = place[q[(k + 1) % 3]];
      if (u != v) edges[{std::min(u, v), std::max(u, v)}].push_back(uint32_t(t));
    }
  }
  // triangles across an edge that isn't a crease belong together
  std::vector<uint32_t> group(n);
  std::iota(group.begin(), group.end(), 0);
  auto root = [&](uint32_t t) { while (group[t] != t) t = group[t] = group[group[t]]; return t; };
  const float least = std::cos(crease * 3.14159265f / 180);
  auto empty = [&](uint32_t t) { return dot(facing[t].data(), facing[t].data()) == 0; };      // no area: it faces nowhere
  for (auto& e : edges) for (size_t i = 1; i < e.second.size(); i++) {
    const uint32_t a = e.second[0], b = e.second[i];
    if (empty(a) || empty(b) || dot(facing[a].data(), facing[b].data()) >= least) group[root(a)] = root(b);
  }
  // neighbours get different numbers: the largest surfaces choose first
  std::map<uint32_t, std::set<uint32_t>> next_to;
  std::map<uint32_t, uint32_t> size;
  for (size_t t = 0; t < n; t++) size[root(uint32_t(t))]++;
  for (auto& e : edges) for (uint32_t a : e.second) for (uint32_t b : e.second) if (root(a) != root(b)) next_to[root(a)].insert(root(b));
  std::vector<uint32_t> order;
  for (auto& s : size) order.push_back(s.first);
  std::stable_sort(order.begin(), order.end(), [&](uint32_t a, uint32_t b) { return size[a] > size[b]; });
  std::map<uint32_t, int> number;
  for (uint32_t s : order) {
    int used[15] = {};
    for (uint32_t o : next_to[s]) { auto f = number.find(o); if (f != number.end()) used[f->second]++; }
    number[s] = int(std::min_element(used, used + 15) - used);
  }
  for (size_t t = 0; t < n; t++) mesh.surfaces[t] = uint8_t(number[root(uint32_t(t))]);
}

// ---------------------------------------------------------------------------- images
Scene::Scene(void* memory, uint32_t address, size_t bytes, int width, int height, uint32_t most_triangles)
    : memory_(static_cast<uint8_t*>(memory)), start_(address), end_(uint32_t(address + bytes)), list_(address), most_(most_triangles),
      width_(width), height_(height), view_(identity()) {
  free_ = address + most_triangles * 64;
  store(std::vector<uint32_t>(16, 0xffffffffu), 8, false); bright_ = images_.back(); images_.pop_back();
  store(std::vector<uint32_t>(16, 0xff808080u), 8, false);             // 128 leaves a color as it is
}

uint32_t Scene::name(const Image& image, int less) {
  const uint32_t size = uint32_t(image.smaller + less), before = sloppy_level_start(uint32_t(image.smaller), uint32_t(less));
  // (the start that a triangle names is the same for all of a texture's versions, so this doesn't have to be a multiple of 64)
  return image.squeezed ? sloppy_squeezed(image.address + before / 8, size) : sloppy_texture(image.address + before, size);
}
int Scene::store(const std::vector<uint32_t>& texels, int smaller, bool glows, bool squeezed) {
  // Up to 128 texels wide it fits in the card's own memory anyway. And a block can't have both glow and holes
  if (smaller > 2) squeezed = false;
  if (squeezed && glows) for (uint32_t t : texels) squeezed = squeezed && t >> 31;
  const uint32_t bytes = squeezed ? sloppy_squeezed_bytes(uint32_t(smaller)) : sloppy_texture_bytes(uint32_t(smaller));
  if (free_ + uint64_t(bytes) > end_) return -1;
  std::vector<uint32_t> now = texels;
  for (int level = 0; smaller + level <= 8; level++) {
    const uint32_t side = 1024u >> (smaller + level);
    if (squeezed) for (uint32_t y = 0; y < side; y += 4) for (uint32_t x = 0; x < side; x += 4) {
      uint32_t t[16];
      for (uint32_t i = 0; i < 16; i++) t[i] = now[(y + i / 4) * side + x + i % 4];
      const uint64_t block = Squeezer::block(t, glows);
      memcpy(at(free_) + sloppy_squeezed_block(uint32_t(smaller), uint32_t(level), x, y), &block, 8);
    } else for (uint32_t y = 0; y < side; y++) for (uint32_t x = 0; x < side; x++)
      memcpy(at(free_) + sloppy_texel(uint32_t(smaller), uint32_t(level), x, y), &now[y * side + x], 4);
    if (side == 4) break;
    std::vector<uint32_t> half(size_t(side / 2) * (side / 2));
    for (uint32_t y = 0; y < side / 2; y++) for (uint32_t x = 0; x < side / 2; x++) {
      uint32_t sum[3] = {2, 2, 2}, solid = 0, dull = 0, v = 0;
      for (int k = 0; k < 4; k++) {
        const uint32_t t = now[(y * 2 + k / 2) * side + x * 2 + k % 2];
        for (int i = 0; i < 3; i++) sum[i] += t >> (8 * i) & 255;
        solid += t >> 31; dull += t >> 24 & 1;
      }
      for (int i = 0; i < 3; i++) v |= sum[i] / 4 << (8 * i);
      half[y * (side / 2) + x] = v | (solid >= 2 ? 0x80000000u : 0) | (dull >= 2 ? 0x7f000000u : 0x7e000000u);
    }
    now.swap(half);
  }
  images_.push_back({free_, smaller, glows, squeezed});
  free_ += (bytes + 4095) & ~4095u;
  return int(images_.size()) - 2;
}

int Scene::add_image(const uint8_t* rgba, int width, int height, const uint8_t* glow, int cutoff) {
  int smaller = 0;
  while (smaller < 8 && (1024 >> (smaller + 1)) >= std::max(width, height)) smaller++;
  const int side = 1024 >> smaller;
  std::vector<uint32_t> texels(size_t(side) * side);
  // each texel is the average of the pixels it covers, or a blend of the nearest where there are fewer
  auto spread = [&](int i, int from, std::vector<std::pair<int, float>>& out) {
    out.clear();
    const float a = float(i) * from / side, b = float(i + 1) * from / side;
    if (b - a >= 1) { for (int k = int(a); k < std::min(from, int(std::ceil(b))); k++) out.push_back({k, std::min(b, k + 1.f) - std::max(a, float(k))}); }
    else {
      const float m = (a + b) / 2 - .5f; const int k = int(std::floor(m)); const float f = m - float(k);
      out.push_back({(k + from) % from, 1 - f}); out.push_back({(k + 1) % from, f});
    }
  };
  std::vector<std::vector<std::pair<int, float>>> across(side);
  std::vector<std::pair<int, float>> down;
  for (int x = 0; x < side; x++) spread(x, width, across[x]);
  bool glows = false;
  for (int y = 0; y < side; y++) {
    spread(y, height, down);
    for (int x = 0; x < side; x++) {
      float c[4] = {}, g[3] = {}, all = 0;
      for (auto& d : down) for (auto& a : across[x]) {
        const size_t p = (size_t(d.first) * width + a.first) * 4; const float w = d.second * a.second;
        for (int k = 0; k < 4; k++) c[k] += w * rgba[p + k];
        if (glow) for (int k = 0; k < 3; k++) g[k] += w * glow[p + k];
        all += w;
      }
      const bool shines = std::max({g[0], g[1], g[2]}) >= 64 * all;
      glows |= shines;
      uint32_t t = c[3] >= cutoff * all ? 0x80000000u : 0;
      t |= shines ? 0x7e000000u : 0x7f000000u;
      for (int k = 0; k < 3; k++) t |= uint32_t(std::min(255.f, (c[k] + (shines ? g[k] : 0)) / all + .5f)) << (16 - 8 * k);
      texels[y * side + x] = t;
    }
  }
  return store(texels, smaller, glows, squeeze);
}

// ----------------------------------------------------------------------------- shine
void reflected(const float direction[3], float roughness, const Surroundings& around, const Light& light, float rgb[3]) {
  float d[3] = {direction[0], direction[1], direction[2]}, to_sun[3] = {-light.direction[0], -light.direction[1], -light.direction[2]};
  normalize(d); normalize(to_sun);
  auto step = [](float a, float b, float x) { x = std::min(1.f, std::max(0.f, (x - a) / (b - a))); return x * x * (3 - 2 * x); };
  const float soft = .04f + .6f * roughness, above = step(-soft, soft, d[1]), high = std::pow(std::max(0.f, d[1]), .6f);
  // the sun: a small bright spot in a mirror, a wide faint one in something rough
  const float narrow = 1 / (roughness * roughness * roughness * roughness + .0005f), spot = std::min(4.f, std::max(.35f, .08f * narrow)) * std::exp((dot(d, to_sun) - 1) * narrow);
  const float brightest = std::max({light.sun[0], light.sun[1], light.sun[2], 1e-6f});
  for (int k = 0; k < 3; k++)
    rgb[k] = around.ground[k] + (around.horizon[k] + (around.sky[k] - around.horizon[k]) * high - around.ground[k]) * above + spot * light.sun[k] / brightest;
}

int Scene::add_shine(float roughness, bool metal, const Surroundings& around) {
  // A round picture: straight up is in the middle, straight down all along the rim
  roughness = std::min(1.f, std::max(0.f, roughness));
  const int smaller = roughness < .2f ? 2 : roughness < .45f ? 3 : 4, side = 1024 >> smaller;
  std::vector<uint32_t> texels(size_t(side) * side);
  for (int y = 0; y < side; y++) for (int x = 0; x < side; x++) {
    const float a = (float(x) + .5f) / float(side) * 2 - 1, b = (float(y) + .5f) / float(side) * 2 - 1, far = std::min(1.f, a * a + b * b), k = 2 * std::sqrt(1 - far);
    const float d[3] = {a * k, 1 - 2 * far, b * k};
    float c[3];
    reflected(d, roughness, around, light, c);
    uint32_t t = 0xff000000u;
    for (int q = 0; q < 3; q++) {
      const float gloss = std::max(0.f, c[q] - (d[1] < 0 ? around.ground[q] : 0)) * .16f * (1 - roughness);        // the ground hardly shows
      t |= uint32_t(std::min(255.f, (metal ? c[q] * 128 : gloss * 255 * std::pow(light.exposure, 1 / 2.2f)) + .5f)) << (16 - 8 * q);
    }
    texels[size_t(y) * side + x] = t;
  }
  if (store(texels, smaller, false) < 0) return -1;
  shines_.push_back({images_.back(), metal, roughness, around});
  images_.pop_back();
  return int(shines_.size()) - 1;
}

// ----------------------------------------------------------------------------- bumps
int Scene::add_bumps(const uint8_t* rgba, int width, int height, int image, float strength, const uint8_t* shades) {
  int smaller = 0;
  if (image >= 0) smaller = images_[size_t(image + 1)].smaller;
  else while (smaller < 8 && (1024 >> (smaller + 1)) >= std::max(width, height)) smaller++;
  const int side = 1024 >> smaller;
  std::vector<uint32_t> texels(size_t(side) * side);
  for (int y = 0; y < side; y++) for (int x = 0; x < side; x++) {
    // the average of a few places in the texel
    const int many = std::min(8, std::max(2, (std::max(width, height) + side - 1) / side));
    float sum[4] = {};
    for (int j = 0; j < many; j++) for (int i = 0; i < many; i++) {
      const float a = (float(x) + (float(i) + .5f) / float(many)) / float(side) * float(width) - .5f, b = (float(y) + (float(j) + .5f) / float(many)) / float(side) * float(height) - .5f;
      const int X = int(std::floor(a)), Y = int(std::floor(b)); const float fx = a - float(X), fy = b - float(Y);
      for (int k = 0; k < 4; k++) {
        const size_t p = (size_t((Y + k / 2 + height) % height) * size_t(width) + size_t((X + k % 2 + width) % width)) * 4;
        const float w = (k % 2 ? fx : 1 - fx) * (k / 2 ? fy : 1 - fy);
        float n[3] = {(float(rgba[p]) / 127.5f - 1) * strength, (float(rgba[p + 1]) / 127.5f - 1) * strength, float(rgba[p + 2]) / 127.5f - 1};
        if (std::abs(n[0]) < .006f) n[0] = 0;                       // there is no 0 in a byte like that, only 127 or 128
        if (std::abs(n[1]) < .006f) n[1] = 0;
        normalize(n);
        const float open = shades ? float(shades[p]) / 255 : 1;
        sum[0] += w * n[0] * open; sum[1] += w * n[1] * open; sum[2] += w * std::max(0.f, n[2]) * open;
      }
    }
    uint32_t t = 0xff000000u;
    for (int k = 0; k < 3; k++) t |= uint32_t(std::min(255.f, (k < 2 ? 128 + sum[k] / float(many * many) * 127 : sum[2] / float(many * many) * 128) + .5f)) << (16 - 8 * k);
    texels[size_t(y) * side + x] = t;
  }
  int plain = -1;
  if (image < 0) {
    for (const Bumps& b : bumps_) if (b.plain >= 0 && images_[size_t(b.plain)].smaller == smaller) plain = b.plain;
    if (plain < 0) {
      if (store(std::vector<uint32_t>(texels.size(), 0xff808080u), smaller, false, squeeze) < 0) return -1;
      plain = int(images_.size()) - 1;
    }
  }
  if (store(texels, smaller, false, squeeze) < 0) return -1;
  bumps_.push_back({images_.back(), plain});
  images_.pop_back();
  return int(bumps_.size()) - 1;
}

// --------------------------------------------------------------------------- recipes
static const uint32_t MATERIALS = 4096;
int Scene::add_recipe(const std::string& text, std::string* problem) {
  Recipe r;
  std::string wrong = write_recipe(text, r);
  if (wrong.empty()) {
    const std::vector<uint8_t> b = r.bytes();
    if (!extras_) { extras_ = set_aside(most_ * 64); materials_ = extras_ ? set_aside(MATERIALS * 192) : 0; }
    const uint32_t to = materials_ ? set_aside(uint32_t(b.size())) : 0;
    if (to) { memcpy(at(to), b.data(), b.size()); recipes_.push_back(to); return int(recipes_.size()) - 1; }
    wrong = "there isn't enough memory";
  }
  if (problem) *problem = wrong;
  return -1;
}
int Scene::add_surroundings(const Surroundings& around) {
  const int smaller = 2;
  if (free_ + uint64_t(sloppy_texture_bytes(smaller)) > end_) return -1;
  const float brighter = std::pow(light.exposure, 1 / 2.2f);
  for (uint32_t level = 0; level < 7; level++) {
    const uint32_t side = 256u >> level;
    for (uint32_t y = 0; y < side; y++) for (uint32_t x = 0; x < side; x++) {
      const float a = (float(x) + .5f) / float(side) * 2 - 1, b = (float(y) + .5f) / float(side) * 2 - 1, far = std::min(1.f, a * a + b * b), k = 2 * std::sqrt(1 - far);
      const float d[3] = {a * k, 1 - 2 * far, b * k};
      float c[3];
      reflected(d, float(level) / 6, around, light, c);
      uint32_t t = 0xff000000u;
      for (int q = 0; q < 3; q++) t |= uint32_t(std::min(255.f, c[q] * brighter * 127.5f + .5f)) << (16 - 8 * q);
      memcpy(at(free_) + sloppy_texel(smaller, level, x, y), &t, 4);
    }
  }
  images_.push_back({free_, smaller, false, false});
  free_ += (sloppy_texture_bytes(smaller) + 4095) & ~4095u;
  return int(images_.size()) - 2;
}
int Scene::add_pattern() {
  const uint32_t smaller = 2;
  if (free_ + uint64_t(sloppy_texture_bytes(smaller)) > end_) return -1;
  std::vector<uint32_t> now(256 * 256);
  for (int y = 0; y < 256; y++) for (int x = 0; x < 256; x++) now[size_t(y * 256 + x)] = pattern_texel(x, y);
  for (uint32_t level = 0; level < 7; level++) {
    const uint32_t side = 256u >> level;
    for (uint32_t y = 0; y < side; y++) for (uint32_t x = 0; x < side; x++) memcpy(at(free_) + sloppy_texel(smaller, level, x, y), &now[y * side + x], 4);
    std::vector<uint32_t> next(size_t(side) * side / 4);
    for (uint32_t y = 0; y < side / 2; y++) for (uint32_t x = 0; x < side / 2; x++) {
      uint32_t t = 0xff000000u;
      for (int k = 0; k < 24; k += 8) t |= ((now[2 * y * side + 2 * x] >> k & 255) + (now[2 * y * side + 2 * x + 1] >> k & 255) + (now[(2 * y + 1) * side + 2 * x] >> k & 255) + (now[(2 * y + 1) * side + 2 * x + 1] >> k & 255) + 2) / 4 << k;
      next[y * (side / 2) + x] = t;
    }
    now = next;
  }
  images_.push_back({free_, int(smaller), false, false});
  free_ += (sloppy_texture_bytes(smaller) + 4095) & ~4095u;
  return int(images_.size()) - 2;
}
int Scene::image_of_bumps(int bumps) { images_.push_back(bumps_[size_t(bumps)].image); return int(images_.size()) - 2; }

// --------------------------------------------------------------------------- drawing
void Scene::begin(const Camera& camera) { begin(camera, start_); }
void Scene::begin(const Camera& camera, uint32_t list) {
  list_ = list; count_ = dropped_ = 0; material_ = 0;
  view_ = camera.view; near_ = camera.near_distance;
  scale_ = float(height_) / 2 / std::tan(camera.field_of_view / 2);
}
uint32_t Scene::depth_at(float distance) const {
  return uint32_t(std::min(65535.f, std::max(1.f, 65535 * near_ / std::max(distance, near_))));
}

void Scene::backdrop(uint32_t color) {
  const Image& white = images_[0];
  sloppy_corner c[4];
  for (int i = 0; i < 4; i++)
    c[i] = {int16_t(i == 1 || i == 2 ? (width_ + 8) * 16 : -128), int16_t(i >= 2 ? (height_ + 8) * 16 : -128), 1,
            uint8_t(color >> 16), uint8_t(color >> 8), uint8_t(color), 0, 0};
  const sloppy_look look = {sloppy_texture(white.address, uint32_t(white.smaller)), SLOPPY_SURFACE(14), 0, 0, 0};
  for (int i = 1; i < 3; i++) {
    if (count_ == most_) { dropped_++; continue; }
    const sloppy_corner t[3] = {c[0], c[i], c[i + 1]};
    sloppy_put_look(at(list_) + 64 * size_t(count_++), 64, t, &look);
  }
}

// The machine takes squares for amounts of light, but a screen's numbers go by about the power of 2.2. Dark by that much
// for the screen is this much for the machine.
static float for_squares(float dark) { return 1 - std::pow(std::max(0.f, 1 - dark), 2 / 2.2f); }

// Keeps the part of a shape where inside isn't negative. Returns how many corners that has.
template <class Corner, class Inside> static int cut(Corner* shape, int n, Inside inside) {
  float d[64]; int out = 0;
  for (int k = 0; k < n; k++) { d[k] = inside(shape[k]); out += d[k] < 0; }
  if (!out) return n;
  Corner kept[64]; int made = 0;
  for (int k = 0; k < n; k++) {
    const int o = (k + 1) % n;
    if (d[k] >= 0) kept[made++] = shape[k];
    if ((d[k] >= 0) != (d[o] >= 0)) {
      // always from the inside out, so that the triangle next door gets the very same corner
      const int i = d[k] >= 0 ? k : o, e = d[k] >= 0 ? o : k;
      const float f = d[i] / (d[i] - d[e]);
      const float *from = &shape[i].x, *to = &shape[e].x;
      float* made_at = &kept[made++].x;
      for (size_t j = 0; j < sizeof(Corner) / sizeof(float); j++) made_at[j] = from[j] + (to[j] - from[j]) * f;
    }
  }
  std::copy(kept, kept + made, shape);
  return made;
}
int Scene::cut_to_view(Corner* shape, int n) const {
  const float past = 16 / scale_;                                      // what's cut off is cut 16 pixels outside
  const float right = float(width_) / 2 / scale_ + past, top = float(height_) / 2 / scale_ + past;
  n = cut(shape, n, [&](const Corner& s) { return s.z - near_; });
  n = cut(shape, n, [&](const Corner& s) { return s.z * right - s.x; });
  n = cut(shape, n, [&](const Corner& s) { return s.z * right + s.x; });
  n = cut(shape, n, [&](const Corner& s) { return s.z * top - s.y; });
  return cut(shape, n, [&](const Corner& s) { return s.z * top + s.y; });
}

void Scene::draw(const Mesh& mesh, const Material& material, const Matrix& model, int shift) {
  if (material.opacity <= 0) return;
  const Matrix m = view_ * model;
  const bool shaded = material.recipe >= 0 && size_t(material.recipe) < recipes_.size() && material_ < MATERIALS;
  const bool bumps = !shaded && bumpy && material.bumps >= 0 && !material.unlit;
  const Image& image = shaded && material.image < 0 ? bright_ : images_[bumps && material.image < 0 ? size_t(bumps_[size_t(material.bumps)].plain) : size_t(material.image + 1)];
  // Normals turn with the inverse of the matrix. These are its rows, but for the size,
  // whose sign matters when the matrix mirrors things.
  float side[3][3];
  cross(&model[4], &model[8], side[0]); cross(&model[8], &model[0], side[1]); cross(&model[0], &model[4], side[2]);
  const bool mirrored = dot(&model[0], side[0]) < 0;
  float to_light[3] = {-light.direction[0], -light.direction[1], -light.direction[2]};
  normalize(to_light);
  const bool shines = !shaded && shiny && material.shine >= 0 && !material.unlit, metal = shines && shines_[size_t(material.shine)].metal;
  float eye[3];
  for (int k = 0; k < 3; k++) eye[k] = -dot(&view_[k * 4], &view_[12]);
  if (bumps || shaded) {                        // which way right and up on the image go, around each corner
    grain_.assign(mesh.vertices.size(), {});
    for (size_t t = 0; t + 2 < mesh.indices.size(); t += 3) {
      const Vertex *a = &mesh.vertices[mesh.indices[t]], *b = &mesh.vertices[mesh.indices[t + 1]], *c = &mesh.vertices[mesh.indices[t + 2]];
      const float u1 = b->uv[0] - a->uv[0], v1 = b->uv[1] - a->uv[1], u2 = c->uv[0] - a->uv[0], v2 = c->uv[1] - a->uv[1], turn = u1 * v2 - u2 * v1 < 0 ? -1.f : 1.f;
      for (int k = 0; k < 3; k++) {
        const float p1 = b->position[k] - a->position[k], p2 = c->position[k] - a->position[k];
        const float right = (p1 * v2 - p2 * v1) * turn, up = (p1 * u2 - p2 * u1) * turn;      // v goes down
        for (int q = 0; q < 3; q++) { auto& g = grain_[mesh.indices[t + size_t(q)]]; g[size_t(k)] += right; g[size_t(k + 3)] += up; }
      }
    }
  }
  const Shine* gloss = bumps && shines ? &shines_[size_t(material.shine)] : nullptr;
  // The light from everywhere and the sun together, and what shines on top of that. For the machine it's always
  // in the screen's numbers, as those can be multiplied like amounts of light can
  const float brighter = std::pow(light.exposure, 1 / 2.2f);
  float around[3], direct[3];
  for (int k = 0; k < 3; k++) {
    around[k] = light.everywhere[k]; direct[k] = light.sun[k];
    if (light.added_right) { around[k] = std::pow(around[k], 2.2f); direct[k] = std::pow(light.everywhere[k] + light.sun[k], 2.2f) - around[k]; }
  }
  auto together = [&](int k, float more, float lit, float seen) {
    return light.added_right ? std::pow(std::max(0.f, light.exposure * (around[k] * more + direct[k] * lit) + std::pow(seen * brighter, 2.2f)), 1 / 2.2f)
                             : brighter * (around[k] * more + direct[k] * lit + seen);
  };
  // the light on something that faces that way, seen along d
  const float sky = .25f;                       // more of the light everywhere comes from above, so that bumps show in the shade too
  auto light_on = [&](const float* n, const float* n0, const float* d, float* out) {
    const float lit = std::max(0.f, dot(n, to_light));
    float seen[3] = {};
    if (gloss) {
      const float in = 2 * dot(d, n), r[3] = {d[0] - in * n[0], d[1] - in * n[1], d[2] - in * n[2]}, rough = std::max(.3f, gloss->roughness);
      reflected(r, rough, gloss->around, light, seen);
      if (!metal) for (int k = 0; k < 3; k++) seen[k] = std::max(0.f, seen[k] - (r[1] < 0 ? gloss->around.ground[k] : 0)) * .16f * (1 - rough);
    }
    for (int k = 0; k < 3; k++) out[k] = metal ? seen[k] * brighter : together(k, 1 + sky * (n[1] - n0[1]), lit, seen[k]);
  };
  // 128 leaves an image as it is, and everything else is a color up to 255
  float full = material.image >= 0 ? 128 : 255;
  // unless that's not enough: then a white image takes over
  const bool own_white = !shaded && wide && material.image < 0 && !bumps && !material.unlit;
  if (own_white || shaded) full = 128;
  if (shaded) {                                 // where the program is, its images and its numbers
    uint32_t b[48] = {recipes_[size_t(material.recipe)], name(image)};
    for (int k = 0; k < 3; k++) b[2 + k] = name(material.images[k] >= 0 ? images_[size_t(material.images[k] + 1)] : k ? bright_ : images_[0]);
    float c[8][4] = {{to_light[0], to_light[1], to_light[2], 0}};
    for (int k = 0; k < 3; k++) { c[1][k] = brighter * light.sun[k]; c[2][k] = brighter * light.everywhere[k]; }
    std::copy(material.numbers[0], material.numbers[0] + 20, c[3]);
    for (int k = 0; k < 32; k++) b[8 + k] = uint32_t(int32_t(std::lround(std::min(31.9f, std::max(-31.9f, c[k / 4][k % 4])) * 4096)));
    memcpy(at(materials_) + 192 * size_t(material_++), b, 192);
  }

  seen_.resize(mesh.vertices.size() * (material.both_sides ? 2 : 1));
  for (size_t i = 0; i < mesh.vertices.size(); i++) {
    const Vertex& v = mesh.vertices[i];
    const float* p = v.position;
    Corner c;
    c.x = m[0] * p[0] + m[4] * p[1] + m[8] * p[2] + m[12];
    c.y = m[1] * p[0] + m[5] * p[1] + m[9] * p[2] + m[13];
    c.z = -(m[2] * p[0] + m[6] * p[1] + m[10] * p[2] + m[14]);
    c.u = v.uv[0]; c.v = v.uv[1];
    float n[3];
    for (int k = 0; k < 3; k++) n[k] = (side[0][k] * v.normal[0] + side[1][k] * v.normal[1] + side[2][k] * v.normal[2]) * (mirrored ? -1.f : 1.f);
    normalize(n);
    const float toward = dot(n, to_light);
    if (shines && !bumps) {                     // where a ray from the eye goes from here. Both sides of a sheet send it the same way
      float d[3];
      for (int k = 0; k < 3; k++) d[k] = model[k] * p[0] + model[4 + k] * p[1] + model[8 + k] * p[2] + model[12 + k] - eye[k];
      normalize(d);
      const float in = 2 * dot(d, n), r[3] = {d[0] - in * n[0], d[1] - in * n[1], d[2] - in * n[2]};
      const float far = std::sqrt(r[0] * r[0] + r[2] * r[2] + (r[1] + 1) * (r[1] + 1));
      c.s = far > 1e-4f ? .5f + .5f * r[0] / far : 1; c.t = far > 1e-4f ? .5f + .5f * r[2] / far : .5f;
    }
    for (int back = 0; back < (material.both_sides ? 2 : 1); back++) {
      const float lit = std::max(0.f, back ? -toward : toward);
      float all[3];
      if (bumps) {
        float d[3], n0[3];
        for (int k = 0; k < 3; k++) { d[k] = model[k] * p[0] + model[4 + k] * p[1] + model[8 + k] * p[2] + model[12 + k] - eye[k]; n0[k] = back ? -n[k] : n[k]; }
        normalize(d);
        light_on(n0, n0, d, all);
        const float before = all[0] + all[1] + all[2];
        for (int way = 0; way < 2; way++) {     // try what leaning a bit does, both ways
          const float* g = &grain_[i][size_t(way * 3)];
          float w[3], change = 0;
          for (int k = 0; k < 3; k++) w[k] = model[k] * g[0] + model[4 + k] * g[1] + model[8 + k] * g[2];
          const float out = dot(w, n);
          for (int k = 0; k < 3; k++) w[k] = (w[k] - out * n[k]) * (back ? -1.f : 1.f);
          if (dot(w, w) > 0) {
            normalize(w);
            for (int s = -1; s < 2; s += 2) {
              const float lean = .35f * float(s);
              float m2[3], then[3];
              for (int k = 0; k < 3; k++) m2[k] = n0[k] + lean * w[k];
              normalize(m2); light_on(m2, n0, d, then);
              change += (then[0] + then[1] + then[2]) * float(s);
            }
            change /= .7f / std::sqrt(1 + .35f * .35f);
          }
          (way ? c.t : c.s) = std::min(3.9f, std::max(-3.9f, change / std::max(before, .05f)));
        }
      }
      // what a shadow takes away. A mirror shows other things than the sun, but it looks right if it gets darker too
      const float sun3 = (direct[0] + direct[1] + direct[2]) * lit, around3 = around[0] + around[1] + around[2];
      c.sun = material.unlit || lit <= 0 ? 0 : light.shadow >= 0 ? light.shadow * std::min(1.f, 3 * lit) : metal ? .5f * std::min(1.f, 3 * lit) : sun3 / std::max(1e-6f, sun3 + around3);
      if (light.added_right) c.sun = for_squares(c.sun);
      for (int k = 0; k < 3; k++) {
        const float l = shaded ? 1 : bumps ? all[k] : material.unlit ? 1 : metal ? brighter : together(k, 1, lit, 0);
        c.rgb[k] = std::min(255.f, full * v.color[k] * material.color[k] * l);
      }
      if (shaded) {
        float toward_eye[3];
        for (int k = 0; k < 3; k++) toward_eye[k] = eye[k] - (model[k] * p[0] + model[4 + k] * p[1] + model[8 + k] * p[2] + model[12 + k]);
        normalize(toward_eye);
        for (int k = 0; k < 3; k++) { c.more[k] = back ? -n[k] : n[k]; c.more[12 + k] = toward_eye[k]; }
        for (int way = 0; way < 2; way++) {
          const float* g = &grain_[i][size_t(way * 3)];
          float w[3];
          for (int k = 0; k < 3; k++) w[k] = model[k] * g[0] + model[4 + k] * g[1] + model[8 + k] * g[2];
          const float out = dot(w, n);
          for (int k = 0; k < 3; k++) w[k] -= out * n[k];
          if (dot(w, w) > 0) normalize(w);
          for (int k = 0; k < 3; k++) c.more[4 + 4 * way + k] = w[k];
        }
      }
      seen_[back * mesh.vertices.size() + i] = c;
    }
  }
  const uint32_t strength = uint32_t(std::min(255L, std::max(1L, std::lround(material.opacity * 256))));
  const uint32_t glass = material.blend == Material::Blend::add ? SLOPPY_ADD(strength) : material.blend == Material::Blend::mix && shaded ? SLOPPY_MIX(strength)
                         : material.opacity < 255.5f / 256 ? SLOPPY_GLASS(strength) : 0;
  for (size_t t = 0; t + 2 < mesh.indices.size(); t += 3) {
    uint32_t q[3] = {mesh.indices[t], mesh.indices[t + 1], mesh.indices[t + 2]};
    if (mirrored) std::swap(q[1], q[2]);
    // which side do we see? The volume it makes with the eye says so, also for parts behind us.
    const Corner &a = seen_[q[0]], &b = seen_[q[1]], &c = seen_[q[2]];
    const float A[3] = {a.x, a.y, -a.z}, B[3] = {b.x, b.y, -b.z}, C[3] = {c.x, c.y, -c.z};
    float bc[3]; cross(B, C, bc);
    const bool back = dot(A, bc) >= 0;
    if (back) {
      if (!material.both_sides) continue;
      std::swap(q[1], q[2]);
    }
    Corner shape[MOST];
    for (int k = 0; k < 3; k++) shape[k] = seen_[q[k] + (back ? mesh.vertices.size() : 0)];
    const int n = cut_to_view(shape, 3);
    const int own = mesh.surfaces.empty() ? 0 : mesh.surfaces[t / 3];
    if (n >= 3) put(shape, n, own_white ? bright_ : image, material, SLOPPY_SURFACE(material.ink ? uint32_t((own + shift) % 15) : 15)
                                   | glass);
  }
}

void Scene::shadow(const Mesh& mesh, const Material& material, const Matrix& model, const Ground& ground) {
  float up[3] = {ground.up[0], ground.up[1], ground.up[2]}, down[3] = {light.direction[0], light.direction[1], light.direction[2]};
  normalize(up); normalize(down);
  const float steep = -dot(up, down);
  if (steep < .02f || ground.edge.size() > 24) return;                 // the light comes from below, or along the ground
  // as dark as the ground is without the sun
  float around = 0, sun = 0;
  for (int k = 0; k < 3; k++) {
    const float a = light.everywhere[k], b = light.sun[k], power = light.added_right ? 2.2f : 1.f;
    around += std::pow(a, power); sun += (std::pow(a + b, power) - std::pow(a, power)) * steep;
  }
  float dark = (light.shadow >= 0 ? light.shadow : sun > 0 ? sun / (around + sun) : 0) * std::min(1.f, material.opacity);
  if (light.added_right) dark = for_squares(dark);
  const uint32_t opacity = uint32_t(std::min(255.f, dark * 256 + .5f));
  if (!opacity) return;

  // the ground, seen from the camera
  auto turned = [&](const float* v, float* o) { for (int k = 0; k < 3; k++) o[k] = view_[k] * v[0] + view_[4 + k] * v[1] + view_[8 + k] * v[2]; };
  auto seen = [&](const float* v, float* o) { turned(v, o); for (int k = 0; k < 3; k++) o[k] += view_[12 + k]; };
  float normal[3], place[3];
  turned(up, normal); seen(ground.point, place);
  const float away = -dot(normal, place);                              // how far the eye is above it
  if (away <= 0) return;
  // The shadow has to win from the ground it lies on, with both rounded to 1/16 pixel, and swaying. The ground's
  // depth changes evenly on screen, so this is how much a corner that's off by so many pixels can change it.
  const float change = 65535 * near_ * std::sqrt(normal[0] * normal[0] + normal[1] * normal[1]) / (away * scale_);
  const float lift = 4 + change * 1.4143f * (2 * sway + .125f);        // both ways at once
  struct Side { float n[3], at; };
  Side sides[24];
  const size_t count = ground.edge.size() < 3 ? 0 : ground.edge.size();
  for (size_t i = 0; i < count; i++) {
    const float *a = ground.edge[i].data(), *b = ground.edge[(i + 1) % count].data(), along[3] = {b[0] - a[0], b[1] - a[1], b[2] - a[2]};
    float in[3], corner[3];
    cross(up, along, in); normalize(in); turned(in, sides[i].n); seen(a, corner); sides[i].at = dot(sides[i].n, corner);
  }

  seen_.resize(mesh.vertices.size());
  for (size_t i = 0; i < mesh.vertices.size(); i++) {
    const float* p = mesh.vertices[i].position;
    float w[3], o[3];
    for (int k = 0; k < 3; k++) w[k] = model[k] * p[0] + model[4 + k] * p[1] + model[8 + k] * p[2] + model[12 + k];
    const float off[3] = {w[0] - ground.point[0], w[1] - ground.point[1], w[2] - ground.point[2]}, height = dot(off, up);
    for (int k = 0; k < 3; k++) w[k] += down[k] * height / steep;
    seen(w, o);
    seen_[i] = {o[0], o[1], -o[2], mesh.vertices[i].uv[0], mesh.vertices[i].uv[1], {height, 0, 0}};      // the height goes along until it has been cut
  }
  float ax[3]; cross(&model[4], &model[8], ax);
  const bool mirrored = dot(&model[0], ax) < 0;
  const Image& image = images_[material.cutout ? size_t(material.image + 1) : 0];
  for (size_t t = 0; t + 2 < mesh.indices.size(); t += 3) {
    uint32_t q[3] = {mesh.indices[t], mesh.indices[t + 1], mesh.indices[t + 2]};
    if (mirrored) std::swap(q[1], q[2]);
    const Corner &a = seen_[q[0]], &b = seen_[q[1]], &c = seen_[q[2]];
    // Flat on the ground and seen from above, it turns the way it does for the light. Sides that
    // face away from the light add nothing to a closed shape's shadow.
    const float ab[3] = {b.x - a.x, b.y - a.y, a.z - b.z}, ac[3] = {c.x - a.x, c.y - a.y, a.z - c.z};
    float face[3]; cross(ab, ac, face);
    if (dot(face, normal) <= 0) {
      if (!material.both_sides) continue;
      std::swap(q[1], q[2]);
    }
    Corner shape[MOST];
    for (int k = 0; k < 3; k++) shape[k] = seen_[q[k]];
    int n = cut(shape, 3, [](const Corner& s) { return s.rgb[0]; });     // what's under the ground casts none
    for (size_t i = 0; i < count; i++) n = cut(shape, n, [&](const Corner& s) { const float at[3] = {s.x, s.y, -s.z}; return dot(sides[i].n, at) - sides[i].at; });
    n = cut_to_view(shape, n);
    for (int k = 0; k < n; k++) shape[k].rgb[0] = 0;
    if (n >= 3) put(shape, n, image, material, SLOPPY_SHADOW(opacity), lift);
  }
}

void Scene::put(const Corner* shape, int n, const Image& image, const Material& material, uint32_t how, float lift) {
  // Images repeat, but a corner's place counts only up to 4095 texels. Where a triangle spans more,
  // a smaller version of the image does: that's a whole image itself.
  float u0 = shape[0].u, u1 = u0, v0 = shape[0].v, v1 = v0;
  for (int k = 1; k < n; k++) { u0 = std::min(u0, shape[k].u); u1 = std::max(u1, shape[k].u); v0 = std::min(v0, shape[k].v); v1 = std::max(v1, shape[k].v); }
  u0 = std::floor(u0); v0 = std::floor(v0);
  int less = 0;
  while (image.smaller + less < 8 && std::max(u1 - u0, v1 - v0) * float(1024 >> (image.smaller + less)) > 4095) less++;
  const float texels = float(1024 >> (image.smaller + less)) * 16;
  sloppy_corner c[MOST];
  for (int k = 0; k < n; k++) {
    const Corner& s = shape[k];
    auto place = [](float v) { return int16_t(std::lround(std::min(2047.f, std::max(-2047.f, v)) * 16)); };
    auto shade = [](float v) { return uint8_t(std::min(255.f, std::max(0.f, v)) + .5f); };
    auto texel = [&](float v) { return uint16_t(std::min(65535.f, std::max(0.f, v * texels + .5f))); };
    c[k] = {place(float(width_) / 2 + s.x / s.z * scale_), place(float(height_) / 2 - s.y / s.z * scale_),
            uint16_t(std::min(65535.f, std::max(2.f, 65535 * near_ / s.z + lift))),
            shade(s.rgb[0]), shade(s.rgb[1]), shade(s.rgb[2]), texel(s.u - u0), texel(s.v - v0)};
  }
  sloppy_look look = {0, SLOPPY_PERSPECTIVE | how, 0, 0, 0};
  look.texture = name(image, less);
  if (material.cutout) look.how |= SLOPPY_SEE_THROUGH;
  if (material.fine) look.how |= SLOPPY_FINE;
  if (image.glows) look.how |= SLOPPY_GLOW;
  // Straight down is all along the rim, so a triangle that looks there could cut across the sky. What's far enough
  // below the horizon looks the same all around, so those corners go to the side where the others are.
  float s[MOST], t_[MOST];
  const bool shaded = material.recipe >= 0 && material_ && !(how >> 16 & 1);
  const Image* bumps = !shaded && bumpy && material.bumps >= 0 && !material.unlit && !(how >> 16 & 1) ? &bumps_[size_t(material.bumps)].image : nullptr;
  if (bumps) look.light = sloppy_bumps(name(*bumps, less));
  const Shine* shine = !shaded && !bumps && shiny && material.shine >= 0 && !material.unlit && !(how >> 16 & 1) ? &shines_[size_t(material.shine)] : nullptr;
  if (shine) {
    float side_s = 0, side_t = 0;
    auto deep = [&](int k) { return std::hypot(shape[k].s - .5f, shape[k].t - .5f); };
    int kept = 0;
    for (int k = 0; k < n; k++) if (deep(k) < .42f) { side_s += shape[k].s - .5f; side_t += shape[k].t - .5f; kept++; }
    if (!kept) { side_s = shape[0].s - .5f; side_t = shape[0].t - .5f; }
    const float l = std::hypot(side_s, side_t);
    for (int k = 0; k < n; k++) {
      s[k] = shape[k].s; t_[k] = shape[k].t;
      if (deep(k) >= .42f && l > 1e-4f) { const float d = deep(k); s[k] = .5f + side_s / l * d; t_[k] = .5f + side_t / l * d; }
    }
  }
  for (int k = 1; k + 1 < n; k++) {
    if (count_ == most_) { dropped_++; continue; }
    if (bumps) {
      auto lean = [](float v) { return sloppy_lean(int(std::lround(v * 128))); };
      look.light_u = sloppy_places(lean(shape[0].s), lean(shape[k + 1].s), lean(shape[k].s)); look.light_v = sloppy_places(lean(shape[0].t), lean(shape[k + 1].t), lean(shape[k].t));
    }
    if (shine) {
      // a version of the picture with about a texel for each pixel
      const int q[3] = {0, k + 1, k};
      auto area = [](float ax, float ay, float bx, float by) { return std::abs(ax * by - ay * bx); };
      const float pixels = area(float(c[k + 1].x - c[0].x), float(c[k + 1].y - c[0].y), float(c[k].x - c[0].x), float(c[k].y - c[0].y)) / 256;
      int size = shine->image.smaller;
      float texels_in = area(s[k + 1] - s[0], t_[k + 1] - t_[0], s[k] - s[0], t_[k] - t_[0]) * float(1024 >> size) * float(1024 >> size);
      while (size < 6 && texels_in > 2 * pixels) { size++; texels_in /= 4; }
      const float wide = float(1024 >> size);
      auto place = [&](float v) { return uint32_t(std::min((wide - 1) / wide * 1024, std::max(0.f, (v - .5f / wide) * 1024 + .5f))); };
      look.light = sloppy_shine(shine->image.address + sloppy_level_start(uint32_t(shine->image.smaller), uint32_t(size - shine->image.smaller)), uint32_t(size), shine->metal);
      look.light_u = sloppy_places(place(s[q[0]]), place(s[q[1]]), place(s[q[2]])); look.light_v = sloppy_places(place(t_[q[0]]), place(t_[q[1]]), place(t_[q[2]]));
    }
    auto sunlit = [&](int q) { return uint32_t(std::min(31.f, std::max(0.f, shape[q].sun * 32 + .5f))); };
    if (!(look.how >> 8 & 255)) look.how = (look.how & 0x1ffffu) | SLOPPY_SUNLIT(sunlit(0), sunlit(k + 1), sunlit(k));
    if (shaded) {                                                    // 48 numbers of 10 bits, and the material
      uint8_t* to = at(extras_) + 64 * size_t(count_);
      uint32_t bits[17] = {};
      const int q[3] = {0, k + 1, k};
      for (int i = 0; i < 48; i++) {
        const uint64_t v = uint64_t(std::lround(std::min(1.f, std::max(-1.f, shape[q[i / 16]].more[i % 16])) * 511) & 1023) << (i * 10 % 32);
        bits[i * 10 / 32] |= uint32_t(v); bits[i * 10 / 32 + 1] |= uint32_t(v >> 32);
      }
      bits[15] = materials_ + 192 * (material_ - 1);
      memcpy(to, bits, 64);
      look.light = (extras_ + 64 * count_) | 15u; look.light_u = look.light_v = 0;
    }
    const sloppy_corner t[3] = {c[0], c[k + 1], c[k]};               // the machine wants them clockwise
    sloppy_put_look(at(list_) + 64 * size_t(count_++), 64, t, &look);
  }
}

// ------------------------------------------------------------------------- shadows from a map
uint32_t Scene::set_aside(uint32_t bytes) {
  if (end_ - free_ < bytes) return 0;
  const uint32_t to = free_;
  free_ += (bytes + 4095) & ~4095u;
  return to;
}
void* Scene::memory(uint32_t address) { return at(address); }
void Scene::begin_map(const float middle[3], float radius) { begin_map(middle, radius, start_); }
void Scene::begin_map(const float middle[3], float radius, uint32_t list) {
  list_ = list; count_ = dropped_ = 0;
  float (&a)[3][3] = map_.axis;
  for (int k = 0; k < 3; k++) { a[2][k] = -light.direction[k]; map_.middle[k] = middle[k]; }
  normalize(a[2]);
  const float up[3] = {0, std::abs(a[2][1]) < .9f ? 1.f : 0.f, std::abs(a[2][1]) < .9f ? 0.f : 1.f};
  cross(up, a[2], a[0]); normalize(a[0]); cross(a[0], a[2], a[1]);                 // down is right x towards
  map_.scale = float(std::min(width_, height_) / 2 - 2) / radius;
}
// Depth on the map goes in steps of 1/16 of its pixels too, with the middle at 32768.
void Scene::cast(const Mesh& mesh, const Material& material, const Matrix& model) {
  if (material.opacity < .5f) return;
  const Image& image = images_[material.cutout ? size_t(material.image + 1) : 0];
  seen_.resize(mesh.vertices.size());
  for (size_t i = 0; i < mesh.vertices.size(); i++) {
    const float* p = mesh.vertices[i].position;
    float w[3], at[3];
    for (int k = 0; k < 3; k++) w[k] = model[size_t(k)] * p[0] + model[size_t(4 + k)] * p[1] + model[size_t(8 + k)] * p[2] + model[size_t(12 + k)] - map_.middle[k];
    for (int k = 0; k < 3; k++) at[k] = dot(w, map_.axis[k]) * map_.scale;
    seen_[i] = {at[0], at[1], at[2], mesh.vertices[i].uv[0], mesh.vertices[i].uv[1], {0, 0, 0}};
  }
  // from a pixel's middle to where another pixel may look: half of one, and how far to the side softness goes
  const float reach = .6f + (softness ? 1.5f * float(1 << softness) / 16 : 0), side = float(width_) / 2 + 8, top = float(height_) / 2 + 8;
  // A sloping surface would shade itself, as a pixel of the map is one depth all over. So it moves away from the
  // sun by as much as it changes from there to where others look. Each corner goes by the steepest triangle in that
  // place, as others may look from there too. Only the sunny sides count, as the others get no shadow.
  const bool joined = mesh.places.size() == mesh.vertices.size();
  moves_.assign(mesh.vertices.size(), 0);
  float c[3]; cross(&model[0], &model[4], c);
  const float front = dot(c, &model[8]) < 0 ? 1.f : -1.f;
  for (size_t t = 0; t + 2 < mesh.indices.size(); t += 3) {
    Corner* shape[3];
    for (int k = 0; k < 3; k++) shape[k] = &seen_[mesh.indices[t + size_t(k)]];
    const float x1 = shape[1]->x - shape[0]->x, y1 = shape[1]->y - shape[0]->y, z1 = shape[1]->z - shape[0]->z,
                x2 = shape[2]->x - shape[0]->x, y2 = shape[2]->y - shape[0]->y, z2 = shape[2]->z - shape[0]->z, area = x1 * y2 - x2 * y1;
    if (area == 0 || (!material.both_sides && area * front < 0)) continue;
    const float slope = (std::abs(z1 * y2 - z2 * y1) + std::abs(x1 * z2 - x2 * z1)) / std::abs(area), away = std::min(16.f, slope * reach);
    for (size_t k = t; k < t + 3; k++) { float& m = moves_[joined ? mesh.places[mesh.indices[k]] : mesh.indices[k]]; m = std::max(m, away); }
  }
  for (size_t t = 0; t + 2 < mesh.indices.size(); t += 3) {
    Corner shape[MOST];
    for (size_t k = 0; k < 3; k++) { const uint32_t i = mesh.indices[t + k]; shape[k] = seen_[i]; shape[k].sun = moves_[joined ? mesh.places[i] : i]; }
    const float x1 = shape[1].x - shape[0].x, y1 = shape[1].y - shape[0].y, x2 = shape[2].x - shape[0].x, y2 = shape[2].y - shape[0].y, area = x1 * y2 - x2 * y1;
    if (area == 0) continue;
    if (!material.both_sides && area * front < 0) continue;      // the sun doesn't see backs either
    if (area < 0) std::swap(shape[1], shape[2]);
    int n = cut(shape, 3, [&](const Corner& s) { return side - s.x; });
    n = cut(shape, n, [&](const Corner& s) { return side + s.x; });
    n = cut(shape, n, [&](const Corner& s) { return top - s.y; });
    n = cut(shape, n, [&](const Corner& s) { return top + s.y; });
    if (n < 3) continue;
    float u0 = shape[0].u, v0 = shape[0].v;
    for (int k = 1; k < n; k++) { u0 = std::min(u0, shape[k].u); v0 = std::min(v0, shape[k].v); }
    u0 = std::floor(u0); v0 = std::floor(v0);
    sloppy_corner c[MOST];
    for (int k = 0; k < n; k++) {
      const Corner& s = shape[k];
      auto place = [](float v) { return int16_t(std::lround(v * 16)); };
      auto texel = [&](float v) { return uint16_t(std::min(65535.f, std::max(0.f, v * float(1024 >> image.smaller) * 16 + .5f))); };
      c[k] = {place(float(width_) / 2 + s.x), place(float(height_) / 2 + s.y), uint16_t(std::min(65535.f, std::max(1.f, 32768 + (s.z - s.sun) * 16))), 0, 0, 0, texel(s.u - u0), texel(s.v - v0)};
    }
    const sloppy_look look = {name(image), SLOPPY_NO_INK | (material.cutout ? uint32_t(SLOPPY_SEE_THROUGH) : 0u), 0, 0, 0};
    for (int k = 1; k + 1 < n; k++) {
      const sloppy_corner q[3] = {c[0], c[k], c[k + 1]};
      // what covers no pixel's middle leaves nothing
      const auto none = [](int p, int q, int r) { return (std::max({p, q, r}) + 8) >> 4 == (std::min({p, q, r}) + 7) >> 4; };
      if (none(q[0].x, q[1].x, q[2].x) || none(q[0].y, q[1].y, q[2].y)) continue;
      if (count_ == most_) { dropped_++; continue; }
      sloppy_put_look(at(list_) + 64 * size_t(count_++), 64, q, &look);
    }
  }
}
bool Scene::sun(sloppy_sun& out) const {
  // Something seen at x, y is somewhere along a line from the eye: at the distance times the line's direction. The machine's depth
  // is 65535 * near / distance.
  const float unit = map_.scale * 16, F = near_ * 65535 * unit;
  double part[3][4], most = 1;
  float eye[3];
  for (int k = 0; k < 3; k++) eye[k] = -dot(&view_[size_t(k * 4)], &view_[12]) - map_.middle[k];
  for (int k = 0; k < 3; k++) {
    float along[3];                                        // the camera's right, up and back, along this axis
    for (size_t q = 0; q < 3; q++) along[q] = view_[q] * map_.axis[k][0] + view_[4 + q] * map_.axis[k][1] + view_[8 + q] * map_.axis[k][2];
    part[k][0] = F * along[0] / scale_; part[k][1] = -F * along[1] / scale_;
    part[k][2] = part[k][0] * (.5 - width_ / 2.) + part[k][1] * (.5 - height_ / 2.) - F * along[2];
    part[k][3] = dot(eye, map_.axis[k]) * unit + (k == 0 ? float(width_) * 8 : k == 1 ? float(height_) * 8 : 32768.f);
    if (std::abs(part[k][3]) > 6e7) return false;
    most = std::max(most, std::abs(part[k][0]) * width_ + std::abs(part[k][1]) * height_ + std::abs(part[k][2]));
  }
  const int more = std::min(8, int(std::floor(std::log2(6.7e7 / most))));
  if (more < -8) return false;
  sloppy_sun_place* to[3] = {&out.right, &out.down, &out.near};
  const double times = std::pow(2., more);
  for (int k = 0; k < 3; k++) *to[k] = {int32_t(std::lround(part[k][0] * times)), int32_t(std::lround(part[k][1] * times)), int32_t(std::lround(part[k][2] * times)), int32_t(std::lround(part[k][3]))};
  out.shift = uint32_t(23 + more);
  // Depth comes in whole steps, which are larger far away. And with wobble, things aren't quite where they are drawn
  const float middle = std::sqrt(dot(eye, eye));
  out.slack = uint32_t(std::min(60000.f, 10 + 2 * sway * middle / scale_ * unit));
  out.slack_far = uint32_t(std::min(255.f, std::ceil(1.5f * F / 4194304)));
  return true;
}

}  // namespace sloppy
