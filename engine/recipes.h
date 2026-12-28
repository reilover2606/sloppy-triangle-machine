// Ready-made recipes: see recipe.h. The first few do what the machine's own circuits do, which shows what those would cost as programs.
#pragma once
#include <string>
#include "recipe.h"

namespace sloppy {

// What a triangle's look says it should be, as a recipe. The corners bring in0: for shine the place on its picture, for bumps a quarter of how much lighter it gets by
// leaning right and up, and a 1. image1 is the picture that light, shine or bumps come from.
enum class Lit { plain, metal, gloss, bumps };
inline std::string as_recipe(Lit lit, bool glows, bool holes, bool squares) {
  std::string s = "every pixel\n tex r0, uv, image0\n";
  if (holes) s += " kill r0.w, .25\n";
  const std::string to = glows ? "r2" : "out";
  if (lit == Lit::plain) s += " mul " + to + ".xyz, r0, color\n";
  else {
    s += lit == Lit::bumps ? " tex r1, uv, image1\n" : " tex r1, in0, image1\n";
    s += " mul r2.xyz, r0, color\n";
    if (lit == Lit::metal) s += " mul.x2 " + to + ".xyz, r2, r1\n";
    if (lit == Lit::gloss && !squares) s += " add " + to + ".xyz, r2, r1\n";
    if (lit == Lit::gloss && squares) s += " max r3.xyz, r2, r1\n min r2.xyz, r2, r1\n mul r4.xyz, r3, .875\n mad r4.xyz, r2, .5, r4\n max " + to + ".xyz, r3, r4\n";      // about the root of both squares together
    if (lit == Lit::bumps) s += " add.x4 r1.xy, r1, -.502\n dp3.sat r1.w, r1, in0\n mul.x2 " + to + ".xyz, r2, r1.w\n";
  }
  if (glows) s += " ge r3.w, r0.w, .75\n mix out.xyz, r0, r2, r3.w\n mul out.w, color.w, r3.w\n";       // what glows gets no light, and no shadow
  return s;
}

// The ones below are for Scene::add_program, which says what they get.
//
// Metal and other things in one, with bumps, sharp or blurred reflections and how rough it is, all from pixel to pixel. The machine's own circuit can
// only have either bumps or reflections, and metal only by the triangle.
// The material's numbers for it and the next one: c3 to c5. Some are there twice, or already multiplied, which saves steps.
inline void metal_numbers(float numbers[5][4], float rough, float metal, float bumps = 1) {
  const float all[3][4] = {{rough, metal, bumps, -.502f * bumps}, {-rough, rough, metal, -metal}, {1, 0, 0, 1}};
  for (int i = 0; i < 12; i++) numbers[i / 4][i % 4] = all[i / 4][i % 4];
}
static const char* const EVERYTHING = R"(
define normal in0
define right in1
define up in2
define view in3          ; towards the eye
define sunward c0
define sun c1
define around c2
define kind c3           ; see metal_numbers
define parts c4
define whole c5
every pixel
  tex r0, uv, image0     ; the color
  tex r1, uv, image1     ; bumps
  tex r2, uv, image2     ; y: rough, z: metal
  mad r2, r2.yyzz, parts, whole      ; how smooth, rough, metal, and not metal
  mad.x2 r1.xy, r1, kind.z, kind.w
  mad r3.xyz, right, r1.x, normal
  mad r3.xyz, up, r1.y, r3
  dp3 r3.w, r3, r3
  rsq r3.w, r3.w
  mul r3.xyz, r3, r3.w
  dp3.x2 r3.w, r3, view
  mad r4.xyz, r3, r3.w, -view        ; where a ray from the eye goes from here
  add.x2 r4.w, r4.y, 1
  rsq r4.w, r4.w
  mul r4.xy, r4.xzxx, r4.w
  mul r4.z, r2.y, 6
  tex r5, r4, image3     ; what's there, blurred if it's rough
  dp3.sat r4.w, r3, sunward
  mad r6.xyz, sun, r4.w, around
  mad.sat r3.w, r3.w, -.5, 1         ; glossier seen from the side
  mul r3.w, r3.w, r3.w
  mul r3.w, r3.w, r3.w
  mad.half r3.w, r3.w, r2.x, .08
  mul r1.xyz, r0, color
  mix r7.xyz, r3.w, r1, r2.z          ; metal reflects in its own color
  mul r1.xyz, r1, r2.w
  mul.x2 r5.xyz, r5, r7
  mad r1.xyz, r1, r6, r5
  ge r1.w, r0.w, .75                  ; what glows gets no light, and no shadow
  mix out.xyz, r0, r1, r1.w
  mul out.w, color.w, r1.w
)";
// The same, but the light and the reflection only once for each block, and the color for every pixel
static const char* const EVERYTHING_SLOPPIER = R"(
define normal in0
define right in1
define up in2
define view in3
define sunward c0
define sun c1
define around c2
define kind c3
define parts c4
define whole c5
every block
  tex r1, uv, image1
  tex r2, uv, image2
  mad r2, r2.yyzz, parts, whole      ; how smooth, rough, metal, and not metal
  mad.x2 r1.xy, r1, kind.z, kind.w
  mad r3.xyz, right, r1.x, normal
  mad r3.xyz, up, r1.y, r3
  dp3 r3.w, r3, r3
  rsq r3.w, r3.w
  mul r3.xyz, r3, r3.w
  dp3.x2 r3.w, r3, view
  mad r4.xyz, r3, r3.w, -view
  add.x2 r4.w, r4.y, 1
  rsq r4.w, r4.w
  mul r4.xy, r4.xzxx, r4.w
  mul r4.z, r2.y, 6
  tex r5, r4, image3
  dp3.sat r4.w, r3, sunward
  mad r6.xyz, sun, r4.w, around
  mad.sat r3.w, r3.w, -.5, 1
  mul r3.w, r3.w, r3.w
  mul r3.w, r3.w, r3.w
  mad.half r3.w, r3.w, r2.x, .08
  mul.half r6.xyz, r6, r2.w           ; light for what isn't metal
  mad.x2 r6.xyz, r5, r2.z, r6         ; and what metal reflects, in its own color
  mul r3.w, r3.w, r2.w
  mul.x2 r5.xyz, r5, r3.w             ; gloss, in white
