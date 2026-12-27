// Checks scene.cpp against rays. The eye is inside a box that's stretched, turned and
// often mirrored, with a repeating image, so every pixel must be covered, by the right
// side and the right part of the image. Half of the boxes are drawn from behind.
#include <algorithm>
#include <cmath>
#include <map>
#include <random>
#include <cstdio>
static std::map<uint32_t, uint32_t> registers;
#define SLOPPY_READ(m, r) ((void)(m), registers[r])
#define SLOPPY_WRITE(m, r, v) ((void)(m), registers[r] = (v))
#include "looks.h"
#include "grade.h"
#include "../sim/golden.h"
#include "../sim/settings.h"
using namespace sloppy;
static float dot(const float* a, const float* b) { return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]; }
static void cross(const float* a, const float* b, float* o) { o[0] = a[1] * b[2] - a[2] * b[1]; o[1] = a[2] * b[0] - a[0] * b[2]; o[2] = a[0] * b[1] - a[1] * b[0]; }
static void normalize(float* v) { const float l = std::sqrt(dot(v, v)); for (int k = 0; k < 3; k++) v[k] /= l; }

// Panes of glass and one solid wall, facing the eye, drawn in a random order, next to what
// light does. Returns how far off the pixels are, at worst or on average.
static double stacks(std::mt19937& rng, std::vector<uint8_t>& memory, int most, bool soft, bool worst) {
  auto F = [&](float a, float b) { return a + (b - a) * float(rng() % 100001) / 100000; };
  const int W = 64, H = 48;
  double off = 0; int counted = 0;
  for (int round = 0; round < 200; round++) {
    Scene scene(memory.data(), 0, memory.size(), W, H, 4096);
    struct Sheet { float z, opacity, color[3]; };
    std::vector<Sheet> sheets{{F(5, 20), 1, {F(0, 1), F(0, 1), F(0, 1)}}};
    for (int n = int(rng() % unsigned(most + 1)); n > 0; n--) {
      float z;                                                   // not so close to another that the machine can't tell which is in front
      do z = F(2, 24); while (std::any_of(sheets.begin(), sheets.end(), [&](const Sheet& s) { return std::abs(s.z - z) < .02f * z; }));
      sheets.push_back({z, F(.02f, .98f), {F(0, 1), F(0, 1), F(0, 1)}});
    }
    std::shuffle(sheets.begin(), sheets.end(), rng);
    scene.begin(Camera());
    for (auto& s : sheets) {
      Mesh m; Material a;
      for (int k = 0; k < 4; k++) { Vertex v; v.position[0] = k == 1 || k == 2 ? 100.f : -100.f; v.position[1] = k >= 2 ? 100.f : -100.f; v.position[2] = -s.z; v.normal[2] = 1; m.vertices.push_back(v); }
      m.indices = {0, 1, 2, 0, 2, 3}; a.unlit = true; a.opacity = s.opacity; std::copy(s.color, s.color + 3, a.color);
      scene.draw(m, a, identity());
    }
    Golden g(W, H, 2); g.memory = memory.data();
    Config config; config.budget = soft ? 64 : 0; config.soft = soft; config.textures = 1;
    for (uint32_t t = 0; t < scene.count(); t++) g.draw(triangle_at(&memory[t * 64]), config);
    const auto picture = g.finish();
    std::sort(sheets.begin(), sheets.end(), [](const Sheet& a, const Sheet& b) { return a.z > b.z; });
    float want[3] = {};
    for (auto& s : sheets) for (int k = 0; k < 3; k++) want[k] += (s.color[k] * 255 - want[k]) * s.opacity;
    for (auto& p : picture) { const uint8_t c[3] = {p.r, p.g, p.b}; for (int k = 0; k < 3; k++) { const double d = std::abs(c[k] - want[k]); off = worst ? std::max(off, d) : off + d; counted++; } }
  }
  return worst ? off : off / counted;
}

