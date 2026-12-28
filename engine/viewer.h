// What the two viewers share: their options, the camera around the model, and saving
// pictures. preview.cpp draws with the answer key alone; sim/glb.cpp with the circuit.
#pragma once
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <memory>
#include <string>
#include <vector>
#include "fire.h"
#include "glb.h"
#include "grade.h"
#include "looks.h"
#include "recipes.h"

struct Viewer {
  std::string file, out;
  sloppy::Look look;
  std::string name = "plain";
  int frames = 1, animation = 0, mhz = 150;
  float turn = 35, tilt = 15, zoom = 1, spin = 0, crease = 35, at = 0;      // spin: degrees a frame
  sloppy::Model model;
  float middle[3], distance = 1;
  bool shiny = true, bumpy = true, squeeze = true;
  int slower = 1;                       // only for the circuit: 16 bytes of memory every this many clocks
  // 0: as the circuit does it. 1: colors past white, squeezed in at the end. 2: and light added right. 3: and graded
  int stage = 0, table = 17;            // table: 17 or 33 points, or 0 to work out every pixel
  float exposure = 1;
  std::string recipe;                   // its name, or a file with one
  bool as_recipes = false;              // everything the circuit does by itself done by recipes
  bool burns = false;                   // a fire at its foot, which needs recipes
  std::unique_ptr<Fire> fire;
  sloppy::Grade grade;
  bool on_ground = false;               // stands on something, and has a shadow
  int shadows = -1;                     // from a map, and how soft; or -1 for just the one on the ground
  float radius = 1;
  sloppy::Ground ground;
  sloppy::Mesh floor;
  sloppy::Material floor_color;