every pixel
  tex r0, uv, image0
  mul r1.xyz, r0, color
  mad r1.xyz, r1, r6, r5
  ge r1.w, r0.w, .75
  mix out.xyz, r0, r1, r1.w
  mul out.w, color.w, r1.w
)";
// A drawing: hatched where it's dark, crosswise where it's darker still, on paper with a hint of the color
static const char* const HATCHED = R"(
define sunward c0
every pixel
  tex r0, uv, image0
  tex r1, uv, image1
  add.x2 r1.xy, r1, -.502
  mad r3.xyz, in1, r1.x, in0
  mad r3.xyz, in2, r1.y, r3
  dp3 r1.w, r3, sunward
  mul r0.xyz, r0, color
  dp3 r0.w, r0, (.3 .5 .2)
  mad.half r3.xy, r1.w, -.75, (.89 .29 0)
  mad r3.xy, r0.w, -.45, r3           ; how wide the lines are: more where it should look dark
  frc.x2 r4.xy, pos                   ; or it would get past 32
  mad.x4 r2.xy, r4.y, (1 -1 0), r4.x  ; stripes one way, 5 or 6 pixels apart, and the other
  frc r2.xy, r2
  add r2.xy, r2, -.5
  max.x2 r2.xy, r2, -r2               ; 0 in the middle of a line, 1 between two
  add.x4 r2.xy, r2, -r3               ; 4 times, for a soft edge
  min.sat r2.x, r2.x, r2.y
  mix r4.xyz, (.95 .91 .82), r0, .35
  mix out.xyz, (.13 .1 .12), r4, r2.x
  mov out.w, 0
)";