// Shadows of random triangles, some of them partly under the ground, on a square seen from anywhere above it. The
// ray from each spot on the ground to the light says whether it's in the shadow. Only the edge may be off by a pixel,
// and with corners that sway by up to 3, by 7. Returns false if anything else is.
static bool shadows(std::mt19937& rng, std::vector<uint8_t>& memory, int wobble, int& in_shadow) {
  auto F = [&](float a, float b) { return a + (b - a) * float(rng() % 100001) / 100000; };
  const int W = 200, H = 152, most = wobble ? 7 : 1;
  for (int round = 0; round < (wobble ? 400 : 150); round++) {
    Scene scene(memory.data(), 0, memory.size(), W, H, 4096);
    Material soup, plain; soup.both_sides = rng() % 2; plain.unlit = true;
    if (soup.both_sides && rng() % 2) soup.opacity = F(.3f, .9f);
    Ground ground;
    ground.up[0] = F(-.5f, .5f); ground.up[2] = F(-.5f, .5f);
    for (float& v : ground.point) v = F(-3, 3);
    float up[3] = {ground.up[0], ground.up[1], ground.up[2]}, a[3], b[3]; const float x[3] = {1, 0, 0};
    normalize(up); cross(up, x, b); normalize(b); cross(b, up, a);     // a, up, -b: right, up, back
    auto spot = [&](float u, float h, float v) { return std::array<float, 3>{ground.point[0] + a[0] * u + up[0] * h - b[0] * v, ground.point[1] + a[1] * u + up[1] * h - b[1] * v, ground.point[2] + a[2] * u + up[2] * h - b[2] * v}; };
    const float half = F(2, 6);
    Mesh floor;
    for (int k = 0; k < 4; k++) {
      Vertex v; const auto p = spot(k == 1 || k == 2 ? half : -half, 0, k >= 2 ? half : -half); std::copy(p.begin(), p.end(), v.position);
      floor.vertices.push_back(v); ground.edge.push_back(p);
    }
    // whichever way round is counterclockwise from above
    { float e[3], f[3], n[3]; for (int k = 0; k < 3; k++) { e[k] = ground.edge[1][k] - ground.edge[0][k]; f[k] = ground.edge[2][k] - ground.edge[0][k]; }
      cross(e, f, n); floor.indices = {0, 1, 2, 0, 2, 3};
      if (dot(n, up) < 0) { std::swap(ground.edge[1], ground.edge[3]); floor.indices = {0, 2, 1, 0, 3, 2}; } }
    Mesh mesh;
    const float r = wobble ? 6 : 3;                             // swaying, just one: others that nearly touch it would come apart
    for (int i = 0; i < (wobble ? 3 : 36); i++) { Vertex v; const auto p = spot(F(-r, r), F(-1, 4), F(-r, r)); std::copy(p.begin(), p.end(), v.position); mesh.vertices.push_back(v); mesh.indices.push_back(uint32_t(i)); }
    const auto sun = spot(F(-1, 1), -1, F(-1, 1));
    for (int k = 0; k < 3; k++) scene.light.direction[k] = sun[k] - ground.point[k];
    scene.light.shadow = F(.2f, .9f);
    const auto eye = spot(F(-6, 6), F(.5f, 7), F(-6, 6)), to = spot(F(-2, 2), 0, F(-2, 2));
    const Camera camera = look_at(eye.data(), to.data(), F(.5f, 1.2f), .05f);
    scene.sway = float(wobble) * 3 / 16;
    scene.begin(camera);
    const bool first = rng() % 2;
    if (first) scene.draw(floor, plain, identity());
    scene.shadow(mesh, soup, identity(), ground);
    if (!first) scene.draw(floor, plain, identity());
    Golden g(W, H, 2); g.memory = memory.data();
    Config config; config.textures = 1; config.wobble = wobble; config.phase = int(rng() % 256);
    for (uint32_t t = 0; t < scene.count(); t++) g.draw(triangle_at(&memory[t * 64]), config);
    const auto picture = g.finish();
    // what each pixel should be: 0 nothing, 1 the ground, 2 its shadow
    float down[3] = {scene.light.direction[0], scene.light.direction[1], scene.light.direction[2]}; normalize(down);
    const float pixel = std::tan(camera.field_of_view / 2) / (H / 2), high = (eye[0] - ground.point[0]) * up[0] + (eye[1] - ground.point[1]) * up[1] + (eye[2] - ground.point[2]) * up[2];
    std::vector<int> want(size_t(W) * H);
    for (int y = 0; y < H; y++) for (int px = 0; px < W; px++) {
      const float in[3] = {(px + .5f - W / 2) * pixel, -(y + .5f - H / 2) * pixel, -1}; float d[3];
      for (int k = 0; k < 3; k++) d[k] = camera.view[k * 4] * in[0] + camera.view[k * 4 + 1] * in[1] + camera.view[k * 4 + 2] * in[2];
      const float fall = -dot(d, up);
      if (fall <= 0) continue;
      float at[3], from[3]; for (int k = 0; k < 3; k++) { at[k] = eye[k] + d[k] * high / fall; from[k] = at[k] - ground.point[k]; }
      if (std::abs(dot(from, a)) > half || std::abs(dot(from, b)) > half || high / fall < .05f) continue;
      int& w = want[y * W + px]; w = 1;
      for (size_t t = 0; t < mesh.indices.size() && w == 1; t += 3) {
        const float *A = mesh.vertices[t].position, *B = mesh.vertices[t + 1].position, *C = mesh.vertices[t + 2].position;
        float e[3], f[3], s[3], n[3]; for (int k = 0; k < 3; k++) { e[k] = B[k] - A[k]; f[k] = C[k] - A[k]; s[k] = at[k] - A[k]; }
        cross(e, f, n); const float towards = -dot(n, down);
        if (towards == 0 || (towards < 0 && !soup.both_sides)) continue;
        float h[3]; const float l[3] = {-down[0], -down[1], -down[2]}; cross(l, f, h);
        const float det = dot(e, h), bu = dot(s, h) / det; float q[3]; cross(s, e, q);
        const float bv = dot(l, q) / det, far = dot(f, q) / det;
        if (bu >= 0 && bv >= 0 && bu + bv <= 1 && far > 0) w = 2;
      }
    }
    const int dark = int(std::min(255.f, scene.light.shadow * soup.opacity * 256 + .5f));
    for (int y = most; y < H - most; y++) for (int px = most; px < W - most; px++) {
      const int w = want[y * W + px]; bool edge = false;
      for (int j = -most; j <= most && !edge; j++) for (int i = -most; i <= most; i++) if (want[(y + j) * W + px + i] != w) { edge = true; break; }
      if (edge) continue;
      const Pixel& p = picture[y * W + px];
      const int once = 255 * (256 - dark) >> 8, right = w == 0 ? 0 : w == 1 ? 255 : once;
      auto wrong = [&](int X, int Y) { const Pixel& q = picture[Y * W + X]; return std::abs(q.r - right) > 2 || (w == 0 ? q.back != 256 : q.back != 0); };
      // a sliver that no ray hits can still catch a pixel here and there, but never more than its share of the dark
      int around = 0;
      for (int k = 0; k < 9; k++) around += wrong(px + k % 3 - 1, y + k / 3 - 1);
      if ((wrong(px, y) && around > 3) || (w && std::abs(p.r - 255) > 2 && std::abs(p.r - once) > 2)) {
        printf("FAILED: shadow %d at %d,%d: %d instead of %d, with a wobble of %d\n", round, px, y, p.r, right, wobble); return false; }
      in_shadow += w == 2;
    }
  }
  return true;
}

