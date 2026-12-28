#include "glb.h"
#include "recipes.h"
#include <algorithm>
#include <cmath>
#include <map>
#include <set>
#define CGLTF_IMPLEMENTATION
#define STB_IMAGE_IMPLEMENTATION
#define STBI_ONLY_PNG
#define STBI_ONLY_JPEG
#if defined(__GNUC__)
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wall"
#pragma GCC diagnostic ignored "-Wextra"
#endif
#include "cgltf.h"
#include "stb_image.h"
#if defined(__GNUC__)
#pragma GCC diagnostic pop
#endif

namespace sloppy {

struct Model::Inside {
  struct Part { size_t of; Mesh rest, now; Material material; std::vector<std::array<uint32_t, 4>> joints; std::vector<std::array<float, 4>> weights; };
  struct Placed { size_t node, part; const cgltf_skin* skin; };
  struct Local { float move[3], turn[4], size[3]; bool fixed; Matrix matrix; };
  cgltf_data* file = nullptr;
  std::vector<Part> parts;
  std::vector<Placed> placed;
  std::vector<Local> rest;
  std::vector<Matrix> world;
  ~Inside() { cgltf_free(file); }

  Matrix place_of(const std::vector<Local>& local, size_t n) const {
    const Local& l = local[n];
    Matrix m = l.matrix;
    if (!l.fixed) {
      const float x = l.turn[0], y = l.turn[1], z = l.turn[2], w = l.turn[3];
      m = {(1 - 2 * (y * y + z * z)) * l.size[0], 2 * (x * y + z * w) * l.size[0], 2 * (x * z - y * w) * l.size[0], 0,
           2 * (x * y - z * w) * l.size[1], (1 - 2 * (x * x + z * z)) * l.size[1], 2 * (y * z + x * w) * l.size[1], 0,
           2 * (x * z + y * w) * l.size[2], 2 * (y * z - x * w) * l.size[2], (1 - 2 * (x * x + y * y)) * l.size[2], 0,
           l.move[0], l.move[1], l.move[2], 1};
    }
    const cgltf_node* up = file->nodes[n].parent;
    return up ? place_of(local, size_t(up - file->nodes)) * m : m;
  }
  static float ends(const cgltf_animation& a) {
    float e = 0;
    for (size_t i = 0; i < a.samplers_count; i++) {
      float t = 0;
      if (a.samplers[i].input->count) cgltf_accessor_read_float(a.samplers[i].input, a.samplers[i].input->count - 1, &t, 1);
      e = std::max(e, t);
    }
    return e;
  }
  // one animated number, or a few, at a moment
  static void sample(const cgltf_animation_sampler& s, float time, float* out, int n) {
    const size_t count = s.input->count;
    if (!count) return;
    auto when = [&](size_t i) { float t = 0; cgltf_accessor_read_float(s.input, i, &t, 1); return t; };
    size_t lo = 0, hi = count - 1;
    while (lo < hi) { const size_t m = (lo + hi + 1) / 2; if (when(m) <= time) lo = m; else hi = m - 1; }
    const size_t next = std::min(lo + 1, count - 1);
    const float t0 = when(lo), t1 = when(next), f = t1 > t0 ? std::min(1.f, std::max(0.f, (time - t0) / (t1 - t0))) : 0;
    const bool cubic = s.interpolation == cgltf_interpolation_type_cubic_spline;
    float a[4] = {}, b[4] = {};
    cgltf_accessor_read_float(s.output, cubic ? lo * 3 + 1 : lo, a, size_t(n)); cgltf_accessor_read_float(s.output, cubic ? next * 3 + 1 : next, b, size_t(n));
    if (s.interpolation == cgltf_interpolation_type_step) std::copy(a, a + n, out);
    else if (cubic) {
      float leave[4] = {}, arrive[4] = {};
      cgltf_accessor_read_float(s.output, lo * 3 + 2, leave, size_t(n)); cgltf_accessor_read_float(s.output, next * 3, arrive, size_t(n));
      const float g = t1 - t0, f2 = f * f, f3 = f2 * f;
      for (int k = 0; k < n; k++) out[k] = (2 * f3 - 3 * f2 + 1) * a[k] + g * (f3 - 2 * f2 + f) * leave[k] + (3 * f2 - 2 * f3) * b[k] + g * (f3 - f2) * arrive[k];
    } else {
      const float d = n == 4 ? a[0] * b[0] + a[1] * b[1] + a[2] * b[2] + a[3] * b[3] : 1;       // a turn, the short way round
      for (int k = 0; k < n; k++) out[k] = a[k] + ((d < 0 ? -b[k] : b[k]) - a[k]) * f;
    }
    if (n == 4) {
      const float l = std::sqrt(out[0] * out[0] + out[1] * out[1] + out[2] * out[2] + out[3] * out[3]);
      for (int k = 0; k < 4; k++) out[k] = l > 0 ? out[k] / l : k == 3;
    }
  }
};

Model::Model() : in_(new Inside) {}
Model::~Model() = default;

static float shown(float linear) { return std::pow(std::max(0.f, linear), 1 / 2.2f); }      // glTF's numbers are amounts of light

std::string Model::load(const std::string& name, Scene& scene, float crease, int recipe, int around, int pattern) {
  in_.reset(new Inside); left_out.clear();
  Inside& in = *in_;
  std::set<std::string> missing;
  cgltf_options options = {};
  if (cgltf_parse_file(&options, name.c_str(), &in.file) != cgltf_result_success) return "can't read " + name + " as glTF";
  cgltf_data* f = in.file;
  for (size_t i = 0; i < f->extensions_required_count; i++) {
    const std::string e = f->extensions_required[i];
    if (e != "KHR_texture_transform" && e != "KHR_materials_unlit" && e != "KHR_mesh_quantization" && e.compare(0, 14, "KHR_materials_") != 0)
      return name + " needs " + e + ", which isn't supported. Export it without that (for compression: uncompressed)";
  }
  if (cgltf_load_buffers(&options, f, name.c_str()) != cgltf_result_success || cgltf_validate(f) != cgltf_result_success) return name + " is damaged or incomplete";

  // images: a picture, what shines on it and where it's cut out are one image to the machine
  std::map<std::tuple<const cgltf_image*, const cgltf_image*, int>, std::pair<int, float>> images;      // its number, and how solid it is on average
  std::string problem;
  auto pixels = [&](const cgltf_image* image, int& w, int& h) {
    int parts;
    uint8_t* p = nullptr;
    if (image->buffer_view) p = stbi_load_from_memory(cgltf_buffer_view_data(image->buffer_view), int(image->buffer_view->size), &w, &h, &parts, 4);
    else if (image->uri && std::string(image->uri).compare(0, 5, "data:") != 0) {
      const size_t slash = name.find_last_of("/\\");
      std::string uri = image->uri;
      uri.resize(cgltf_decode_uri(&uri[0]));
      p = stbi_load(((slash == std::string::npos ? "" : name.substr(0, slash + 1)) + uri).c_str(), &w, &h, &parts, 4);
    }
    if (!p) missing.insert("an image that isn't PNG or JPEG");
    return p;
  };
  auto material_of = [&](const cgltf_material* m, const cgltf_texture_view*& view) {
    Material o;
    view = nullptr;
    if (!m) return o;
    const float* factor = nullptr;
    if (m->has_pbr_metallic_roughness) { view = &m->pbr_metallic_roughness.base_color_texture; factor = m->pbr_metallic_roughness.base_color_factor; }
    else if (m->has_pbr_specular_glossiness) { view = &m->pbr_specular_glossiness.diffuse_texture; factor = m->pbr_specular_glossiness.diffuse_factor; }
    if (factor) for (int k = 0; k < 3; k++) o.color[k] = shown(factor[k]);
    o.cutout = m->alpha_mode != cgltf_alpha_mode_opaque; o.both_sides = m->double_sided; o.unlit = m->unlit;
    const bool blend = m->alpha_mode == cgltf_alpha_mode_blend;
    if (blend && factor) o.opacity = factor[3];
    if (m->has_transmission) o.opacity *= 1 - .8f * m->transmission.transmission_factor;      // real glass, without its reflections: mostly clear
    const cgltf_image* color = view && view->texture ? view->texture->image : nullptr;
    const float* e = m->emissive_factor;
    const float shine = std::max({e[0], e[1], e[2]});
    const cgltf_image* glow = shine > 0 && m->emissive_texture.texture ? m->emissive_texture.texture->image : nullptr;
    if (shine > .5f && !m->emissive_texture.texture && !color) { o.unlit = true; for (int k = 0; k < 3; k++) o.color[k] = shown(e[k]); }
    if (!color) { view = nullptr; return o; }
    const int cutoff = m->alpha_mode == cgltf_alpha_mode_mask ? int(m->alpha_cutoff * 255) : blend ? 16 : 0;
    const auto key = std::make_tuple(color, glow, cutoff);
    auto known = images.find(key);
    if (known == images.end()) {
      int w = 0, h = 0, gw = 0, gh = 0, n = -1;
      float solid = 1;
      uint8_t *p = pixels(color, w, h), *g = p && glow ? pixels(glow, gw, gh) : nullptr;
      if (p) {
        std::vector<uint8_t> same;
        if (g) {                                      // the same size as the picture
          same.resize(size_t(w) * h * 4);
          for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) for (int k = 0; k < 3; k++)
            same[(size_t(y) * w + x) * 4 + k] = uint8_t(std::min(255.f, g[(size_t(y) * gh / h * gw + size_t(x) * gw / w) * 4 + k] * shown(std::min(1.f, e[k]))));
        }
        if (blend) {                                  // one opacity for all of it, but for where there's nothing
          double sum = 0, seen = 0;
          int least = 255, most = 0;
          for (size_t i = 3; i < size_t(w) * h * 4; i += 4) if (p[i] >= cutoff) { sum += p[i]; seen++; least = std::min(least, int(p[i])); most = std::max(most, int(p[i])); }
          if (seen) solid = float(sum / seen / 255);
          if (seen && most - least > 64) missing.insert("images that are clearer in some places than in others (they get one opacity)");
        }
        n = scene.add_image(p, w, h, g ? same.data() : nullptr, cutoff);
        if (n < 0) problem = "there isn't enough memory for the images in " + name;
      }
      stbi_image_free(p); stbi_image_free(g);
      known = images.insert({key, {n, solid}}).first;
    }
    o.image = known->second.first; o.opacity *= known->second.second;
    if (o.image < 0) view = nullptr;
    return o;
  };