  static void usage(const char* program) {
    printf("usage: %s MODEL.glb OUTDIR [plain|outlines|pen|comic|chalk|blueprint] [frames N] [spin DEGREES] [turn DEGREES] [tilt DEGREES]\n"
           "       [zoom N] [animation N] [at SECONDS] [crease DEGREES] [budget PIXELS] [wobble N] [flatten N] [grain N] [fade N]\n"
           "       [ink RRGGBB] [paper RRGGBB] [backdrop RRGGBB] [ground RRGGBB] [shadows SOFTNESS] [shine 0|1] [bumps 0|1] [squeeze 0|1] [mhz N] [slower N]\n"
           "       [recipe everything|sloppier|hatched|halftone|watercolor|dither|hatch|worn|FILE] [as-recipes 0|1] [fire 0|1]\n"
           "       [color 0|1|2|3] [exposure N] [table 17|33|0] [chroma N] [contrast N] [lift N] [turn-hue FROM,BY,WIDTH] [white N] [vivid N]\n"
           "Pictures go to OUTDIR as view_000.ppm and so on, 30 a second. spin turns the model that far each frame.\n"
           "ground: a square of that color to stand on, with a shadow. shadows, 0 to 7: of everything on everything, from a map.\n"
           "color: 1 keeps colors brighter than white until the end, 2 also adds light right, and 3 also grades, in Oklab.\n", program);
    exit(2);
  }
  Viewer(int argc, char** argv) {
    if (argc < 3) usage(argv[0]);
    grade.chroma = 1.25f; grade.contrast = 1.12f; grade.turns = {{255, -12, 50}};             // a sample: vivid, and blues a bit greener
    file = argv[1]; out = argv[2];
    for (int i = 3; i < argc; i++) if (sloppy::find_look(argv[i], look)) name = argv[i];
    for (int i = 3; i < argc; i++) {
      const std::string a = argv[i]; sloppy::Look unused;
      if (sloppy::find_look(a, unused)) continue;
      if (i + 1 >= argc) usage(argv[0]);
      const char* v = argv[++i];
      const float n = float(atof(v)); const uint32_t color = uint32_t(strtoul(v, nullptr, 16)) & 0xffffff;
      auto upto = [&](int most) { return std::min(most, std::max(0, int(n))); };
      if (a == "frames") frames = std::max(1, int(n)); else if (a == "spin") spin = n; else if (a == "turn") turn = n; else if (a == "tilt") tilt = n;
      else if (a == "zoom") zoom = std::max(.01f, n); else if (a == "animation") animation = int(n); else if (a == "at") at = n; else if (a == "crease") crease = n;
      else if (a == "budget") { look.budget = std::min(7.9f, std::max(0.f, n)); look.coarse_colors = n > 0; }
      else if (a == "wobble") look.wobble = upto(15); else if (a == "flatten") look.flatten = upto(3); else if (a == "grain") look.grain = upto(7); else if (a == "fade") look.fade = upto(7);
      else if (a == "ink") { look.ink = true; look.ink_color = color; } else if (a == "paper") look.paper_color = color; else if (a == "backdrop") look.backdrop = color;
      else if (a == "shadows") shadows = std::min(7, std::max(-1, int(n)));
      else if (a == "color") stage = upto(3); else if (a == "exposure") exposure = std::max(.01f, n); else if (a == "table") table = n <= 0 ? 0 : n > 17 ? 33 : 17;
      else if (a == "chroma") grade.chroma = std::max(0.f, n); else if (a == "contrast") grade.contrast = std::max(.1f, n); else if (a == "lift") grade.lift = n; else if (a == "vivid") grade.vivid = std::max(0.f, n); else if (a == "white") grade.white = std::min(2.f, std::max(1.f, n));
      else if (a == "turn-hue") { sloppy::Grade::Turn t; if (sscanf(v, "%f,%f,%f", &t.from, &t.by, &t.width) != 3 || t.width <= 0) usage(argv[0]); grade.turns = {t}; }
      else if (a == "bumps") bumpy = n != 0;
      else if (a == "shine") shiny = n != 0;
      else if (a == "squeeze") squeeze = n != 0;
      else if (a == "recipe") recipe = v;
      else if (a == "fire") burns = n != 0;
      else if (a == "as-recipes") as_recipes = n != 0;
      else if (a == "ground") { on_ground = true; for (int k = 0; k < 3; k++) floor_color.color[k] = float(color >> (16 - 8 * k) & 255) / 255; }
      else if (a == "slower") slower = std::max(1, int(n)); else if (a == "mhz") mhz = std::max(50, int(n)); else usage(argv[0]);
    }
  }
  void load(sloppy::Scene& scene) {
    scene.squeeze = squeeze; scene.light.exposure = exposure; scene.light.added_right = stage >= 2; scene.wide = stage >= 1;
    if (stage < 3) { grade.chroma = grade.contrast = 1; grade.lift = 0; grade.turns.clear(); }
    int cook = -1, around = -1, pattern = -1;
    if (!recipe.empty()) {
      const std::string styled = sloppy::style_recipe(recipe, sloppy::Lighting::sun, true, false, look.coarse_colors && look.budget >= 1);
      std::string text = recipe == "everything" ? sloppy::EVERYTHING : recipe == "sloppier" ? sloppy::EVERYTHING_SLOPPIER : recipe == "hatched" ? sloppy::HATCHED : styled, wrong;
      if (!styled.empty()) pattern = scene.add_pattern();
      if (text.empty()) {
        std::ifstream in(recipe); text.assign(std::istreambuf_iterator<char>(in), {});
        if (text.empty()) { printf("FAILED: there's no recipe %s\n", recipe.c_str()); exit(1); }
      }
      cook = scene.add_recipe(text, &wrong); around = scene.add_surroundings();
      if (cook < 0) { printf("FAILED: %s: %s\n", recipe.c_str(), wrong.c_str()); exit(1); }
    }
    if (burns) fire = std::make_unique<Fire>(scene);
    const std::string problem = model.load(file, scene, crease, cook, around, pattern);
    if (!problem.empty()) { printf("FAILED: %s\n", problem.c_str()); exit(1); }
    printf("%s: %zu triangles, %d animations\n", file.c_str(), model.triangles(), model.animations());
    if (!model.left_out.empty()) printf("not shown: %s\n", model.left_out.c_str());
    model.pose(animation, at);
    float low[3], high[3], size = 0;
    model.bounds(low, high);
    for (int k = 0; k < 3; k++) { middle[k] = (low[k] + high[k]) / 2; size += (high[k] - low[k]) * (high[k] - low[k]); }
    size = std::max(1e-6f, std::sqrt(size));
    distance = size * 1.25f / zoom; radius = size * .52f;
    // as large as the model and its shadow need, under its lowest point
    ground.point[1] = low[1];
    for (int k = 0; k < 4; k++) {
      sloppy::Vertex v;
      v.position[0] = middle[0] + (k == 1 || k == 2 ? .9f : -.9f) * size; v.position[1] = low[1]; v.position[2] = middle[2] + (k >= 2 ? -.9f : .9f) * size;
      v.normal[1] = 1; floor.vertices.push_back(v); ground.edge.push_back({v.position[0], v.position[1], v.position[2]});
    }
    floor.indices = {0, 1, 2, 0, 2, 3}; floor.surfaces = {14, 14};
  }
  float seconds(int frame) const { return at + float(frame) / 30; }
  // what throws shadows, for the map. Call it before draw
  void cast(sloppy::Scene& scene, int frame) {
    if (frame) model.pose(animation, seconds(frame));
    scene.softness = shadows; scene.begin_map(middle, radius);
    model.cast(scene, sloppy::identity());
  }
  void draw(sloppy::Scene& scene, int frame) {
    const float t = (turn + spin * float(frame)) * 3.14159265f / 180, u = tilt * 3.14159265f / 180;
    const float eye[3] = {middle[0] + distance * std::sin(t) * std::cos(u), middle[1] + distance * std::sin(u), middle[2] + distance * std::cos(t) * std::cos(u)};
    if (frame) model.pose(animation, seconds(frame));
    scene.begin(sloppy::look_at(eye, middle, .8f, distance * .05f));
    scene.backdrop(look.backdrop);
    scene.shiny = shiny; scene.bumpy = bumpy;
    scene.sway = sloppy::sway_of(look);
    if (on_ground) {
      scene.draw(floor, floor_color, sloppy::identity());
      if (shadows < 0) model.shadow(scene, sloppy::identity(), ground);
    }
    model.draw(scene, sloppy::identity());
    if (fire) { float low[3], high[3]; model.bounds(low, high); fire->draw(scene, low, high, t, 3 + seconds(frame)); }
    if (scene.dropped()) printf("note: %u triangles didn't fit in the list\n", scene.dropped());
  }
  template <class Pixels> void save(const Pixels& p, int w, int h, int frame) const {
    char n[32]; snprintf(n, sizeof n, "/view_%03d.ppm", frame);
    std::ofstream f(out + n, std::ios::binary); f << "P6\n" << w << " " << h << "\n255\n";
    for (auto& q : p) { f.put(char(q.r)); f.put(char(q.g)); f.put(char(q.b)); }
    if (!f) { printf("FAILED: can't write to %s\n", out.c_str()); exit(1); }
  }
};