// A ball of metal, seen from all around, next to what rays from the eye see in it. How far off it is on average, and how much
// of it is badly wrong, in percent.
static void ball(std::mt19937& rng, std::vector<uint8_t>& memory, float roughness, double& average, double& bad) {
  auto F = [&](float a, float b) { return a + (b - a) * float(rng() % 100001) / 100000; };
  const int W = 200, H = 152;
  Mesh mesh;
  const int N = 32;
  for (int j = 0; j <= N; j++) for (int i = 0; i <= 2 * N; i++) {
    Vertex v; const float a = float(i) / float(N) * 3.14159265f, b = float(j) / float(N) * 3.14159265f;
    v.normal[0] = std::sin(b) * std::sin(a); v.normal[1] = std::cos(b); v.normal[2] = std::sin(b) * std::cos(a); std::copy(v.normal, v.normal + 3, v.position);
    mesh.vertices.push_back(v);
    const uint32_t at = uint32_t(j * (2 * N + 1) + i);
    if (i < 2 * N && j < N) for (uint32_t k : {at, at + 2 * N + 1, at + 2 * N + 2, at, at + 2 * N + 2, at + 1}) mesh.indices.push_back(k);
  }
  double off = 0; int counted = 0, wrong = 0;
  for (int round = 0; round < 30; round++) {
    Scene scene(memory.data(), 0, memory.size(), W, H, 8192);
    for (float& v : scene.light.direction) v = F(-1, 1);
    Material metal; metal.shine = scene.add_shine(roughness, true); metal.color[1] = .5f;
    float eye[3] = {F(-1, 1), F(-1, 1), F(-1, 1)}; const float middle[3] = {0, 0, 0};
    normalize(eye); for (float& v : eye) v *= 3.2f;
    const Camera camera = look_at(eye, middle, .7f, .1f);
    scene.begin(camera); scene.draw(mesh, metal, identity());
    Golden g(W, H, 2); g.memory = memory.data();
    Config config; config.textures = 1;
    for (uint32_t t = 0; t < scene.count(); t++) g.draw(triangle_at(&memory[t * 64]), config);
    const auto picture = g.finish();
    const float pixel = std::tan(camera.field_of_view / 2) / (H / 2);
    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) {
      const float in[3] = {(x + .5f - W / 2) * pixel, -(y + .5f - H / 2) * pixel, -1}; float d[3];
      for (int k = 0; k < 3; k++) d[k] = camera.view[k * 4] * in[0] + camera.view[k * 4 + 1] * in[1] + camera.view[k * 4 + 2] * in[2];
      normalize(d);
      const float b = dot(eye, d), under = b * b - dot(eye, eye) + 1;
      if (under < .06f) continue;                                // the very rim, where everything is squeezed together
      float n[3], r[3], want[3];
      for (int k = 0; k < 3; k++) n[k] = eye[k] + d[k] * (-b - std::sqrt(under));
      for (int k = 0; k < 3; k++) r[k] = d[k] - 2 * dot(d, n) * n[k];
      reflected(r, roughness, Surroundings(), scene.light, want);
      const Pixel& p = picture[y * W + x];
      const double e = std::abs(p.r - std::min(255.f, 255 * std::min(255.f / 128, want[0]))) + std::abs(p.g - std::min(255.f, 127.5f * std::min(255.f / 128, want[1])));
      off += e / 2; counted++; wrong += e > 80;
    }
  }
  average = off / counted; bad = 100. * wrong / counted;
}

