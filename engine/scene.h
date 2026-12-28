// Draws an engine's meshes with the sloppy triangle machine. Give it plain triangles,
// textures, matrices and a camera; it makes the list of triangles the machine reads.
//
//   sloppy::Scene scene(memory, address, bytes, width, height);
//   int wood = scene.add_image(rgba, w, h);
//   sloppy::Mesh mesh = ...;  sloppy::number_surfaces(mesh);        // once, for outlines
//   each frame:
//     scene.begin(camera);
//     scene.draw(mesh, material, model_matrix);
//     sloppy_draw(machine, scene.list_address(), scene.count());    // see software/sloppy.h
//
// It needs nothing but the C++17 library and software/sloppy.h, and knows nothing about files:
// for GLB files see glb.h. Matrices are 16 floats, column by column, as in glTF and OpenGL,
// with x to the right, y up, and the camera looking along -z.
#pragma once
#include <array>
#include <cstdint>
#include <string>
#include <vector>
#include "../software/sloppy.h"

namespace sloppy {

using Matrix = std::array<float, 16>;
Matrix identity();
Matrix operator*(const Matrix& a, const Matrix& b);

struct Vertex {
  float position[3] = {0, 0, 0}, normal[3] = {0, 0, 0}, uv[2] = {0, 0};
  float color[3] = {1, 1, 1};
};
struct Mesh {
  std::vector<Vertex> vertices;
  std::vector<uint32_t> indices;        // three for each triangle, counterclockwise from the front
  std::vector<uint8_t> surfaces;        // a number for each triangle, 0 to 14, or empty: see number_surfaces
  std::vector<uint32_t> places;         // a number for each vertex, the same for those in the same place, or empty. For cast
};
struct Material {
  int image = -1;                       // from add_image, or -1 for just a color
  float color[3] = {1, 1, 1};           // times the image; 1 leaves it as it is
  float opacity = 1;                    // below 1 it's glass: how much of what's behind it is hidden. No need to sort
  // How it goes over what's behind it. add: opacity times its color is added, and nothing is hidden, for fire and glows. mix: its recipe says what's
  // added, in out.xyz, and how much is hidden, in out.w. Those don't need sorting either. Not in the circuit yet: see SLOPPY_ADD
  enum class Blend { glass, add, mix } blend = Blend::glass;
  int shine = -1;                       // from add_shine, or -1 for dull
  int bumps = -1;                       // from add_bumps, or -1 for smooth. With both, bumps show, and shine is less sharp
  bool cutout = false;                  // nothing is drawn where the image is see-through
  bool both_sides = false;
  bool unlit = false;                   // the light doesn't change it
  bool fine = false;                    // always sharp, however sloppy the rest is
  bool ink = true;                      // outlines around it
  // A program of your own works out its color, in place of the light, shine and bumps above: see Scene::add_recipe. The machine needs RECIPES=1 for these.
  int recipe = -1;
  int images[3] = {-1, -1, -1};         // its image1 to image3. -1 is all white, but bumps in the middle for image1
  float numbers[5][4] = {};             // its c3 to c7
};
struct Camera {
  Matrix view = identity();             // from the world to the camera
  float field_of_view = 1.0f;           // from bottom to top, in radians
  float near_distance = 0.1f;           // nothing nearer than this is drawn
};
Camera look_at(const float eye[3], const float target[3], float field_of_view, float near_distance);
struct Light {
  float direction[3] = {-0.4f, -1.0f, -0.6f};      // the way the light travels
  float sun[3] = {0.75f, 0.73f, 0.68f}, everywhere[3] = {0.38f, 0.4f, 0.46f};
  // Off, the numbers above are the screen's, and adding them is a bit wrong. On, the sun and the light everywhere are added
  // as amounts of light. What faces the sun and what's in the shade stay as bright as they were, and what's in between gets lighter.
  bool added_right = false;
  float exposure = 1;                   // times all light, as an amount: 2 is twice as much. Set it before add_shine
  float shadow = -1;                    // how dark shadows are, 0 to 1. Below 0: as dark as this light makes them
};
// What shiny things reflect, besides the sun. 1 is as bright as white in the sun.
struct Surroundings {
  float sky[3] = {0.42f, 0.56f, 0.8f}, horizon[3] = {1.05f, 1.0f, 0.95f}, ground[3] = {0.2f, 0.17f, 0.15f};
};
// The color seen in that direction by something that rough, 0 to 1. All add_shine does is make a picture of it.
void reflected(const float direction[3], float roughness, const Surroundings& around, const Light& light, float rgb[3]);
// Something flat for shadows to fall on.
struct Ground {
  float point[3] = {0, 0, 0}, up[3] = {0, 1, 0};
  std::vector<std::array<float, 3>> edge;           // where it ends: a convex shape, counterclockwise from above. Empty: nowhere
};

// Finds the creases: triangles that meet at less than this angle (in degrees) get the same
// number, and surfaces that touch get different ones. Outlines go in between. Do it once, with the
// mesh at rest. For lines somewhere else, fill in mesh.surfaces yourself. It also fills in mesh.places, which
// keeps dark specks away from sharp edges when there are shadows from a map.
void number_surfaces(Mesh& mesh, float crease = 35);

class Scene {
 public:
  // memory is where the program sees the memory set aside for this, address where the
  // machine does, a multiple of 4096. A part of it holds the list, by default for 65536 triangles.
  Scene(void* memory, uint32_t address, size_t bytes, int width, int height, uint32_t most_triangles = 65536);