  // How metal and how rough, from 0 to 1. It can differ all over an image, but a triangle is all one or the other here.
  std::map<const cgltf_image*, std::tuple<int, int, std::vector<uint8_t>>> kinds;
  std::map<std::pair<int, bool>, int> shines;
  auto kind_of = [&](const cgltf_material* m, const Mesh& mesh, size_t t) {
    if (!m || !m->has_pbr_metallic_roughness || m->unlit) return std::make_pair(1.f, 0.f);
    const cgltf_pbr_metallic_roughness& p = m->pbr_metallic_roughness;
    float metal = p.metallic_factor, rough = p.roughness_factor;
    const cgltf_image* image = p.metallic_roughness_texture.texture ? p.metallic_roughness_texture.texture->image : nullptr;
    if (image) {
      if (!kinds.count(image)) {
        int w = 0, h = 0;
        uint8_t* q = pixels(image, w, h);
        kinds[image] = std::make_tuple(w, h, q ? std::vector<uint8_t>(q, q + size_t(w) * h * 4) : std::vector<uint8_t>());
        stbi_image_free(q);
      }
      const auto& [w, h, q] = kinds[image];
      if (!q.empty()) {
        float sum_m = 0, sum_r = 0; int seen = 0;
        const Vertex *a = &mesh.vertices[mesh.indices[t * 3]], *b = &mesh.vertices[mesh.indices[t * 3 + 1]], *c = &mesh.vertices[mesh.indices[t * 3 + 2]];
        for (int i = 0; i < 12; i++) for (int j = 0; i + j < 12; j++) {      // spread out over it, for a fine grille or rust
          const float pb = (float(i) + 1.f / 3) / 12, pc = (float(j) + 1.f / 3) / 12, pa = 1 - pb - pc;
          const float u = pa * a->uv[0] + pb * b->uv[0] + pc * c->uv[0], v = pa * a->uv[1] + pb * b->uv[1] + pc * c->uv[1];
          const int x = std::min(w - 1, int((u - std::floor(u)) * float(w))), y = std::min(h - 1, int((v - std::floor(v)) * float(h)));
          const uint8_t* at = &q[(size_t(y) * size_t(w) + size_t(x)) * 4];
          sum_r += at[1]; sum_m += at[2]; seen++;
        }
        metal *= sum_m / float(255 * seen); rough *= sum_r / float(255 * seen);
      }
    }
    return std::make_pair(rough, metal);
  };
  // Bumps, for a material with an image or for its color alone. They have to lie on the image the same way.
  struct Lean { int number = -1, w = 0, h = 0; float strength = 1; std::vector<uint8_t> pixels; };
  std::map<std::tuple<const cgltf_image*, const cgltf_image*, int, float>, Lean> leans;
  auto uv_of = [](const cgltf_texture_view& v) { return v.has_transform && v.transform.has_texcoord ? v.transform.texcoord : v.texcoord; };
  auto bumps_of = [&](const cgltf_material* m, const Material& to, const cgltf_texture_view*& view) -> const Lean* {
    if (!m || m->unlit || to.unlit || !m->normal_texture.texture || !m->normal_texture.texture->image) return nullptr;
    const cgltf_texture_view& v = m->normal_texture;
    if (!view) view = &v;
    auto same = [&](const cgltf_texture_view& o) {
      if (uv_of(o) != uv_of(*view) || o.has_transform != view->has_transform) return false;
      const cgltf_texture_transform &a = o.transform, &b = view->transform;
      return !o.has_transform || (a.offset[0] == b.offset[0] && a.offset[1] == b.offset[1] && a.scale[0] == b.scale[0] && a.scale[1] == b.scale[1] && a.rotation == b.rotation);
    };
    if (!same(v)) { missing.insert("bumps that don't lie on the material's image the way it does"); return nullptr; }
    const cgltf_image* dark = m->occlusion_texture.texture && same(m->occlusion_texture) ? m->occlusion_texture.texture->image : nullptr;
    const auto key = std::make_tuple((const cgltf_image*)v.texture->image, dark, to.image, float(v.scale));
    auto known = leans.find(key);
    if (known == leans.end()) {
      Lean l;
      l.strength = v.scale;
      int w = 0, h = 0;
      uint8_t *p = pixels(v.texture->image, l.w, l.h), *d = p && dark ? pixels(dark, w, h) : nullptr;
      if (p) {
        l.pixels.assign(p, p + size_t(l.w) * size_t(l.h) * 4);
        std::vector<uint8_t> shades;
        if (d) {
          shades.resize(l.pixels.size());
          for (int y = 0; y < l.h; y++) for (int x = 0; x < l.w; x++)
            shades[(size_t(y) * size_t(l.w) + size_t(x)) * 4] = uint8_t(255 - .6f * m->occlusion_texture.scale * float(255 - d[(size_t(y) * size_t(h) / size_t(l.h) * size_t(w) + size_t(x) * size_t(w) / size_t(l.w)) * 4]));
        }
        l.number = scene.add_bumps(p, l.w, l.h, to.image, v.scale, d ? shades.data() : nullptr);
        if (l.number < 0) problem = "there isn't enough memory for the images in " + name;
      }
      stbi_image_free(p); stbi_image_free(d);
      known = leans.emplace(key, std::move(l)).first;
    }
    return known->second.number < 0 ? nullptr : &known->second;
  };
  // Whether a triangle has bumps to speak of.
  auto flat = [&](const Lean& l, const Mesh& mesh, size_t t) {
    const Vertex *a = &mesh.vertices[mesh.indices[t * 3]], *b = &mesh.vertices[mesh.indices[t * 3 + 1]], *c = &mesh.vertices[mesh.indices[t * 3 + 2]];
    int bumpy = 0;
    for (int i = 0; i < 12; i++) for (int j = 0; i + j < 12; j++) {
      const float pb = (float(i) + 1.f / 3) / 12, pc = (float(j) + 1.f / 3) / 12, pa = 1 - pb - pc;
      const float u = pa * a->uv[0] + pb * b->uv[0] + pc * c->uv[0], v = pa * a->uv[1] + pb * b->uv[1] + pc * c->uv[1];
      const int x = std::min(l.w - 1, int((u - std::floor(u)) * float(l.w))), y = std::min(l.h - 1, int((v - std::floor(v)) * float(l.h)));
      const uint8_t* at = &l.pixels[(size_t(y) * size_t(l.w) + size_t(x)) * 4];
      bumpy += std::max(std::abs(int(at[0]) - 128), std::abs(int(at[1]) - 128)) * l.strength > 13;
    }
    return bumpy < 6;
  };
  // for a recipe: all of a material is one, and its image says how rough and metal it is where
  std::map<const cgltf_image*, int> rough_images;
  auto with_recipe = [&](const cgltf_material* m, Material o, const Lean* lean) {
    o.recipe = recipe; o.images[2] = around; o.images[1] = pattern;
    if (lean) o.images[0] = scene.image_of_bumps(lean->number);
    metal_numbers(o.numbers, 1, 0);
    if (!m || !m->has_pbr_metallic_roughness) return o;
    const cgltf_pbr_metallic_roughness& p = m->pbr_metallic_roughness;
    metal_numbers(o.numbers, p.roughness_factor, p.metallic_factor);
    const cgltf_image* image = p.metallic_roughness_texture.texture ? p.metallic_roughness_texture.texture->image : nullptr;
    if (!image || pattern >= 0) return o;
    if (!rough_images.count(image)) {
      int w = 0, h = 0;
      uint8_t* q = pixels(image, w, h);
      rough_images[image] = q ? scene.add_image(q, w, h, nullptr, 0) : -1;
      stbi_image_free(q);
    }
    o.images[1] = rough_images[image];
    return o;
  };
  std::map<const cgltf_mesh*, std::pair<size_t, size_t>> parts_of;
  for (size_t i = 0; i < f->meshes_count; i++) {
    const size_t first = in.parts.size();
    for (size_t j = 0; j < f->meshes[i].primitives_count; j++) {
      const cgltf_primitive& p = f->meshes[i].primitives[j];
      if (p.type != cgltf_primitive_type_triangles && p.type != cgltf_primitive_type_triangle_strip && p.type != cgltf_primitive_type_triangle_fan) { missing.insert("points and lines"); continue; }
      if (p.targets_count) missing.insert("shapes that morph");
      Inside::Part part;
      const cgltf_texture_view* view;
      part.material = material_of(p.material, view);
      const Lean* lean = bumps_of(p.material, part.material, view);
      const int uv_set = view ? (view->has_transform && view->transform.has_texcoord ? view->transform.texcoord : view->texcoord) : 0;
      bool normals = false, places = false;
      for (size_t a = 0; a < p.attributes_count; a++) {
        const cgltf_attribute& at = p.attributes[a];
        part.rest.vertices.resize(std::max(part.rest.vertices.size(), size_t(at.data->count)));
        if (at.type == cgltf_attribute_type_joints && at.index == 0) part.joints.resize(at.data->count);
        if (at.type == cgltf_attribute_type_weights && at.index == 0) part.weights.resize(at.data->count);
        // reading all at once also handles sparse data
        const size_t each = cgltf_num_components(at.data->type);
        std::vector<float> all(size_t(at.data->count) * each);
        if (at.type != cgltf_attribute_type_joints) cgltf_accessor_unpack_floats(at.data, all.data(), all.size());
        for (size_t k = 0; k < at.data->count; k++) {
          Vertex& v = part.rest.vertices[k];
          const float* n = &all[k * each];
          if (at.type == cgltf_attribute_type_position && each == 3) { std::copy(n, n + 3, v.position); places = true; }
          if (at.type == cgltf_attribute_type_normal && each == 3) { std::copy(n, n + 3, v.normal); normals = true; }
          if (at.type == cgltf_attribute_type_texcoord && at.index == uv_set && each == 2) std::copy(n, n + 2, v.uv);
          if (at.type == cgltf_attribute_type_color && at.index == 0 && each >= 3) for (int q = 0; q < 3; q++) v.color[q] = shown(n[q]);
          if (at.type == cgltf_attribute_type_joints && at.index == 0) cgltf_accessor_read_uint(at.data, k, part.joints[k].data(), 4);
          if (at.type == cgltf_attribute_type_weights && at.index == 0 && each == 4) std::copy(n, n + 4, part.weights[k].begin());
        }
      }
      auto& v = part.rest.vertices;
      if (!places || v.empty()) continue;
      if (part.joints.size() != v.size() || part.weights.size() != v.size()) { part.joints.clear(); part.weights.clear(); }
      if (view && view->has_transform) {
        const cgltf_texture_transform& t = view->transform;
        const float s = std::sin(t.rotation), c = std::cos(t.rotation);
        for (Vertex& q : v) {
          const float a = q.uv[0] * t.scale[0], b = q.uv[1] * t.scale[1];
          q.uv[0] = c * a + s * b + t.offset[0]; q.uv[1] = c * b - s * a + t.offset[1];
        }
      }
      std::vector<uint32_t> order(p.indices ? size_t(p.indices->count) : v.size());
      for (size_t k = 0; k < order.size(); k++) order[k] = p.indices ? uint32_t(cgltf_accessor_read_index(p.indices, k)) : uint32_t(k);
      if (std::any_of(order.begin(), order.end(), [&](uint32_t k) { return k >= v.size(); })) return name + " is damaged: a triangle has a corner that isn't there";
      auto& x = part.rest.indices;
      if (p.type == cgltf_primitive_type_triangles) { x = order; x.resize(x.size() / 3 * 3); }
      else for (size_t k = 2; k < order.size(); k++) {
        if (p.type == cgltf_primitive_type_triangle_fan) x.insert(x.end(), {order[0], order[k - 1], order[k]});
        else x.insert(x.end(), {order[k - 2 + k % 2], order[k - 1 - k % 2], order[k]});
      }
      if (!normals) {                                 // each triangle flat, as glTF asks
        Mesh flat;
        std::vector<std::array<uint32_t, 4>> joints; std::vector<std::array<float, 4>> weights;
        for (size_t t = 0; t + 2 < x.size(); t += 3) {
          const float *a = v[x[t]].position, *b = v[x[t + 1]].position, *c = v[x[t + 2]].position;
          const float d[3] = {b[0] - a[0], b[1] - a[1], b[2] - a[2]}, e[3] = {c[0] - a[0], c[1] - a[1], c[2] - a[2]};
          const float n[3] = {d[1] * e[2] - d[2] * e[1], d[2] * e[0] - d[0] * e[2], d[0] * e[1] - d[1] * e[0]};
          for (int k = 0; k < 3; k++) {
            Vertex q = v[x[t + k]];
            std::copy(n, n + 3, q.normal);
            flat.indices.push_back(uint32_t(flat.vertices.size())); flat.vertices.push_back(q);
            if (!part.joints.empty()) { joints.push_back(part.joints[x[t + k]]); weights.push_back(part.weights[x[t + k]]); }
          }
        }
        part.rest = flat; part.joints = joints; part.weights = weights;
      }
      number_surfaces(part.rest, crease);
      if (recipe >= 0 && !part.material.unlit && part.material.opacity >= 1) {
        part.material = with_recipe(p.material, part.material, lean);
        part.of = in.parts.size(); part.now = part.rest;
        in.parts.push_back(std::move(part));
        continue;
      }
      // a part for each kind of shine. of stays the same, so that outlines don't go in between
      std::map<std::tuple<int, bool, bool>, std::vector<size_t>> split;
      std::vector<std::pair<float, float>> kind(part.rest.indices.size() / 3);
      // what's a bit of both, such as a grille with holes, is all decided together, or it would look patchy
      float both = 0; int many = 0;
      auto mixed = [](float metal) { return metal > .2f && metal < .8f; };
      for (size_t t = 0; t < kind.size(); t++) { kind[t] = kind_of(p.material, part.rest, t); if (mixed(kind[t].second)) { both += kind[t].second; many++; } }
      for (size_t t = 0; t < kind.size(); t++) {
        const float rough = kind[t].first, metal = mixed(kind[t].second) ? both / float(many) : kind[t].second;
        const int step = rough < .2f ? 0 : rough < .4f ? 1 : rough < .65f ? 2 : 3;
        split[{step, metal > .5f, false}].push_back(t);
      }
      // Shiny things without bumps to speak of keep their sharp reflections. What shines alike is decided together, or it would look patchy
      if (lean) for (int step = 0; step < 4; step++) for (bool metal : {false, true}) {
        const auto at = split.find({step, metal, false});
        if (at == split.end()) continue;
        size_t bumpy = 0;
        for (size_t t : at->second) bumpy += !flat(*lean, part.rest, t);
        if (float(bumpy) <= float(at->second.size()) * (step == 3 ? 0.f : .5f)) continue;
        split[{step, metal, true}] = at->second;
        split.erase(at);
      }
      const size_t of = in.parts.size();
      for (auto& s : split) {
        Inside::Part piece;
        piece.of = of; piece.material = part.material;
        const std::pair<int, bool> shine = {std::get<0>(s.first), std::get<1>(s.first)};
        if (shine.first < 3 || shine.second) {
          if (!shines.count(shine)) { static const float rough[4] = {.08f, .3f, .5f, .8f}; shines[shine] = scene.add_shine(rough[shine.first], shine.second); }
          piece.material.shine = shines[shine];
        }
        if (std::get<2>(s.first)) piece.material.bumps = lean->number;
        std::vector<uint32_t> moved(part.rest.vertices.size(), ~0u);
        std::map<uint32_t, uint32_t> renamed;
        for (size_t t : s.second) {
          for (size_t k = t * 3; k < t * 3 + 3; k++) {
            const uint32_t old = part.rest.indices[k];
            if (moved[old] == ~0u) {
              moved[old] = uint32_t(piece.rest.vertices.size()); piece.rest.vertices.push_back(part.rest.vertices[old]);
              piece.rest.places.push_back(renamed.insert({part.rest.places[old], uint32_t(renamed.size())}).first->second);
              if (!part.joints.empty()) { piece.joints.push_back(part.joints[old]); piece.weights.push_back(part.weights[old]); }
            }
            piece.rest.indices.push_back(moved[old]);
          }
          piece.rest.surfaces.push_back(part.rest.surfaces[t]);
        }
        piece.now = piece.rest;
        in.parts.push_back(std::move(piece));
      }
    }
    parts_of[&f->meshes[i]] = {first, in.parts.size()};
  }
  if (!problem.empty()) return problem;