// A flat sheet with a wavy normal map, turned every way and with its image turned and mirrored every way, next to the light
// that really falls on such waves. How far off it is on average, and how far a sheet without bumps would be.
static void waves(std::mt19937& rng, std::vector<uint8_t>& memory, bool both, double& average, double& smooth) {
  auto F = [&](float a, float b) { return a + (b - a) * float(rng() % 100001) / 100000; };
  const int W = 200, H = 152, N = 128;
  auto lean = [](float u, float v, float* n) { n[0] = .4f * std::sin(u * 6.2831853f); n[1] = .4f * std::sin(v * 12.566371f + 1); n[2] = 1; normalize(n); };
  std::vector<uint8_t> map(N * N * 4, 255);
  for (int y = 0; y < N; y++) for (int x = 0; x < N; x++) {
    float n[3]; lean((float(x) + .5f) / N, (float(y) + .5f) / N, n);
    for (int k = 0; k < 3; k++) map[size_t(y * N + x) * 4 + size_t(k)] = uint8_t((n[k] + 1) * 127.5f + .5f);
  }
  double off = 0, off2 = 0; int counted = 0;
  for (int round = 0; round < 120; round++) {
    Scene scene(memory.data(), 0, memory.size(), W, H, 8192);
    Material m; m.bumps = scene.add_bumps(map.data(), N, N); m.both_sides = both;
    for (int k = 0; k < 3; k++) { m.color[k] = .6f; scene.light.sun[k] = .8f; scene.light.everywhere[k] = .3f; }
    // the sheet: its middle, two sides at right angles, and where its image goes
    float a[3] = {F(-1, 1), F(-1, 1), F(-1, 1)}, b[3], n[3], h[3] = {F(-1, 1), F(-1, 1), F(-1, 1)};
    normalize(a); cross(a, h, n); normalize(n); cross(n, a, b);
    const float turn = F(0, 6.28f), way = rng() % 2 ? 1.f : -1.f, big = F(.7f, 1.5f), co = std::cos(turn) * big, si = std::sin(turn) * big, flip = rng() % 2 ? 1.f : -1.f;
    auto image = [&](float x, float y, float* uv) { uv[0] = 5 + co * x + si * y; uv[1] = 5 + way * (co * y - si * x); };
    Mesh mesh;
    for (int k = 0; k < 4; k++) {
      Vertex v; const float x = k == 1 || k == 2 ? 1.f : -1.f, y = k >= 2 ? 1.f : -1.f;
      v.position[0] = x * flip; v.position[1] = y; v.normal[2] = 1; image(x, y, v.uv); mesh.vertices.push_back(v);
    }
    mesh.indices = flip > 0 ? std::vector<uint32_t>{0, 1, 2, 0, 2, 3} : std::vector<uint32_t>{0, 2, 1, 0, 3, 2};      // the model's matrix mirrors it back
    Matrix model = identity();
    for (int k = 0; k < 3; k++) { model[size_t(k)] = a[k] * flip; model[size_t(4 + k)] = b[k]; model[size_t(8 + k)] = n[k]; }
    const float side = both && rng() % 2 ? -1.f : 1.f;
    float eye[3], to_light[3];
    for (int k = 0; k < 3; k++) { eye[k] = 2.6f * (n[k] * side + F(-.4f, .4f)); to_light[k] = n[k] * side + F(-.8f, .8f); }
    normalize(to_light);
    for (int k = 0; k < 3; k++) scene.light.direction[k] = -to_light[k];
    const float middle[3] = {0, 0, 0};
    const Camera camera = look_at(eye, middle, .7f, .1f);
    std::vector<Pixel> picture[2];
    for (int with = 0; with < 2; with++) {
      scene.bumpy = with; scene.begin(camera); scene.draw(mesh, m, model);
      Golden g(W, H, 2); g.memory = memory.data();
      Config config; config.textures = 1; config.smooth = true;
      for (uint32_t t = 0; t < scene.count(); t++) g.draw(triangle_at(&memory[scene.list_address() + t * 64]), config);
      picture[with] = g.finish();
    }
    const float pixel = std::tan(camera.field_of_view / 2) / (H / 2);
    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) {
      const float in[3] = {(float(x) + .5f - W / 2) * pixel, -(float(y) + .5f - H / 2) * pixel, -1}; float d[3], hit[3], to[3], l[3], uv[2];
      for (int k = 0; k < 3; k++) d[k] = camera.view[size_t(k * 4)] * in[0] + camera.view[size_t(k * 4 + 1)] * in[1] + camera.view[size_t(k * 4 + 2)] * in[2];
      const float far = -dot(eye, n) / dot(d, n);
      for (int k = 0; k < 3; k++) hit[k] = eye[k] + far * d[k];
      const float X = dot(hit, a), Y = dot(hit, b);
      if (std::abs(X) > .97f || std::abs(Y) > .97f) continue;
      image(X, Y, uv); lean(uv[0], uv[1], l);
      // right on the image is (co, si) on the sheet, and up is (way * si, -way * co)
      for (int k = 0; k < 3; k++)
        to[k] = side * (l[2] * n[k] + (l[0] * (co * a[k] + si * b[k]) + l[1] * (way * si * a[k] - way * co * b[k])) / big);
      const float want = 255 * .6f * (.3f * (1 + .25f * (to[1] - side * n[1])) + .8f * std::max(0.f, dot(to, to_light)));
      off += std::abs(float(picture[1][size_t(y * W + x)].g) - want); off2 += std::abs(float(picture[0][size_t(y * W + x)].g) - want); counted++;
    }
  }
  average = off / counted; smooth = off2 / counted;
}

