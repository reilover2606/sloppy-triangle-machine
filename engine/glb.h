// Loads .glb and .gltf files for scene.h: meshes, base colors, cutouts, glass, metal and gloss, bumps, things that shine,
// vertex colors, node and skin animation. An engine with a loader of its own doesn't need this.
//
//   sloppy::Model fox;
//   std::string problem = fox.load("fox.glb", scene);     // empty if all is well
//   fox.pose(0, seconds);  fox.draw(scene, model_matrix);
#pragma once
#include <memory>
#include <string>
#include "scene.h"

namespace sloppy {

class Model {
 public:
  Model();
  ~Model();
  // crease: see number_surfaces
  // recipe: from Scene::add_recipe, for everything in it that isn't glass or without light. image1 is the bumps, image2 how rough (y) and metal (z)
  // it is, image3 what's around from add_surroundings, and c3 to c5 go with the first two: see metal_numbers in recipes.h.
  // pattern: from add_pattern, for a recipe from style_recipe. It takes the place of image2
  std::string load(const std::string& file, Scene& scene, float crease = 35, int recipe = -1, int around = -1, int pattern = -1);
  int animations() const;
  std::string animation_name(int n) const;
  float animation_seconds(int n) const;
  void pose(int animation, float seconds);            // -1 for the pose in the file; time wraps around
  void draw(Scene& scene, const Matrix& model, int shift = 0) const;
  void shadow(Scene& scene, const Matrix& model, const Ground& ground) const;
  void cast(Scene& scene, const Matrix& model) const;       // for the shadow map: see Scene::begin_map
  void bounds(float low[3], float high[3]) const;     // as posed now
  size_t triangles() const;
  std::string left_out;                               // what's in the file but can't be shown, in words
 private:
  struct Inside;
  std::unique_ptr<Inside> in_;
};

}  // namespace sloppy
