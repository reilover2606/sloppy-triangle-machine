/* The simulator page's field of rocks, and four rock textures. sim/scene.js makes
 * the same scene for the other tests.
 *
 * A board's processor and a PC must get exactly the same triangles. Adding,
 * multiplying, dividing and square roots round the same everywhere, but sines may
 * not, and some processors merge a multiply and an add into one step that rounds
 * once instead of twice. Hence fp-contract=off, and our own sine. The rest lets
 * it build without a math library. */
#pragma GCC optimize("O2,fp-contract=off,no-math-errno")
#include "demo.h"
#include "pattern.h"
#ifdef __cplusplus
#include <cmath>
using std::sqrt;
#else
#define sqrt __builtin_sqrt
#endif

typedef struct { double x, y, z; } vec;
enum { CORNERS = 642, FACES = 1280 };                  /* of the fullest version */
typedef struct {
  vec at[CORNERS], normal[CORNERS];
  uint16_t face[4][FACES][3];
  double error[3];
} shape;
static shape shapes[3];

static double down(double v) { const double w = (double)(int32_t)v; return w > v ? w - 1 : w; }     /* floor */
static double up(double v) { return -down(-v); }
static double size_of(double v) { return v < 0 ? -v : v; }
static double sine(double a) {                         /* a from -10 to 10 */
  const double pi = 3.14159265358979323846;
  double term, sum; int i;
  while (a > pi) a -= 2 * pi;
  while (a < -pi) a += 2 * pi;
  term = sum = a;
  for (i = 1; i < 14; i++) { term = -term * a * a / ((2 * i) * (2 * i + 1)); sum += term; }
  return sum;
}
static double hash(int32_t x, int32_t y, int32_t z) {
  uint32_t n = (uint32_t)x * 374761393u ^ (uint32_t)y * 668265263u ^ (uint32_t)z * 873357470u;
  n = (n ^ n >> 13) * 1274126177u;
  return (n ^ n >> 16) / 4294967295.0;
}
static double mix(double a, double b, double t) { return a + (b - a) * t; }
static double noise(double x, double y, double z) {
  const double fx = down(x), fy = down(y), fz = down(z);
  const int32_t X = (int32_t)fx, Y = (int32_t)fy, Z = (int32_t)fz;
  double f[2]; int k;
  x -= fx; y -= fy; z -= fz;
  x *= x * (3 - 2 * x); y *= y * (3 - 2 * y); z *= z * (3 - 2 * z);
  for (k = 0; k < 2; k++)
    f[k] = mix(mix(hash(X, Y, Z + k), hash(X + 1, Y, Z + k), x), mix(hash(X, Y + 1, Z + k), hash(X + 1, Y + 1, Z + k), x), y);
  return mix(f[0], f[1], z);
}
static vec unit(vec v) {
  const double l = sqrt(v.x * v.x + v.y * v.y + v.z * v.z);
  v.x /= l; v.y /= l; v.z /= l;
  return v;
}