// Shadows from a map: boxes floating every which way, lit from anywhere. Rays to the sun say which pixels must be
// dark and which must not. That leaves out the edges, by a few of the map's pixels, and what is nearly touching.
static bool mapped(std::mt19937& rng, std::vector<uint8_t>& memory, int& lit, int& dark, int& odd) {
  auto F = [&](float a, float b) { return a + (b - a) * float(rng() % 100001) / 100000; };
  const int W = 320, H = 240;
  for (int round = 0; round < 60; round++) {
    Scene scene(memory.data(), 0, memory.size(), W, H, 4096);
    const uint32_t map = scene.set_aside((W + 63) / 64 * 256 * (H + 63) / 64 * 64);
    scene.softness = round % 5;
    const bool added = round % 2; scene.light.added_right = added;
    float to_sun[3] = {F(-1, 1), F(-1, 1), F(-1, 1)}; normalize(to_sun);
    for (int k = 0; k < 3; k++) { scene.light.direction[k] = -to_sun[k]; scene.light.sun[k] = .7f; scene.light.everywhere[k] = .25f; }
    Material material; for (float& c : material.color) c = .9f;
    struct Box { float axis[3][3], half[3], at[3]; Mesh mesh; };
    std::vector<Box> boxes(6);
    for (Box& b : boxes) {
      const float h[3] = {F(-1, 1), F(-1, 1), F(-1, 1)};
      for (int k = 0; k < 3; k++) { b.axis[0][k] = F(-1, 1); b.half[k] = F(.1f, .9f); b.at[k] = F(-1, 1); }
      normalize(b.axis[0]); cross(b.axis[0], h, b.axis[1]); normalize(b.axis[1]); cross(b.axis[0], b.axis[1], b.axis[2]);
      for (int side = 0; side < 6; side++) {
        const int a = side / 2, c = (a + 1) % 3, d = (a + 2) % 3; const float s = side % 2 ? 1.f : -1.f;
        const uint32_t first = uint32_t(b.mesh.vertices.size());
        for (int q = 0; q < 4; q++) {
          Vertex v; float to[3];
          to[a] = s * b.half[a]; to[c] = (q == 1 || q == 2 ? 1.f : -1.f) * b.half[c]; to[d] = (q >= 2 ? 1.f : -1.f) * b.half[d];
          // always in the same order, so that three sides agree on their corner to the last digit
          for (int k = 0; k < 3; k++) { v.position[k] = b.at[k] + to[0] * b.axis[0][k] + to[1] * b.axis[1][k] + to[2] * b.axis[2][k]; v.normal[k] = s * b.axis[a][k]; }
          b.mesh.vertices.push_back(v);
        }
        for (int q : {0, 1, 2, 0, 2, 3}) b.mesh.indices.push_back(first + uint32_t(s > 0 ? q : (4 - q) % 4));
      }
      number_surfaces(b.mesh);
    }
    auto draw = [&](const Config& c) {
      Golden g(W, H, 2); g.memory = memory.data();
      for (uint32_t t = 0; t < scene.count(); t++) g.draw(triangle_at(&memory[scene.list_address() + t * 64]), c);
      return g;
    };
    auto now = [&] { Config c = settings_in([](uint32_t r) { return registers[r]; }); c.wide = c.squares = added && !c.sun.map; return c; };
    const float middle[3] = {0, 0, 0}, radius = 2.8f;
    scene.begin_map(middle, radius);
    for (Box& b : boxes) scene.cast(b.mesh, material, identity());
    sloppy::apply_map(nullptr, scene, map); draw(now()).write(&memory[map]);
    float eye[3] = {F(-1, 1), F(-1, 1), F(-1, 1)}; normalize(eye);
    for (float& v : eye) v *= 5;
    const Camera camera = look_at(eye, middle, F(.4f, .8f), F(.02f, .5f));
    std::vector<Pixel> picture[3];                           // without shadows, with them, and all in the dark
    for (int kind = 0; kind < 3; kind++) {
      if (kind == 2) for (float& v : scene.light.sun) v = 0;
      scene.begin(camera);
      for (Box& b : boxes) scene.draw(b.mesh, material, identity());
      sloppy_map(nullptr, 0);
      if (kind == 1 && !sloppy::apply_shadows(nullptr, scene, map)) { printf("FAILED: the numbers for the shadows don't fit\n"); return false; }
      picture[kind] = draw(now()).finish();
    }
    // where a ray is in a box: from t0 to t1, and which side it came in by
    auto through = [](const Box& b, const float* from, const float* d, float& t0, float& t1, int& side) {
      t0 = -1e9f; t1 = 1e9f; side = -1;
      for (int k = 0; k < 3; k++) {
        const float r[3] = {from[0] - b.at[0], from[1] - b.at[1], from[2] - b.at[2]}, o = dot(r, b.axis[k]), v = dot(d, b.axis[k]);
        if (std::abs(v) < 1e-7f) { if (std::abs(o) > b.half[k]) return false; continue; }
        const float in = (-b.half[k] * (v > 0 ? 1.f : -1.f) - o) / v, out = (b.half[k] * (v > 0 ? 1.f : -1.f) - o) / v;
        if (in > t0) { t0 = in; side = k * 2 + (v < 0); }
        t1 = std::min(t1, out);
      }
      return t0 < t1;
    };
    const float pixel = std::tan(camera.field_of_view / 2) / (H / 2), texel = radius / (H / 2 - 2);
    float right[3], down[3];
    { const float any[3] = {.3f, .5f, .8f}; cross(any, to_sun, right); normalize(right); cross(to_sun, right, down); }
    std::vector<int> what(size_t(W * H), -1); std::vector<float> where(size_t(W * H) * 3);
    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) {
      const float in[3] = {(float(x) + .5f - W / 2) * pixel, -(float(y) + .5f - H / 2) * pixel, -1}; float d[3], best = 1e9f, t0, t1; int side;
      for (int k = 0; k < 3; k++) d[k] = camera.view[size_t(k * 4)] * in[0] + camera.view[size_t(k * 4 + 1)] * in[1] + camera.view[size_t(k * 4 + 2)] * in[2];
      for (size_t b = 0; b < boxes.size(); b++) if (through(boxes[b], eye, d, t0, t1, side) && t0 < best) { best = t0; what[size_t(y * W + x)] = int(b) * 6 + side; }
      for (int k = 0; k < 3; k++) where[size_t(y * W + x) * 3 + size_t(k)] = eye[k] + best * d[k];
    }
    int wrong = 0, here = 0;
    for (int y = 1; y + 1 < H; y++) for (int x = 1; x + 1 < W; x++) {
      const size_t p = size_t(y * W + x);
      if (what[p] < 0) continue;
      bool same = true;
      for (int v = -1; v <= 1; v++) for (int u = -1; u <= 1; u++) same = same && what[p + size_t(v * W + u)] == what[p];
      if (!same) continue;
      const Box& own = boxes[size_t(what[p] / 6)]; const int a = what[p] % 6 / 2;
      const float s = what[p] % 2 ? 1.f : -1.f, facing = s * dot(own.axis[a], to_sun);
      if (facing > 0 && facing < .2f) continue;
      int yes = 0, no = 0, unsure = 0;
      if (facing > 0) for (int v = -2; v <= 2; v++) for (int u = -2; u <= 2; u++) {
        // to the side as the sun sees it, but on the same side of the box
        float from[3], t0, t1; int side; bool blocked = false, maybe = false;
        for (int k = 0; k < 3; k++) from[k] = where[p * 3 + size_t(k)] + 2 * texel * (float(u) * right[k] + float(v) * down[k]);
        const float r[3] = {from[0] - own.at[0], from[1] - own.at[1], from[2] - own.at[2]}, up = (own.half[a] - s * dot(r, own.axis[a])) / facing;
        for (int k = 0; k < 3; k++) from[k] += up * to_sun[k];
        for (const Box& b : boxes) if (&b != &own && through(b, from, to_sun, t0, t1, side) && t1 > -texel) (t1 > 10 * texel ? blocked : maybe) = true;
        if (blocked) yes++; else if (maybe) unsure++; else no++;
      }
      if (unsure || (yes && no)) continue;
      const Pixel& is = picture[1][p]; const Pixel& want = picture[yes ? 2 : 0][p];
      (yes ? dark : lit)++; here++;
      if (std::abs(is.r - want.r) > (yes ? 6 : 0)) wrong++;
    }
    odd += wrong;                          // where boxes go through each other, which share no corners: see number_surfaces
    if (wrong * 1000 > here) { printf("FAILED: scene %d, softness %d: %d of %d pixels should be dark and aren't, or the other way around\n", round, scene.softness, wrong, here); return false; }
  }
  return true;
}