// Styles: looks that don't care where the light comes from. style_recipe puts one after a beginning that leaves
//   r0 the surface's own color, r1.xyz the light on it, 1 for full, and r1.w how much it faces the eye; and for models r3 which way it faces.
// The same styles then go on models with the sun and bumps, and on games that bring their own light.
// image2 is the pattern from pattern_texel: x large blotches, y the grain of paper, z an even mix of thresholds, 8x8.
//   sun:      as for EVERYTHING
//   corners:  the light is in the corners' colors. c3.x: how much more of it there is, c3.y: how much brighter the surface's colors are
//   map:      and in a light map, image1, at in0 + in1 / 512. The machine's 10 bits for in0 alone would only find whole texels of it
enum class Lighting { sun, corners, map };
// each_block is what changes slowly from pixel to pixel. Neighbours can share it, and pixels find what it left in the registers. glows: what light doesn't change, if
// it isn't enough to set the light to 1. r2.w is 0 there
struct Style { const char *name, *each_block, *text; bool sun_only; const char* glows; };
static const Style STYLES[] = {
  // just the light
  {"plain", "", "  mul out.xyz, r0, r1\n", false, nullptr},
  // dots in rows at 45 degrees, larger where it's darker, on flat color
  {"halftone", "", R"(
  mad.half r2.xyz, r0, r1, r1          ; half goes by the light alone, so that dark things have dots too
  dp3 r2.w, r2, (.3 .55 .15)
  frc.x2 r3.xy, pos                    ; or it would get past 32
  mad.x2 r3.xy, r3.y, (1 -1 0), r3.x   ; 11 pixels from dot to dot
  frc r3.xy, r3
  add r3.xy, r3, -.5
  mul r3.xy, r3, r3
  add r3.x, r3.x, r3.y                 ; how far from the middle of one, squared
  mad r3.y, r2.w, -.62, .46            ; how large they are
  add.x4 r3.y, r3.y, -r3.x
  mad.sat r3.y, r3.y, 3, .5            ; a soft edge
  mad r4.xyz, r0, .95, .16
  mul r5.xyz, r0, (.34 .22 .5)
  mix out.xyz, r4, r5, r3.y
)", false, nullptr},
  // a few washes on white paper: more paint where it's dark, along the edge of each wash, and in the paper's dents
  {"watercolor", R"(
  mul r2.xyz, pos, (.17 .17 0)
  tex r2, r2, image2
  dp3 r3.w, r1, (.3 .55 .15)
  mad r3.w, r2.x, .35, r3.w            ; washes don't end exactly where the light does
  mad r5.x, r3.w, 3, -.5
  frc r5.y, r5.x
  add r5.z, r5.x, -r5.y
  mad.sat r5.w, r5.y, 6, -2.5
  add r5.z, r5.z, r5.w                 ; which wash, with a soft step to the next
  add r5.y, r5.y, -.5
  max r5.y, r5.y, -r5.y
  mad.sat r5.y, r5.y, -6, 1            ; close to a step
  mad r6.w, r5.z, -.24, 1.05           ; how much paint
  mad r6.w, r5.y, .22, r6.w
  mad r6.w, r2.y, .22, r6.w
  mad.sat r5.x, r1.w, -2.5, 1          ; and where it turns away
  mad r6.w, r5.x, .3, r6.w
)", R"(
  mul r4.xyz, pos, (.5 .5 0)
  tex r4, r4, image2
  mad r4.w, r4.y, .22, r6.w
  mix out.xyz, (1 .98 .93), r0, r4.w   ; past 1 it gets darker than the color itself
)", false, "  mix r6.w, .8, r6.w, r2.w\n"},
  // two colors, and nothing between them but patterns of dots
  {"dither", "", R"(
  mul r4.xyz, pos, (2 2 0)
  frc r4.xyz, r4                       ; the same 32x32 again and again, so that it stays in the cache
  mul r4.xyz, r4, .25                  ; a texel for every pixel
  tex r4, r4, image2
  mul r2.xyz, r0, r1
  dp3 r2.w, r2, (.3 .55 .15)
  mad r2.w, r2.w, 1.35, -.02
  ge r2.w, r2.w, r4.z
  mix out.xyz, (.2 .19 .13), (.9 1 .95), r2.w
)", false, nullptr},
  // the same with a pattern that is calculated, so it takes no lookup. Its dots lie on slanted lines
  {"etched", "", R"(
  frc r4.xy, pos                       ; it repeats after 64 pixels
  dp3 r4.z, r4.xyyy, (19 -12 0)
  frc r4.z, r4.z                       ; 64 values, spread so that close ones are far apart
  mul r2.xyz, r0, r1
  dp3 r2.w, r2, (.3 .55 .15)
  mad r2.w, r2.w, 1.35, -.028
  ge r2.w, r2.w, r4.z
  mix out.xyz, (.2 .19 .13), (.9 1 .95), r2.w
)", false, nullptr},
  // HATCHED, but by all the light
  {"hatch", "", R"(
  mad.half r0.xyz, r0, r1, r1          ; as for halftone
  dp3 r0.w, r0, (.3 .55 .15)
  mad r3.xy, r0.w, -.85, (.66 .36 0)   ; how wide the lines are
  frc.x2 r4.xy, pos
  mad.x4 r2.xy, r4.y, (1 -1 0), r4.x
  frc r2.xy, r2
  add r2.xy, r2, -.5
  max.x2 r2.xy, r2, -r2
  add.x4 r2.xy, r2, -r3
  min.sat r2.x, r2.x, r2.y
  mix r4.xyz, (.95 .91 .82), r0, .35
  mix out.xyz, (.13 .1 .12), r4, r2.x
)", false, nullptr},
  // paint that has come off in places, with rust around the bare metal
  {"worn", R"(
  dp3 r3.w, r3, r3
  rsq r3.w, r3.w
  mul r3.xyz, r3, r3.w
  dp3.x2 r3.w, r3, in3
  mad r4.xyz, r3, r3.w, -in3
  add.x2 r4.w, r4.y, 1
  rsq r4.w, r4.w
  mul r4.xy, r4.xzxx, r4.w
  mov r4.z, 2                          ; scratched, so never like a mirror
  tex r5, r4, image3
  mul r7.xyz, r1, (.42 .19 .08)        ; rust
  mul.x2 r3.xyz, r5, (.8 .78 .74)      ; metal
)", R"(
  tex r2, uv, image2
  mul r4.xyz, uv, (9 9 0)
  tex r4, r4, image2
  mad r2.w, r4.y, .35, r2.x
  mad r2.w, r4.x, .25, r2.w            ; how much it has suffered
  mad.sat r6.x, r2.w, 14, -12.7        ; bare
  add r2.w, r2.w, -.89
  max r2.w, r2.w, -r2.w
  mad.sat r6.y, r2.w, -11, 1.2         ; rusty
  mul r2.xyz, r0, r1
  mad r2.xyz, r5, .12, r2
  mix r2.xyz, r2, r7, r6.y
  mix out.xyz, r2, r3, r6.x
)", true, nullptr}};

// Empty if there's no style with that name, or not for this light. glows: image0 has places that light doesn't change. holes: and see-through ones.
// shared: neighbours share the light and what else changes slowly, which takes fewer lookups. That's for when the machine uses blocks: without
// SLOPPY_COARSER_COLORS and a budget of at least a pixel, it would only be slower.
inline std::string style_recipe(const std::string& name, Lighting light, bool glows, bool holes, bool shared) {
  for (const Style& style : STYLES) if (name == style.name && (light == Lighting::sun || !style.sun_only)) {
    std::string slow;
    if (light == Lighting::sun) slow = R"(
  tex r1, uv, image1
  add.x2 r1.xy, r1, -.502
  mad r3.xyz, in1, r1.x, in0
  mad r3.xyz, in2, r1.y, r3
  dp3.sat r1.w, r3, in3
  dp3.sat r2.w, r3, c0
  mad r1.xyz, c1, r2.w, c2
)";
    else {
      slow = light == Lighting::map ? "  mad r1.xyz, in1, .001953125, in0\n  tex r1, r1, image1\n  mul.x2 r1.xyz, r1, color\n  mul r1.xyz, r1, c3.x\n" : "  mul r1.xyz, color, c3.x\n";
      slow += "  mov r1.w, 1\n";
    }
    slow += style.each_block;
    std::string s = "  tex r0, uv, image0\n";
    if (holes) s += "  kill r0.w, .25\n";
    if (light == Lighting::corners && !*style.each_block) shared = false;  // there's nothing to look up, so sharing would cost more than it saves
    s = shared ? "every block\n" + slow + "every pixel\n" + s : "every pixel\n" + s + slow;
    s += light == Lighting::sun ? "  mul r0.xyz, r0, color\n" : "  mul r0.xyz, r0, c3.y\n";
    if (glows) s += std::string("  ge r2.w, r0.w, .75\n") + (style.glows ? style.glows : "  mix r1.xyz, 1, r1, r2.w\n");
    return s + style.text;
  }
  return "";
}