  // Images and bumps of more than 128 texels take an eighth of the memory, and are read much faster, but their colors are a little off. See squeeze.h.
  // It counts for what's added after setting it. Pictures of what things reflect are never squeezed.
  bool squeeze = true;

  // rgba is 4 bytes a pixel, row by row from the top. Any size will do, but it's stored as a
  // square of at most 1024. glow, if given, has the same size: what shines by itself.
  // Below the cutoff, alpha counts as see-through: use 0 if the material has no cutout. Returns the image's number, or -1 if memory is full.
  int add_image(const uint8_t* rgba, int width, int height, const uint8_t* glow = nullptr, int cutoff = 128);

  // A picture of what something reflects that is as rough as this, 0 for a mirror to 1. One will do for everything
  // with the same roughness. It stays put in the world, y up, with the sun where light has it now. Metal reflects in its own
  // color and does nothing else; other things have some gloss on top. Returns its number, or -1 if memory is full.
  int add_shine(float roughness, bool metal, const Surroundings& around = Surroundings());

  // Bumps, from a normal map as glTF has them: 4 bytes a pixel, x to the right, y up. With shades, a second picture of the same
  // size, its red says how much light gets into the cracks. strength makes them higher or lower. They lie on the image they are for,
  // or without one (-1) on just a color. Returns their number, or -1 if memory is full.
  int add_bumps(const uint8_t* rgba, int width, int height, int image = -1, float strength = 1, const uint8_t* shades = nullptr);

  // A program as recipe.h describes them. Returns its number, or -1 with what's wrong. From the engine it gets, all in the world's directions:
  //   in0 the normal, in1 and in2 which way right and up on the image go, in3 towards the eye, all of length 1 at the corners;
  //   c0 towards the sun, c1 the sun's light, c2 the light from everywhere; and color is the mesh's and the material's
  int add_recipe(const std::string& text, std::string* problem = nullptr);
  // An image for it: what's in each direction, as in add_shine, but with every roughness. For something reflected in direction r it's at
  // r.xz / length(r + (0, 1, 0)), and size 6 is the roughest. A half is as bright as white.
  int add_surroundings(const Surroundings& around = Surroundings());
  int add_pattern();                                  // blotches, grain and dots, for style_recipe in recipes.h
  int image_of_bumps(int bumps);                      // the image that add_bumps made: x to the right, y up, .502 for not at all; z times 2 is the light in the cracks

  void begin(const Camera& camera);
  void begin(const Camera& camera, uint32_t list);    // with a list of your own, to fill one while another is drawn
  // Draws first in a frame: a color, 0xrrggbb, behind everything. Without it, it's the screen's background.
  void backdrop(uint32_t color);
  // shift is added to the surface numbers, to tell objects apart that touch.
  void draw(const Mesh& mesh, const Material& material, const Matrix& model, int shift = 0);

  // The shadow of the same mesh on the ground, which has to be drawn as well, like any other mesh. In any order,
  // but it takes one of the two see-through layers a pixel has. Things don't get shadows, only the ground does.
  void shadow(const Mesh& mesh, const Material& material, const Matrix& model, const Ground& ground);