// Oklab against its author's numbers, what grading must leave alone, and how far the table is off.
static bool colors(std::mt19937& rng) {
  auto F = [&](float a, float b) { return a + (b - a) * float(rng() % 100001) / 100000; };
  static const float known[4][6] = {{1, 1, 1, 1, 0, 0}, {1, 0, 0, .627955f, .224863f, .125846f}, {0, 1, 0, .866440f, -.233888f, .179498f}, {0, 0, 1, .452014f, -.032457f, -.311528f}};
  for (auto& k : known) {
    float lab[3], back[3];
    to_oklab(k, lab); from_oklab(lab, back);
    for (int i = 0; i < 3; i++) if (std::abs(lab[i] - k[3 + i]) > 1e-4f || std::abs(back[i] - k[i]) > 1e-4f) { printf("FAILED: Oklab is wrong\n"); return false; }
  }
  auto hue_of = [](const float* screen, float* lab) { float l[3]; for (int k = 0; k < 3; k++) l[k] = to_light(screen[k]); to_oklab(l, lab); return std::atan2(lab[2], lab[1]) * 57.29578f; };
  Grade none; none.white = 1;
  Grade rolled;                                 // nothing but room for what's brighter than white
  double turned = 0;
  for (int i = 0; i < 100000; i++) {
    const float in[3] = {F(0, 1), F(0, 1), F(0, 1)}, bright[3] = {F(0, 2), F(0, 2), F(0, 2)}; float out[3], a[3], b[3];
    graded(none, in, out);
    for (int k = 0; k < 3; k++) if (std::abs(out[k] - in[k]) > .002f) { printf("FAILED: a grade that does nothing changes %.3f to %.3f\n", in[k], out[k]); return false; }
    graded(rolled, bright, out);
    const float before = hue_of(bright, a), after = hue_of(out, b);
    if (std::hypot(b[1], b[2]) > .03f) turned = std::max(turned, double(std::abs(std::remainder(before - after, 360.f))));
  }
  if (turned > 1.5) { printf("FAILED: making a color fit turns its hue by %.1f degrees\n", turned); return false; }
  printf("Oklab: as published, and no hue turns by more than %.1f degrees when it's made to fit\n", turned);
  Grade sample; sample.chroma = 1.25f; sample.contrast = 1.12f; sample.turns = {{255, -12, 50}};
  Grade narrow = sample; narrow.turns = {{142, 30, 20}};
  const Grade* grades[3] = {&rolled, &sample, &narrow};
  const char* names[3] = {"brightness only", "sample grade", "a narrow turn of greens"};
  for (int g = 0; g < 3; g++) for (int points : {17, 33}) {
    ColorTable t; t.make(*grades[g], points);
    double sum = 0; int count = 0; std::vector<int> off;
    for (int i = 0; i < 200000; i++) {
      // most colors in a picture aren't very colorful, and few are brighter than white
      const float l = F(0, 1.15f), c = i % 2 ? .25f : 1.f; int in[3]; float at[3], want[3]; uint8_t got[3];
      for (int k = 0; k < 3; k++) { in[k] = int(std::min(1.f, std::max(0.f, l + F(-c, c) * std::min(l, .5f))) * 510 * (i % 8 ? 1.f : 1.6f)); at[k] = float(in[k]) / 510; }
      graded(*grades[g], at, want); t.look(in, got);
      int worst = 0;
      for (int k = 0; k < 3; k++) { const int d = int(std::lround(std::abs(want[k] * 255 - float(got[k])))); worst = std::max(worst, d); sum += d; count++; }
      off.push_back(worst);
    }
    std::sort(off.begin(), off.end());
    const double average = sum / count; const int most = off[off.size() * 99 / 100];
    printf("a table of %d points, %s: %.2f of 255 off on average, 99%% of colors within %d, at worst %d\n", points, names[g], average, most, off.back());
    if (average > 3) { printf("FAILED: that's too much\n"); return false; }
  }
  return true;
}

