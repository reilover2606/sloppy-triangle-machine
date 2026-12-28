// A fire with sparks and smoke, made of squares that face the camera. A sample of blending: flames, sparks and glows add light, smoke hides,
// and they are drawn in no special order.
#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <vector>
#include "scene.h"

class Fire {
 public:
  // before the first picture
  explicit Fire(sloppy::Scene& scene) {
    for (int kind = 0; kind < 2; kind++) {
      std::vector<uint8_t> rgba;
      for (int y = 0; y < 128; y++) for (int x = 0; x < 128; x++) {
        const float u = (float(x) - 63.5f) / 63, v = (float(y) - 63.5f) / 63, r = std::sqrt(u * u + v * v);
        float d = std::max(0.f, 1 - r);
        if (kind) d = d * d;
        else { float n = 0, a = .5f, s = 3; for (int o = 0; o < 4; o++, a *= .5f, s *= 2) n += a * noise(u * s + 9, v * s + 9, o); d = std::min(1.f, std::max(0.f, d * 2.2f + (n - .5f) * 1.7f - .25f)) * std::min(1.f, d * 4); }
        for (int k = 0; k < 4; k++) rgba.push_back(k == 3 ? 255 : uint8_t(d * 255));
      }
      puffs[kind] = scene.add_image(rgba.data(), 128, 128);
    }
    puff = scene.add_recipe(PUFF);
  }
  // At the foot of something with these bounds, t seconds in, for a camera that looks from the angle turn. After what's solid: then the
  // hidden parts of it take no time.
  void draw(sloppy::Scene& scene, const float low[3], const float high[3], float turn, float t) const {
    float middle[3], size = 0;
    for (int k = 0; k < 3; k++) { middle[k] = (low[k] + high[k]) / 2; size = std::max(size, high[k] - low[k]); }
    const float right[3] = {std::cos(turn), 0, -std::sin(turn)}, up[3] = {0, 1, 0};
    auto sprite = [&](const float p[3], float radius, float angle, int image, float hides, float strength, float r, float g, float b) {
      sloppy::Mesh m; sloppy::Material a;
      for (int k = 0; k < 4; k++) {
        const float s = k == 1 || k == 2 ? 1.f : -1.f, q = k >= 2 ? 1.f : -1.f, c = std::cos(angle), d = std::sin(angle);
        sloppy::Vertex v; v.uv[0] = (s + 1) / 2; v.uv[1] = (1 - q) / 2; v.normal[2] = 1;
        for (int i = 0; i < 3; i++) v.position[i] = p[i] + radius * ((s * c - q * d) * right[i] + (s * d + q * c) * up[i]);
        m.vertices.push_back(v);
      }
      m.indices = {0, 1, 2, 0, 2, 3};
      a.image = image; a.opacity = strength;
      // light is only added, which doesn't take a recipe. That's faster
      if (hides > 0) { a.recipe = puff; a.blend = sloppy::Material::Blend::mix; a.numbers[0][0] = hides; } else a.blend = sloppy::Material::Blend::add;
      a.unlit = a.both_sides = true; a.ink = false;
      a.color[0] = r; a.color[1] = g; a.color[2] = b;
      scene.draw(m, a, sloppy::identity());
    };
    // a fire at its foot, whose smoke goes up past it
    const float fire[3] = {middle[0] + size * .16f, low[1] + size * .06f, middle[2] + size * .1f};
    for (int i = 0; i < 26; i++) {                    // smoke
      const float age = std::fmod(t * .22f + float(i) / 26, 1.f), n = float(i) * 2.4f;
      const float p[3] = {fire[0] + size * (.05f * std::sin(n) + age * .16f * std::sin(n * 1.7f) - .28f * age * age), fire[1] + size * (.12f + age * .95f), fire[2] + size * (.05f * std::cos(n) + .15f * age * std::cos(n * 2.1f))};
      const float glow = std::max(0.f, 1 - age * 3.5f), gray = .27f + .07f * std::sin(n * 3);
      sprite(p, size * (.06f + .17f * age), n + t * .3f, puffs[0], 1, .85f * std::min(1.f, age * 8) * (1 - age) + .01f, gray + .7f * glow, gray + .28f * glow, gray * 1.15f + .05f * glow);
    }
    for (int i = 0; i < 34; i++) {                    // flames
      const float age = std::fmod(t * 1.1f + float(i) * .618f, 1.f), n = 6.28f * hash(i, 1, 1), wide = .075f * std::sqrt(hash(i, 2, 1));
      const float p[3] = {fire[0] + size * wide * (1 - age * .75f) * std::sin(n), fire[1] + size * (.02f + age * .24f), fire[2] + size * wide * (1 - age * .75f) * std::cos(n)};
      sprite(p, size * (.075f - .05f * age), n + t, puffs[0], 0, .5f * (1 - age) + .02f, 1.f, .46f - .22f * age, .12f - .09f * age);
    }
    for (int i = 0; i < 40; i++) {                    // sparks
      const float age = std::fmod(t * .45f + float(i) * .618f, 1.f), n = float(i) * 5.1f;
      const float p[3] = {fire[0] + size * age * .22f * std::sin(n + t), fire[1] + size * (.05f + age * .85f), fire[2] + size * age * .22f * std::cos(n * 1.3f)};
      sprite(p, size * .008f, 0, puffs[1], 0, 1 - age * .9f, 1.9f, 1.f, .35f);
    }
    // light around the fire, and around the lamp
    const float heart[3] = {fire[0], fire[1] + size * .1f, fire[2]}, lamp[3] = {middle[0] + size * .2f, middle[1] + size * .17f, middle[2]};
    sprite(heart, size * .42f, 0, puffs[1], 0, .5f + .05f * std::sin(t * 17), .9f, .35f, .1f);
    sprite(lamp, size * .3f, 0, puffs[1], 0, .55f, .95f, .72f, .35f);
  }

 private:
  // image0 has how thick the puff is. Its color comes from the corners, and c3.x says how much it hides: 1 for smoke, 0 for fire
  static constexpr const char* PUFF = R"(
every pixel
    tex r0, uv, image0
    mul out.xyz, color, r0.x
    mul out.w, r0.x, c3.x
  )";

  static float hash(int x, int y, int s) { uint32_t v = uint32_t(x * 1619 + y * 31337 + s * 6971); v = (v ^ v >> 13) * 0x5bd1e995u; return float((v ^ v >> 15) & 0xffff) / 65535; }
  static float noise(float x, float y, int s) {
    const int i = int(std::floor(x)), j = int(std::floor(y)); float a = x - float(i), b = y - float(j); a *= a * (3 - 2 * a); b *= b * (3 - 2 * b);
    return (hash(i, j, s) * (1 - a) + hash(i + 1, j, s) * a) * (1 - b) + (hash(i, j + 1, s) * (1 - a) + hash(i + 1, j + 1, s) * a) * b;
  }
  int puffs[2], puff;                                // soft and torn for smoke, round for light
};