  for (size_t i = 0; i < f->nodes_count; i++) {
    const cgltf_node& n = f->nodes[i];
    Inside::Local l;
    std::copy(n.translation, n.translation + 3, l.move); std::copy(n.rotation, n.rotation + 4, l.turn); std::copy(n.scale, n.scale + 3, l.size);
    l.fixed = n.has_matrix; std::copy(n.matrix, n.matrix + 16, l.matrix.begin());
    in.rest.push_back(l);
  }
  // only what is in the scene
  std::vector<const cgltf_node*> todo;
  const cgltf_scene* s = f->scene ? f->scene : f->scenes_count ? f->scenes : nullptr;
  if (s) todo.assign(s->nodes, s->nodes + s->nodes_count);
  else for (size_t i = 0; i < f->nodes_count; i++) if (!f->nodes[i].parent) todo.push_back(&f->nodes[i]);
  for (size_t i = 0; i < todo.size(); i++) {
    const cgltf_node* n = todo[i];
    todo.insert(todo.end(), n->children, n->children + n->children_count);
    if (n->mesh) for (size_t k = parts_of[n->mesh].first; k < parts_of[n->mesh].second; k++) in.placed.push_back({size_t(n - f->nodes), k, n->skin});
  }
  // a skinned part's corners differ for every place it's in, so each needs a copy of its own
  std::set<size_t> used;
  for (auto& p : in.placed) if (!used.insert(p.part).second && p.skin) { in.parts.push_back(in.parts[p.part]); p.part = in.parts.size() - 1; }
  if (in.placed.empty()) return "there is nothing to draw in " + name;
  for (auto& m : missing) left_out += (left_out.empty() ? "" : ", ") + m;
  pose(-1, 0);
  return "";
}