  // Shadows of anything on anything, bumps and all. The machine first draws a map: what throws shadows, as the sun
  // sees it. It takes two frames of the machine for each picture:
  //
  //   uint32_t map = scene.set_aside(sloppy_picture_bytes(machine));      // once
  //   scene.begin_map(middle, radius);                      // shadows fall from and on what's in this ball
  //   scene.cast(mesh, material, model_matrix); ...
  //   apply_map(machine, scene, map); sloppy_draw(...); sloppy_end(machine);       // and wait until it's done
  //   scene.begin(camera); scene.draw(...); ...
  //   apply(machine, look, ...); apply_shadows(machine, scene, map); sloppy_draw(...); ...       // see looks.h
  //
  // The smaller the ball, the sharper the shadows. If neither the light nor what's in it moves, the same map will do again.
  // Glass throws no shadow and gets none, but what's behind it does. Triangles whose back is to the sun throw none, unless
  // their material has both sides: with closed shapes that makes no difference.
  uint32_t set_aside(uint32_t bytes);                 // its address, or 0 if memory is full. Also for a color table
  void* memory(uint32_t address);                     // where that is for the processor
  void begin_map(const float middle[3], float radius);
  void begin_map(const float middle[3], float radius, uint32_t list);
  void cast(const Mesh& mesh, const Material& material, const Matrix& model);
  bool sun(sloppy_sun& out) const;                    // for sloppy_shadows, after begin. False if the numbers don't fit: a smaller near_distance helps
  int softness = 3;                                   // of their edges: 0 hard, 7 very soft. Set it before begin_map

  Light light;
  bool wide = false;                    // the machine keeps colors brighter than white: see apply_colors in looks.h
  bool bumpy = true;                                  // whether bumps show
  bool shiny = true;                                  // whether materials shine at all
  float sway = 0;                                     // how many pixels corners may move each way with sloppy_wobble: see sway_of in looks.h
  uint32_t list_address() const { return list_; }
  uint32_t count() const { return count_; }
  uint32_t dropped() const { return dropped_; }       // triangles there was no room for
  uint32_t depth_at(float distance) const;            // the machine's depth, for sloppy_ink and sloppy_distance

 private:
  struct Image { uint32_t address; int smaller; bool glows, squeezed; };
  struct Shine { Image image; bool metal; float roughness; Surroundings around; };
  struct Bumps { Image image; int plain; };           // plain: an image of the same size that changes nothing, for just a color
  // seen from the camera; z is how far ahead. s, t: the place on what's reflected, 0 to 1, or how much lighter it
  // gets by leaning right and up
  struct Corner { float x, y, z, u, v, rgb[3], s = 0, t = 0, sun = 0, more[16] = {}; };       // sun: how much of its light is the sun's, 0 to 1. more: for a recipe
  static const int MOST = 40;                         // corners a triangle can have after all the cutting
  int cut_to_view(Corner* shape, int n) const;
  // how: SLOPPY_ bits of its own. lift: how much nearer than it is, in the machine's depth
  void put(const Corner* c, int n, const Image& image, const Material& material, uint32_t how, float lift = 0);
  uint8_t* at(uint32_t address) { return memory_ + (address - start_); }
  int store(const std::vector<uint32_t>& texels, int smaller, bool glows, bool squeezed = false);
  static uint32_t name(const Image& image, int less = 0);       // for a triangle's look, with this many halvings


  uint8_t* memory_;
  uint32_t start_, end_, free_, list_, most_, count_ = 0, dropped_ = 0;
  int width_, height_;
  float scale_ = 1, near_ = 0.1f;
  Matrix view_;
  Image bright_;                                        // white, where images_[0] is half of that
  struct Map { float axis[3][3], middle[3], scale; };         // right, down and towards the sun; pixels to a unit
  Map map_ = {};
  std::vector<Image> images_;           // the first is plain white
  std::vector<Shine> shines_;
  std::vector<uint32_t> recipes_;       // where they are
  uint32_t extras_ = 0, materials_ = 0, material_ = 0;        // for recipes: 64 bytes for each triangle, 192 for each time something is drawn
  std::vector<Bumps> bumps_;
  std::vector<std::array<float, 6>> grain_;     // for each corner, which way right and up are on its image
  std::vector<Corner> seen_;
  std::vector<float> moves_;                            // for the map: how far from the sun each place goes
};

}  // namespace sloppy
