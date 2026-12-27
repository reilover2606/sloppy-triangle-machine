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
static const char* const EVERYTHING = R"(
define normal in0
define right in1
define up in2
define view in3          ; towards the eye
define sunward c0
define sun c1
define around c2
define kind c3           ; x: how rough, y: how metal, z: how strong the bumps are
every pixel
  tex r0, uv, image0     ; the color
  tex r1, uv, image1     ; bumps
  tex r2, uv, image2     ; y: rough, z: metal
  mul r2.yz, r2, kind.xxyx
  add.x2 r1.xy, r1, -.502
  mul r1.xy, r1, kind.z
  mad r3.xyz, right, r1.x, normal
  mad r3.xyz, up, r1.y, r3
  dp3 r3.w, r3, r3
  rsq r3.w, r3.w
  mul r3.xyz, r3, r3.w
  dp3.sat r3.w, r3, view
  mul.x2 r4.xyz, r3, r3.w
  add r4.xyz, r4, -view  ; where a ray from the eye goes from here
  add.x2 r4.w, r4.y, 1
  rsq r4.w, r4.w
  mul r4.xy, r4.xzxx, r4.w
  mul r4.z, r2.y, 6
  tex r5, r4, image3     ; what's there, blurred if it's rough
  dp3.sat r4.w, r3, sunward
  mad r6.xyz, sun, r4.w, around
  add r3.w, 1, -r3.w     ; glossier seen from the side
  mul r3.w, r3.w, r3.w
  mul r3.w, r3.w, r3.w
  add r2.x, 1, -r2.y
  mad.half r3.w, r3.w, r2.x, .08
  mul r1.xyz, r0, color
  mix r7.xyz, r3.w, r1, r2.z          ; metal reflects in its own color
  mad r1.w, r2.z, -1, 1
  mul r1.xyz, r1, r1.w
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
every block
  tex r1, uv, image1
  tex r2, uv, image2
  mul r2.yz, r2, kind.xxyx
  add.x2 r1.xy, r1, -.502
  mul r1.xy, r1, kind.z
  mad r3.xyz, right, r1.x, normal
  mad r3.xyz, up, r1.y, r3
  dp3 r3.w, r3, r3
  rsq r3.w, r3.w
  mul r3.xyz, r3, r3.w
  dp3.sat r3.w, r3, view
  mul.x2 r4.xyz, r3, r3.w
  add r4.xyz, r4, -view
  add.x2 r4.w, r4.y, 1
  rsq r4.w, r4.w
  mul r4.xy, r4.xzxx, r4.w
  mul r4.z, r2.y, 6
  tex r5, r4, image3
  dp3.sat r4.w, r3, sunward
  mad r6.xyz, sun, r4.w, around
  add r3.w, 1, -r3.w
  mul r3.w, r3.w, r3.w
  mul r3.w, r3.w, r3.w
  add r2.x, 1, -r2.y
  mad.half r3.w, r3.w, r2.x, .08
  mad r1.w, r2.z, -1, 1
  mul r6.xyz, r6, r1.w                ; light for what isn't metal
  mad.x2 r7.xyz, r5, r2.z, 0          ; what metal reflects, in its own color
  mad r6.xyz, r7, 1, r6
  mul r3.w, r3.w, r1.w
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
  mad.half r1.w, r1.w, .75, .55       ; how light it should look
  mad r1.w, r0.w, .45, r1.w
  frc r4.xyz, pos                     ; or it would get past 32
  dp3 r2.x, r4, (8 8 0)               ; stripes one way, 5 or 6 pixels apart
  dp3 r2.y, r4, (8 -8 0)              ; and the other
  frc r2.xy, r2
  add r2.xy, r2, -.5
  max.x2 r2.xy, r2, -r2               ; 0 in the middle of a line, 1 between two
  add r3.xy, (.72 .42 0), -r1.w        ; how wide the lines are
  add.x4 r2.xy, r2, -r3               ; 4 times, for a soft edge
  min.sat r2.x, r2.x, r2.y
  mix r4.xyz, (.95 .91 .82), r0, .35
  mix out.xyz, (.13 .1 .12), r4, r2.x
  mov out.w, 0
)";

}  // namespace sloppy