// The pattern for styles, 256x256, which can be repeated. As a texture's texel: 0xffrrggbb
inline uint32_t pattern_texel(int x, int y) {
  auto random = [](int x, int y, int seed) { uint32_t v = uint32_t(x * 1619 + y * 31337 + seed * 6971); v = (v ^ v >> 13) * 0x5bd1e995u; v = (v ^ v >> 15) * 0x27d4eb2fu; return float((v ^ v >> 14) & 0xffff) / 65535; };
  auto noise = [&](int cell, int seed) {                       // smooth between points this many texels apart
    const int n = 256 / cell, i = x / cell, j = y / cell;
    auto ease = [](float t) { return t * t * (3 - 2 * t); };
    const float s = ease((float(x % cell) + .5f) / float(cell)), t = ease((float(y % cell) + .5f) / float(cell));
    auto at = [&](int a, int b) { return random(a % n, b % n, seed); };
    return (at(i, j) * (1 - s) + at(i + 1, j) * s) * (1 - t) + (at(i, j + 1) * (1 - s) + at(i + 1, j + 1) * s) * t;
  };
  const float blotch = .5f + 1.5f * (.5f * noise(64, 1) + .28f * noise(32, 2) + .14f * noise(16, 3) + .08f * noise(8, 4) - .5f), grain = .5f + 1.2f * (.6f * noise(4, 5) + .4f * noise(2, 6) - .5f);
  int order = 0;
  for (int b = 0; b < 3; b++) order = order * 4 + ((x >> b & 1) ^ (y >> b & 1)) * 2 + (y >> b & 1);
  auto byte = [](float v) { return uint32_t(std::min(255.f, std::max(0.f, v * 255 + .5f))); };
  return 0xff000000u | byte(blotch) << 16 | byte(grain) << 8 | byte((float(order) + .5f) / 64);
}

}  // namespace sloppy