int Model::animations() const { return in_->file ? int(in_->file->animations_count) : 0; }
std::string Model::animation_name(int n) const { return n >= 0 && n < animations() && in_->file->animations[n].name ? in_->file->animations[n].name : ""; }
float Model::animation_seconds(int n) const { return n >= 0 && n < animations() ? Inside::ends(in_->file->animations[n]) : 0; }

void Model::pose(int animation, float seconds) {
  Inside& in = *in_;
  if (!in.file) return;
  std::vector<Inside::Local> local = in.rest;
  if (animation >= 0 && animation < animations()) {
    const cgltf_animation& a = in.file->animations[animation];
    const float length = Inside::ends(a);
    if (length > 0) seconds -= std::floor(seconds / length) * length;
    for (size_t i = 0; i < a.channels_count; i++) {
      const cgltf_animation_channel& c = a.channels[i];
      if (!c.target_node) continue;
      Inside::Local& l = local[size_t(c.target_node - in.file->nodes)];
      if (c.target_path == cgltf_animation_path_type_translation) Inside::sample(*c.sampler, seconds, l.move, 3);
      if (c.target_path == cgltf_animation_path_type_rotation) Inside::sample(*c.sampler, seconds, l.turn, 4);
      if (c.target_path == cgltf_animation_path_type_scale) Inside::sample(*c.sampler, seconds, l.size, 3);
    }
  }
  in.world.resize(local.size());
  for (size_t i = 0; i < local.size(); i++) in.world[i] = in.place_of(local, i);
  for (auto& p : in.placed) {
    Inside::Part& part = in.parts[p.part];
    if (!p.skin || part.joints.empty()) continue;
    std::vector<Matrix> bones(p.skin->joints_count);
    for (size_t i = 0; i < bones.size(); i++) {
      Matrix back = identity();
      if (p.skin->inverse_bind_matrices) cgltf_accessor_read_float(p.skin->inverse_bind_matrices, i, back.data(), 16);
      bones[i] = in.world[size_t(p.skin->joints[i] - in.file->nodes)] * back;
    }
    for (size_t i = 0; i < part.rest.vertices.size(); i++) {
      const Vertex& r = part.rest.vertices[i];
      float place[3] = {}, normal[3] = {};
      for (int k = 0; k < 4; k++) {
        const float w = part.weights[i][k];
        if (w == 0 || part.joints[i][k] >= bones.size()) continue;
        const Matrix& b = bones[part.joints[i][k]];
        for (int q = 0; q < 3; q++) {
          place[q] += w * (b[q] * r.position[0] + b[4 + q] * r.position[1] + b[8 + q] * r.position[2] + b[12 + q]);
          normal[q] += w * (b[q] * r.normal[0] + b[4 + q] * r.normal[1] + b[8 + q] * r.normal[2]);
        }
      }
      std::copy(place, place + 3, part.now.vertices[i].position); std::copy(normal, normal + 3, part.now.vertices[i].normal);
    }
  }
}