int main() {
  std::mt19937 rng(7);
  auto F = [&](float a, float b) { return a + (b - a) * float(rng() % 100001) / 100000; };
  const int W = 320, H = 240;
  std::vector<uint8_t> memory(64u << 20);
  double worst = 0; int tried = 0;
  for (int round = 0; round < 300; round++) {
    Scene scene(memory.data(), 0, memory.size(), W, H, 4096);
    std::vector<uint8_t> image(64 * 64 * 4);                    // red across, green down, in triangle waves: no jumps
    for (int y = 0; y < 64; y++) for (int x = 0; x < 64; x++) {
      uint8_t* p = &image[(size_t(y) * 64 + x) * 4];
      p[0] = uint8_t(8 * std::min(x, 63 - x)); p[1] = uint8_t(8 * std::min(y, 63 - y)); p[2] = 0; p[3] = 255;
    }
    Material material; material.image = scene.add_image(image.data(), 64, 64); material.unlit = true;
    material.both_sides = rng() % 2;
    // the box: x, y, z from -1 to 1, seen from inside, or both sides but wound for the outside
    const float repeats = F(1, 90), start = F(-300, 300);
    Mesh box;
    for (int side = 0; side < 6; side++) {
      const int a = side / 2, b = (a + 1) % 3, c = (a + 2) % 3; const float s = side % 2 ? 1.f : -1.f;
      const uint32_t first = uint32_t(box.vertices.size());
      for (int k = 0; k < 4; k++) {
        Vertex v; const float p = k == 1 || k == 2 ? 1.f : -1.f, q = k >= 2 ? 1.f : -1.f;
        v.position[a] = s; v.position[b] = p; v.position[c] = q; v.uv[0] = start + (p + 1) / 2 * repeats; v.uv[1] = start + (q + 1) / 2 * repeats;
        box.vertices.push_back(v);
      }
      const bool outward = (side % 2 == 1) != !material.both_sides;
      for (int k : {0, 1, 2, 0, 2, 3}) box.indices.push_back(first + uint32_t(outward ? k : (4 - k) % 4));
    }
    number_surfaces(box);
    for (int t = 0; t < 12; t++) if (box.surfaces[t] != box.surfaces[t / 2 * 2]) { printf("FAILED: a flat side has two surface numbers\n"); return 1; }
    Matrix model = identity();
    for (int i = 0; i < 12; i++) if (i % 4 != 3) model[i] = F(-3, 3) + (i % 5 == 0 ? (rng() % 2 ? 6.f : -6.f) : 0);
    for (int i = 0; i < 3; i++) model[12 + i] = F(-5, 5);
    float inside[3], eye[3], to[3];
    for (float& v : inside) v = F(-.9f, .9f);
    for (int k = 0; k < 3; k++) { eye[k] = model[12 + k] + model[k] * inside[0] + model[4 + k] * inside[1] + model[8 + k] * inside[2]; to[k] = eye[k] + F(-1, 1); }
    const Camera camera = look_at(eye, to, F(.4f, 1.6f), .01f);
    scene.begin(camera); scene.draw(box, material, model);
    if (scene.dropped()) { printf("FAILED: triangles were dropped\n"); return 1; }
    Golden g(W, H, 2); g.memory = memory.data();
    Config config; config.budget = 0; config.textures = 1; config.smooth = true;
    for (uint32_t t = 0; t < scene.count(); t++) g.draw(triangle_at(&memory[t * 64]), config);
    const auto picture = g.finish();
    // the ray through each pixel, in the box's own coordinates
    const Matrix m = camera.view * model;
    const float* A = &m[0]; const float* B = &m[4]; const float* C = &m[8];
    const float bc[3] = {B[1] * C[2] - B[2] * C[1], B[2] * C[0] - B[0] * C[2], B[0] * C[1] - B[1] * C[0]}, ca[3] = {C[1] * A[2] - C[2] * A[1], C[2] * A[0] - C[0] * A[2], C[0] * A[1] - C[1] * A[0]},
                ab[3] = {A[1] * B[2] - A[2] * B[1], A[2] * B[0] - A[0] * B[2], A[0] * B[1] - A[1] * B[0]};
    const float whole = A[0] * bc[0] + A[1] * bc[1] + A[2] * bc[2], pixel = std::tan(camera.field_of_view / 2) / (H / 2);
    if (std::abs(whole) < 60) continue;                         // nearly flat
    tried++;
    int holes = 0; double off = 0; int counted = 0;
    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) {
      const Pixel& p = picture[y * W + x];
      if (p.back) holes++;
      const float d[3] = {(x + .5f - W / 2) * pixel, -(y + .5f - H / 2) * pixel, -1};
      float in[3]; const float* row[3] = {bc, ca, ab};
      for (int k = 0; k < 3; k++) in[k] = (row[k][0] * d[0] + row[k][1] * d[1] + row[k][2] * d[2]) / whole;
      float near = 1e30f; int axis = 0;
      for (int k = 0; k < 3; k++) if (in[k] != 0) { const float t = ((in[k] > 0 ? 1 : -1) - inside[k]) / in[k]; if (t < near) { near = t; axis = k; } }
      const float u = start + (inside[(axis + 1) % 3] + near * in[(axis + 1) % 3] + 1) / 2 * repeats, v = start + (inside[(axis + 2) % 3] + near * in[(axis + 2) % 3] + 1) / 2 * repeats;
      auto wave = [](float w) { w -= std::floor(w); return 8 * 63 * std::min(w, 1 - w); };
      // only where the image is spread out enough to compare
      const float spread = repeats * near * pixel / std::sqrt(std::min({A[0] * A[0] + A[1] * A[1] + A[2] * A[2], B[0] * B[0] + B[1] * B[1] + B[2] * B[2], C[0] * C[0] + C[1] * C[1] + C[2] * C[2]}));
      if (spread > .01f) continue;
      off += std::abs(p.r - wave(u)) + std::abs(p.g - wave(v)); counted += 2;
    }
    const double average = counted > 2000 ? off / counted : 0;
    worst = std::max(worst, average);
    if (holes || average > 12) { printf("FAILED: box %d: %d pixels show through, colors are off by %.1f on average (both sides: %d)\n", round, holes, average, material.both_sides); return 1; }
  }
  int in_shadow = 0;
  if (!shadows(rng, memory, 0, in_shadow) || !shadows(rng, memory, 15, in_shadow)) return 1;
  printf("shadows: 550 as rays say, none twice as dark, %d shadowed pixels\n", in_shadow);
  int lit = 0, dark = 0, odd = 0;
  if (!mapped(rng, memory, lit, dark, odd)) return 1;
  printf("shadows from a map: %d pixels are in the sun and %d aren't, as rays say, except %d\n", lit, dark, odd);
  if (!colors(rng)) return 1;
  for (float roughness : {.08f, .3f, .5f, .8f}) {
    double average, bad;
    ball(rng, memory, roughness, average, bad);
    printf("a metal ball with roughness %.2f: %.1f of 255 off on average, %.1f%% of it by more than 40\n", roughness, average, bad);
    if (average > 6 || bad > 4) { printf("FAILED: it doesn't look like what rays see\n"); return 1; }
  }
  for (bool both : {false, true}) {
    double average, smooth;
    waves(rng, memory, both, average, smooth);
    printf("waves on a flat sheet%s: %.1f of 255 off on average, %.1f without bumps\n", both ? ", from both sides" : "", average, smooth);
    if (average > 5) { printf("FAILED: the light doesn't fall on them as it should\n"); return 1; }
  }
  // With soft edges on, the seams of the wall's own triangles need layers too: so only one pane is sure to be right.
  for (bool soft : {false, true}) {
    const int sure = soft ? 1 : 2;
    const double off = stacks(rng, memory, sure, soft, true);
    if (off > 4) { printf("FAILED: %d panes of glass are off by %.1f\n", sure, off); return 1; }
    printf("glass%s: up to %d in a row, no color off by more than %.1f of 255. On average, up to two: %.2f, four: %.1f, six: %.1f\n", soft ? " with soft edges on" : "", sure, off,
           stacks(rng, memory, 2, soft, false), stacks(rng, memory, 4, soft, false), stacks(rng, memory, 6, soft, false));
  }
  printf("PASSED: %d boxes from inside, nothing shows through, colors at most %.1f of 255 off on average\n", tried, worst);
}