/* A ball of 20 faces, split in four three times, then pushed into a rock. */
static void make_shape(shape *s, double seed) {
  static const uint8_t first[20][3] = {{0,11,5},{0,5,1},{0,1,7},{0,7,10},{0,10,11},{1,5,9},{5,11,4},{11,10,2},{10,7,6},{7,1,8},
                                       {3,9,4},{3,4,2},{3,2,6},{3,6,8},{3,8,9},{4,9,5},{2,4,11},{6,2,10},{8,6,7},{9,8,1}};
  static uint16_t parent[CORNERS][2];
  const double t = (1 + sqrt(5)) / 2;
  double step[4] = {0, 0, 0, 0};
  int corners = 12, start[5] = {0, 12, 12, 12, 12}, l, i, k, faces = 20;
  for (i = 0; i < 12; i++) {
    const double a = i % 4 < 2 ? t : -t, b = i % 2 ? 1 : -1;
    vec v;
    if (i < 4) { v.x = b; v.y = a; v.z = 0; } else if (i < 8) { v.x = 0; v.y = b; v.z = a; } else { v.x = a; v.y = 0; v.z = b; }
    s->at[i] = unit(v);
  }
  for (i = 0; i < 20; i++) for (k = 0; k < 3; k++) s->face[0][i][k] = first[i][k];
  for (l = 1; l < 4; l++) {
    start[l] = corners;
    for (i = 0; i < faces; i++) {
      const uint16_t *f = s->face[l - 1][i];
      uint16_t m[3], (*to)[3] = &s->face[l][i * 4];
      for (k = 0; k < 3; k++) {                        /* the middle of each side, shared with the face next door */
        uint16_t a = f[k], b = f[(k + 1) % 3], j;
        if (a > b) { const uint16_t swap = a; a = b; b = swap; }
        for (j = (uint16_t)start[l]; j < corners && (parent[j][0] != a || parent[j][1] != b); j++) {}
        if (j == corners) {
          vec v;
          v.x = s->at[a].x + s->at[b].x; v.y = s->at[a].y + s->at[b].y; v.z = s->at[a].z + s->at[b].z;
          s->at[j] = unit(v); parent[j][0] = a; parent[j][1] = b; corners++;
        }
        m[k] = j;
      }
      for (k = 0; k < 3; k++) { to[k][0] = f[k]; to[k][1] = m[k]; to[k][2] = m[(k + 2) % 3]; to[3][k] = m[k]; }
    }
    faces *= 4;
  }
  start[4] = corners;
  for (i = 0; i < corners; i++) {
    const vec v = s->at[i];
    const double r = .72 + .62 * noise(v.x * 1.3 + seed * 9, v.y * 1.3 + 5, v.z * 1.3 + seed)
                         + .2 * noise(v.x * 3.2 + seed, v.y * 3.2 + seed * 3, v.z * 3.2), y = v.y * .85 * r;
    s->at[i].x = v.x * 1.15 * r; s->at[i].y = (y > -.35 ? y : -.35) + .35; s->at[i].z = v.z * r;
    s->normal[i].x = s->normal[i].y = s->normal[i].z = 0;
  }
  /* how far leaving out a version's new corners can move the surface */
  for (l = 1; l < 4; l++) for (i = start[l]; i < start[l + 1]; i++) {
    const vec *a = &s->at[parent[i][0]], *b = &s->at[parent[i][1]], *v = &s->at[i];
    const double x = v->x - (a->x + b->x) / 2, y = v->y - (a->y + b->y) / 2, z = v->z - (a->z + b->z) / 2, d = sqrt(x * x + y * y + z * z);
    if (d > step[l]) step[l] = d;
  }
  s->error[2] = step[3]; s->error[1] = step[2] + step[3]; s->error[0] = step[1] + step[2] + step[3];
  for (i = 0; i < FACES; i++) {
    const uint16_t *f = s->face[3][i];
    const vec p = s->at[f[0]], q = s->at[f[1]], r = s->at[f[2]];
    const double ux = q.x - p.x, uy = q.y - p.y, uz = q.z - p.z, vx = r.x - p.x, vy = r.y - p.y, vz = r.z - p.z;
    for (k = 0; k < 3; k++) {
      vec *n = &s->normal[f[k]];
      n->x += uy * vz - uz * vy; n->y += uz * vx - ux * vz; n->z += ux * vy - uy * vx;
    }
  }
  for (i = 0; i < corners; i++) s->normal[i] = unit(s->normal[i]);
}

static int32_t seed;
static double chance(void) {                           /* 0 to 0.999 */
  seed = (int32_t)((uint32_t)seed * 48271u) % 2147483647;
  return (uint32_t)seed % 1000u / 1000.0;
}
static int32_t nearest(double v, int32_t lowest, int32_t highest) {
  v = down(v + .5);
  return v < lowest ? lowest : v > highest ? highest : (int32_t)v;
}