void Model::draw(Scene& scene, const Matrix& model, int shift) const {
  // a different start for each part, so that parts that touch get a line between them
  for (auto& p : in_->placed) {
    const Inside::Part& part = in_->parts[p.part];
    const bool skinned = p.skin && !part.joints.empty();
    scene.draw(part.now, part.material, skinned ? model : model * in_->world[p.node], shift + int(part.of * 4 + p.node));
  }
}

void Model::shadow(Scene& scene, const Matrix& model, const Ground& ground) const {
  for (auto& p : in_->placed) {
    const Inside::Part& part = in_->parts[p.part];
    scene.shadow(part.now, part.material, p.skin && !part.joints.empty() ? model : model * in_->world[p.node], ground);
  }
}

void Model::cast(Scene& scene, const Matrix& model) const {
  for (auto& p : in_->placed) {
    const Inside::Part& part = in_->parts[p.part];
    scene.cast(part.now, part.material, p.skin && !part.joints.empty() ? model : model * in_->world[p.node]);
  }
}

void Model::bounds(float low[3], float high[3]) const {
  for (int k = 0; k < 3; k++) { low[k] = 1e30f; high[k] = -1e30f; }
  for (auto& p : in_->placed) {
    const Inside::Part& part = in_->parts[p.part];
    const Matrix m = p.skin && !part.joints.empty() ? identity() : in_->world[p.node];
    for (uint32_t i : part.now.indices) {
      const float* v = part.now.vertices[i].position;
      for (int k = 0; k < 3; k++) {
        const float at = m[k] * v[0] + m[4 + k] * v[1] + m[8 + k] * v[2] + m[12 + k];
        low[k] = std::min(low[k], at); high[k] = std::max(high[k], at);
      }
    }
  }
}
size_t Model::triangles() const {
  size_t n = 0;
  for (auto& p : in_->placed) n += in_->parts[p.part].now.indices.size() / 3;
  return n;
}

}  // namespace sloppy