/* Writes every version of every rock in view, nearest rock first. */
int rocks_make(int width, demo_rock *rock, uint32_t address, uint32_t record, uint32_t *end) {
  const double size = width / 360., focal = 330 * size, horizon = 78 * size, eye = 2.1;
  struct { const shape *k; double x, z, s, a; } all[DEMO_ROCKS], swap;
  int n = 0, count = 0, r, i, j, l;
  double depth = 5.2;
  make_shape(&shapes[0], 1); make_shape(&shapes[1], 2); make_shape(&shapes[2], 5);
  seed = 7;
  for (r = 0; r < 8; r++, depth *= 1.36) for (i = 0; i < 3 + r; i++, n++) {
    all[n].k = &shapes[(i + r) % 3];
    all[n].s = .62 + .5 * chance();
    all[n].z = depth + (chance() - .5) * depth * .18;
    all[n].x = ((i + .5) / (3 + r) - .5) * depth * 1.25 + (chance() - .5) * depth * .1;
    all[n].a = chance() * 6.28;
  }
  for (i = 1; i < n; i++) for (j = i; j > 0 && all[j - 1].z > all[j].z; j--) { swap = all[j]; all[j] = all[j - 1]; all[j - 1] = swap; }
  for (r = 0; r < n; r++) {
    static sloppy_corner corner[CORNERS];
    const shape *k = all[r].k;
    const double s = all[r].s, away = size_of(all[r].x) * focal / all[r].z;
    const double c = sine(all[r].a + 3.14159265358979323846 / 2), b = sine(all[r].a);
    double fog = (all[r].z - 8) / 90;
    demo_rock *o = &rock[count];
    int u0, v0;
    if (away > width / 2. + 2.2 * focal / all[r].z * s) continue;
    count++;
    u0 = 1024 + count * 379 % 1000; v0 = 1024 + count * 617 % 1000;
    fog = fog < 0 ? 0 : fog > .5 ? .5 : fog;
    for (i = 0; i < CORNERS; i++) {
      const vec p = k->at[i], m = k->normal[i];
      const double z = all[r].z + (c * p.z - b * p.x) * s;
      double light = (c * m.x + b * m.z) * -.5 + m.y * .72 + (c * m.z - b * m.x) * -.48;
      light = .2 + .95 * (light > 0 ? light : 0);
      corner[i].x = (int16_t)nearest((width / 2. + focal * (all[r].x + (c * p.x + b * p.z) * s) / z) * 16, -32767, 32767);
      corner[i].y = (int16_t)nearest((horizon + focal * (eye - p.y * s) / z) * 16, -32767, 32767);
      corner[i].z = (uint16_t)nearest(3 / z * 65535, 1, 65535);
      corner[i].r = (uint8_t)nearest((34 + 165 * light) * (1 - fog) + 236 * fog, 0, 255);
      corner[i].g = (uint8_t)nearest((18 + 100 * light) * (1 - fog) + 160 * fog, 0, 255);
      corner[i].b = (uint8_t)nearest((46 + 122 * light) * (1 - fog) + 84 * fog, 0, 255);
    }
    for (l = 0; l < 3; l++) o->errors[l] = (uint16_t)up(k->error[l] * 4096);    /* up, never down */
    o->scale = (uint16_t)up(focal * s * 16);
    o->distance = (uint32_t)(all[r].z * 4096);
    for (l = 0; l < 4; l++) {
      const int faces = 20 << 2 * l;
      o->address[l] = address; o->count[l] = (uint32_t)faces;
      for (i = 0; i < faces; i++, address += record) {
        /* Which way the texture lies goes by the simplest version's face, so that
         * every version wears it the same way. */
        const uint16_t *f = k->face[l][i], *big = k->face[0][i / (faces / 20)];
        const vec p = k->at[big[0]], q = k->at[big[1]], t = k->at[big[2]];
        const double x = size_of(p.x + q.x + t.x), y = size_of(p.y + q.y + t.y), z = size_of(p.z + q.z + t.z);
        const int side = x >= y && x >= z ? 0 : y >= z ? 1 : 2;
        sloppy_corner out[3];
        for (j = 0; j < 3; j++) {
          const int at = f[j ? 3 - j : 0];             /* the last two swapped, because y points down */
          const double w[5] = {k->at[at].x, k->at[at].y, k->at[at].z, k->at[at].x, k->at[at].y};
          out[j] = corner[at];
          out[j].u = (uint16_t)nearest((u0 + 512 * w[side + 1]) * 16, 0, 65535);
          out[j].v = (uint16_t)nearest((v0 + 512 * w[side == 2 ? 1 : side + 2]) * 16, 0, 65535);
        }
        sloppy_put(demo_memory(address), record, out);
      }
    }
  }
  *end = address;
  return count;
}

/* Bumps of every size from 256 texels down to 2, around the middle gray, with the
 * smaller sizes after each. The order is what rtl/texture_unit.v reads: blocks of
 * 4x4 texels, placed so that near blocks are near in memory. */
void rocks_textures(uint8_t *to, void *scratch) {
  float *sum = (float *)scratch, *grid = sum + (1 << 20);
  uint8_t *gray = (uint8_t *)(grid + (1 << 18));
  uint32_t random = 99; int image, step, x, y, l, i, b;
  for (image = 0; image < 4; image++) {
    uint8_t *start = to + ((uint32_t)image << 23);
    for (i = 0; i < 1 << 20; i++) sum[i] = 0;
    for (step = 256; step >= 2; step /= 2) {
      const int n = 1024 / step;
      for (i = 0; i < n * n; i++) {
        random ^= random << 13; random ^= random >> 17; random ^= random << 5;
        grid[i] = (float)((int)(random % 2001u) - 1000) / 1000.f;
      }
      for (y = 0; y < 1024; y++) for (x = 0; x < 1024; x++) {
        const int X = x / step, Y = y / step, X1 = (X + 1) % n, Y1 = (Y + 1) % n;
        const float fx = (float)(x % step) / (float)step, fy = (float)(y % step) / (float)step;
        const float top = grid[Y * n + X] * (1 - fx) + grid[Y * n + X1] * fx, low = grid[Y1 * n + X] * (1 - fx) + grid[Y1 * n + X1] * fx;
        sum[y * 1024 + x] += 22 * (top * (1 - fy) + low * fy);
      }
    }
    for (i = 0; i < 1 << 20; i++) { const float v = 128 + sum[i]; gray[i] = (uint8_t)(v < 0 ? 0 : v > 255 ? 255 : v); }
    for (l = 0; l < 9; l++) {
      const int w = 1024 >> l;
      if (l) for (y = 0; y < w; y++) for (x = 0; x < w; x++) {        /* in place: writing never passes reading */
        const uint8_t *p = gray + (2 * y * 2 * w + 2 * x);
        gray[y * w + x] = (uint8_t)((p[0] + p[1] + p[2 * w] + p[2 * w + 1] + 2) / 4);
      }
      for (y = 0; y < w; y++) for (x = 0; x < w; x++) {
        const uint32_t texel = gray[y * w + x] * 0x10101u; uint32_t block = 0;
        for (b = 0; b < 8; b++) block |= ((uint32_t)(x / 4) >> b & 1) << 2 * b | ((uint32_t)(y / 4) >> b & 1) << (2 * b + 1);
        memcpy(start + block * 64 + (uint32_t)(y % 4 * 4 + x % 4) * 4, &texel, 4);
      }
      start += w * w * 4;
    }
  }
}

/* Only its full size: styles never ask for smaller ones here. */
void rocks_pattern(uint8_t *to) {
  uint32_t x, y;
  memset(to, 0, sloppy_texture_bytes(2));
  for (y = 0; y < 256; y++) for (x = 0; x < 256; x++) {
    const uint32_t texel = sloppy_pattern((int)x, (int)y);
    memcpy(to + sloppy_texel(2, 0, x, y), &texel, 4);
  }
}
