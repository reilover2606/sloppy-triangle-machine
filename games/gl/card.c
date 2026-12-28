/* A small OpenGL 1.1 for the sloppy triangle machine, in the spirit of the "MiniGL" drivers of 1997: only what one renderer needs, which is
 * Quake III's. That draws everything as lists of triangles, each several times over with another texture, and a rule for how each time goes
 * onto what's there: replace it, multiply it, add to it, or cover part of it.
 *
 * The machine works differently. It has no picture to draw onto until a tile is finished, and a pixel is one solid thing with two see-through
 * layers in front. So this collects all the times that the same triangles are drawn, and works out what they come to:
 *
 *   texture, times light map             one solid triangle, whose light is the light map
 *   ... then a glow, or a lamp's light   and a layer that adds light, just in front of it
 *   ... then a multiplication            goes into all of the above
 *   smoke, glass, writing                a layer whose recipe says how much it hides
 *   scorch marks, shadows                a layer that adds nothing and hides some
 *
 * What it can't do: colored glass (it hides red, green and blue alike), mirrors, and more than two textures at once: the third becomes a
 * color in the corners. */
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "../squeezed.h"
#include "card.h"

enum { G_ZERO = 0, G_ONE = 1, G_TRIANGLES = 4, G_TRIANGLE_STRIP = 5, G_TRIANGLE_FAN = 6, G_QUADS = 7, G_POLYGON = 9, G_DEPTH_BIT = 0x100,
       G_SRC_COLOR = 0x300, G_LESS_SRC_COLOR, G_SRC_ALPHA, G_LESS_SRC_ALPHA, G_DST_ALPHA, G_LESS_DST_ALPHA, G_DST_COLOR, G_LESS_DST_COLOR,
       G_FRONT = 0x404, G_BACK = 0x405, G_LESS = 0x201, G_GREATER = 0x204, G_GEQUAL = 0x206, G_CULL_FACE = 0xb44, G_DEPTH_TEST = 0xb71, G_ALPHA_TEST = 0xbc0, G_BLEND = 0xbe2,
       G_TEXTURE_SIZE = 0xd33, G_TEXTURE_2D = 0xde1, G_UBYTE = 0x1401, G_UINT = 0x1405, G_PROJECTION = 0x1701, G_RGB = 0x1907, G_REPLACE = 0x1e01,
       G_VENDOR = 0x1f00, G_RENDERER, G_VERSION, G_EXTENSIONS, G_ENV_MODE = 0x2200, G_WRAP_S = 0x2802, G_REPEAT = 0x2901, G_POLYGON_OFFSET = 0x8037,
       G_VERTICES = 0x8074, G_COLORS = 0x8076, G_COORDS = 0x8078, G_UNIT0 = 0x84c0, G_UNITS = 0x84e2, G_ADD = 0x104, G_STENCIL_TEST = 0xb90 };
typedef struct { uint8_t r, g, b, a; } rgba;

static int width, height, brighter;
static uint32_t list_at, extras_at, recipe_at, materials_at, textures_at, textures_end, textures_free;
gl_card_counts gl_card_last;
static gl_card_counts now;
int gl_card_veils;

/* ---------------------------------------------------------------- textures ---- */

/* What the machine needs of one picture depends on how it's drawn. Each of these is made when it's first asked for */
enum form { PLAIN, HOLES_ZERO, HOLES_BELOW, HOLES_ABOVE, TIMES_ALPHA, ALPHA, BRIGHTNESS, DARKNESS, LIGHT, FORMS };        /* LIGHT: PLAIN, but never squeezed: light maps can't be */
typedef struct {
  rgba *pixels;                    /* a square, side texels wide */
  int side, w, h, clamps, clear;   /* clear: some of it isn't opaque */
  int changes;                     /* parts of it have been replaced since it was loaded */
  uint32_t made[FORMS];            /* what to put in a triangle, or 0 */
  uint8_t old[FORMS];              /* the picture has changed since */
  float average[3]; int averaged;
} picture;
enum { PICTURES = 8192 };
static picture pictures[PICTURES];
static int live;                   /* how many there are */

static int log_of(int size) { int l = 0; while (1 << l < size) l++; return l; }
static rgba shaped(rgba c, int form) {
  const int bright = (c.r * 3 + c.g * 5 + c.b * 2 + 5) / 10;
  switch (form) {
    case HOLES_ZERO: c.a = c.a ? 255 : 0; break;
    case HOLES_BELOW: c.a = c.a >= 128 ? 255 : 0; break;
    case HOLES_ABOVE: c.a = c.a < 128 ? 255 : 0; break;
    case TIMES_ALPHA: c.r = (uint8_t)((c.r * c.a + 127) / 255); c.g = (uint8_t)((c.g * c.a + 127) / 255); c.b = (uint8_t)((c.b * c.a + 127) / 255); c.a = 255; break;
    case ALPHA: c.r = c.g = c.b = c.a; c.a = 255; break;
    case BRIGHTNESS: c.r = c.g = c.b = (uint8_t)bright; c.a = 255; break;
    case DARKNESS: c.r = c.g = c.b = (uint8_t)(255 - bright); c.a = 255; break;
    default: c.a = 255;
  }
  return c;
}
static uint32_t texture_of(picture *p, int form) {
  const int smaller = 10 - log_of(p->side);
  static rgba canvas[1024 * 1024];
  static uint32_t texels[1024 * 1024];
  int squeezed;
  uint32_t at;
  int size, level, x, y;
  if (p->made[form] && !p->old[form]) return p->made[form];
  /* One that changes stays as it is from then on: squeezing it again and again would take the processor too long */
  if (p->made[form] & 16 && p->changes) p->made[form] = 0;
  squeezed = p->made[form] ? p->made[form] >> 4 & 1 : form != LIGHT && !p->changes && squeezable((uint32_t)smaller, 1, 0);
  if (!p->made[form]) {
    at = (textures_free + 63) & ~63u;
    if (at + picture_bytes((uint32_t)smaller, squeezed) > textures_end) { printf("FAILED: the textures don't fit\n"); exit(1); }
    textures_free = at + picture_bytes((uint32_t)smaller, squeezed);
    p->made[form] = picture_name(at, (uint32_t)smaller, squeezed);
  } else at = (p->made[form] & ~63u) + sloppy_level_start(0, (uint32_t)smaller) / (squeezed ? 8 : 1);
  p->old[form] = 0;
  for (x = 0; x < p->side * p->side; x++) canvas[x] = shaped(p->pixels[x], form);
  for (size = p->side, level = 0; size >= 4; size /= 2, level++) {
    for (x = 0; x < size * size; x++) { const rgba c = canvas[x]; texels[x] = (uint32_t)c.r << 16 | (uint32_t)c.g << 8 | c.b | (c.a >= 128 ? 255u << 24 : 0); }
    put_level(card_memory(at), (uint32_t)smaller, (uint32_t)level, size, texels, squeezed, 0);
    for (y = 0; y < size / 2; y++) for (x = 0; x < size / 2; x++) {        /* half the size. Each row is read before it's written */
      const rgba *a = &canvas[2 * y * size + 2 * x], *b = a + size;
      rgba c;
      c.r = (uint8_t)((a[0].r + a[1].r + b[0].r + b[1].r + 2) / 4); c.g = (uint8_t)((a[0].g + a[1].g + b[0].g + b[1].g + 2) / 4);
      c.b = (uint8_t)((a[0].b + a[1].b + b[0].b + b[1].b + 2) / 4); c.a = (uint8_t)((a[0].a + a[1].a + b[0].a + b[1].a + 2) / 4);
      canvas[y * (size / 2) + x] = c;
    }
  }
  card_flush(at, picture_bytes((uint32_t)smaller, squeezed));
  return p->made[form];
}
/* its color all in all, as part of 1 */
static const float *average(picture *p) {
  double sum[3] = {0, 0, 0};
  int i, k;
  if (p->averaged) return p->average;
  for (i = 0; i < p->side * p->side; i++) { sum[0] += p->pixels[i].r; sum[1] += p->pixels[i].g; sum[2] += p->pixels[i].b; }
  for (k = 0; k < 3; k++) p->average[k] = (float)(sum[k] / (255. * p->side * p->side));
  p->averaged = 1;
  return p->average;
}
/* its color around one place */
static void sample(const picture *p, float s, float t, float out[3]) {
  const int step = p->side / 16 > 1 ? p->side / 16 : 1, x = (int)floorf(s * (float)p->side), y = (int)floorf(t * (float)p->side);
  int i, j, sum[3] = {0, 0, 0};
  for (j = 0; j < 4; j++) for (i = 0; i < 4; i++) {
    const rgba c = p->pixels[((y + (j - 2) * step / 4) & (p->side - 1)) * p->side + ((x + (i - 2) * step / 4) & (p->side - 1))];
    sum[0] += c.r; sum[1] += c.g; sum[2] += c.b;
  }
  for (i = 0; i < 3; i++) out[i] = (float)sum[i] / (16 * 255.f);
}

/* ------------------------------------------------------------------- state ---- */

static struct { const uint8_t *at; int stride, on; } vertices, colors, coords[2];
static struct { int bound, on, env; } unit[2];
static int active, client_active, matrix_mode, blending, from, onto, alpha_test, alpha_rule, culling, cull_side, depth_test, depth_write, offset, seen, locked;
static float alpha_level, plain_color[4] = {1, 1, 1, 1}, near_end, far_end = 1;
static float stack[2][8][16];
static int depth_of[2];
static int view_x, view_y, view_w, view_h;
/* writing and the status bar: whatever comes later is in front */
static int flat(void) { return !depth_test || stack[1][depth_of[1]][11] == 0; }
#define MATRIX stack[matrix_mode][depth_of[matrix_mode]]

/* ------------------------------------------------------------ onto the list ---- */

/* seen from the camera and stretched to its view, as OpenGL has it; its color, 1 for all of it; and places on two pictures */
typedef struct { float p[4], c[4], s[2], l[2]; } corner;
enum { NUMBERS = 12, MOST = 40 };
typedef struct {
  sloppy_look look;
  int side, lit, mixed, perspective, two_sided, clamps, cut_picture, cut_light;
  float step, scale;               /* how much in front; what the color is multiplied by */
  float world;                     /* light map texels a unit, or 0 */
  uint32_t material, veil;                                         /* for mixed: its recipe's, or the picture that says how much it hides */
} drawing;
static float flat_at, slab, slab_size;        /* where the next flat thing goes, and the next view into the world */
static int used, sky, sky_last, sky_deep, sky_first;

static void screen(const corner *c, const drawing *d, double out[3]) {
  const double over = 1 / (double)c->p[3];
  double z;
  out[0] = view_x + (c->p[0] * over + 1) / 2 * view_w; out[1] = height - (view_y + (c->p[1] * over + 1) / 2 * view_h);
  if (d->perspective) z = (1 - far_end) + (far_end - near_end) * stack[1][depth_of[1]][14] / (stack[1][depth_of[1]][10] - 1) * over;
  else z = 0;
  out[2] = z;
}
static float bounded(float v, float most) { return v < 0 ? 0 : v > most ? most : v; }

static void put(const corner *a, const corner *b, const corner *c, const drawing *d) {
  const corner *t[3];
  double at[3][3], turn;
  sloppy_corner out[3];
  sloppy_look look = d->look;
  float s0 = 1e9f, t0 = 1e9f;
  int k;
  t[0] = a; t[1] = b; t[2] = c;
  for (k = 0; k < 3; k++) screen(t[k], d, at[k]);
  turn = (at[1][0] - at[0][0]) * (at[2][1] - at[0][1]) - (at[1][1] - at[0][1]) * (at[2][0] - at[0][0]);
  if (turn == 0 || (!d->two_sided && (cull_side == G_BACK) == (turn > 0))) return;
  if (used == GL_CARD_TRIANGLES) { now.dropped++; return; }
  if (turn < 0) {
    const corner *swap = t[1]; t[1] = t[2]; t[2] = swap;
    for (k = 0; k < 3; k++) { const double v = at[1][k]; at[1][k] = at[2][k]; at[2][k] = v; }
  }
  for (k = 0; k < 3; k++) { s0 = fminf(s0, t[k]->s[0]); t0 = fminf(t0, t[k]->s[1]); }
  s0 = floorf(s0); t0 = floorf(t0);
  if (d->clamps) s0 = t0 = 0;
  for (k = 0; k < 3; k++) {
    double z;
    const float most = d->clamps ? (float)d->side - .0625f : 4095.9f;
    if (flat()) z = flat_at;                                 /* flat, in front of everything so far */
    else if (far_end - near_end <= 0) z = 1 + sky;                /* behind everything */
    else z = slab + at[k][2] * slab_size;
    if (!flat() && far_end - near_end > 0) z = fmax(z, 16);
    out[k].z = (uint16_t)fmin(65535, fmax(1, floor(z + .5) + d->step));
    out[k].x = (int16_t)floor(at[k][0] * 16 + .5); out[k].y = (int16_t)floor(at[k][1] * 16 + .5);
    out[k].r = (uint8_t)(bounded(t[k]->c[0] * d->scale, 255) + .5f); out[k].g = (uint8_t)(bounded(t[k]->c[1] * d->scale, 255) + .5f); out[k].b = (uint8_t)(bounded(t[k]->c[2] * d->scale, 255) + .5f);
    out[k].u = (uint16_t)(bounded((t[k]->s[0] - s0) * (float)d->side, most) * 16); out[k].v = (uint16_t)(bounded((t[k]->s[1] - t0) * (float)d->side, most) * 16);
  }
  if (d->lit) {
    uint32_t place[2][3]; int q;
    for (q = 0; q < 2; q++) for (k = 0; k < 3; k++) place[q][k] = (uint32_t)bounded(t[k]->l[q] * 1024, 1023);
    look.light_u = sloppy_places(place[0][0], place[0][1], place[0][2]); look.light_v = sloppy_places(place[1][0], place[1][1], place[1][2]);
  }
  if (d->mixed && gl_card_veils) {
    uint32_t part[3];
    for (k = 0; k < 3; k++) part[k] = (uint32_t)(bounded(t[k]->c[3], 1) * 1023 + .5f);
    look.light = sloppy_veil(d->veil); look.light_u = sloppy_places(part[0], part[1], part[2]); look.light_v = 0;
  } else if (d->mixed) {                                                  /* for its recipe: how much of it there is at each corner, as in0.x, and the material */
    uint32_t bits[17];
    const uint32_t extra = extras_at + 64 * (uint32_t)used;
    memset(bits, 0, sizeof bits);
    for (k = 0; k < 3; k++) {
      const uint64_t v = (uint64_t)(uint32_t)(bounded(t[k]->c[3], 1) * 511 + .5f) << (k * 160 % 32);
      bits[k * 160 / 32] |= (uint32_t)v; bits[k * 160 / 32 + 1] |= (uint32_t)(v >> 32);
    }
    bits[15] = d->material;
    memcpy(card_memory(extra), bits, 64);
    look.light = extra | 15; look.light_u = look.light_v = 0;
  } else if ((look.how >> 8 & 255) && !(look.how >> 17 & 1)) {
    const float hides = (t[0]->c[3] + t[1]->c[3] + t[2]->c[3]) / 3;
    const int part = (int)(bounded(hides, 1) * 255 + .5f);
    if (!part) return;
    look.how = (look.how & ~0xff00u) | (part < 255 ? SLOPPY_GLASS(part) : 0);
  }
  sloppy_put_look((uint8_t *)card_memory(list_at) + 64 * (size_t)used++, 64, out, &look);
}

/* The machine blends light, and what's not in perspective, evenly across the screen. Where a side comes towards the viewer that's wrong in
 * between, so it's cut in half in the world as often as it takes. It goes by the side alone, or neighbours wouldn't fit together. */
static int too_long(const corner *a, const corner *b, const drawing *d) {
  const float wa = a->p[3], wb = b->p[3], r = sqrtf(wa > wb ? wa / wb : wb / wa), bent = (r - 1) / (r + 1);
  const float long_way = fmaxf(fabsf(a->s[0] - b->s[0]), fabsf(a->s[1] - b->s[1])) * (float)d->side;
  if (long_way > 4000) return 1;
  if (bent < .01f) return 0;
  if (d->lit && bent * fmaxf(fabsf(a->l[0] - b->l[0]), fabsf(a->l[1] - b->l[1])) * d->world > .75f) return 1;
  return !(d->look.how & SLOPPY_PERSPECTIVE) && bent * long_way > 2;
}
static corner halfway(const corner *a, const corner *b) {
  corner m;
  const float *x = (const float *)a, *y = (const float *)b;
  int i;
  for (i = 0; i < NUMBERS; i++) ((float *)&m)[i] = (x[i] + y[i]) / 2;
  return m;
}
static void split(const corner *a, const corner *b, const corner *c, const drawing *d, int depth) {
  const corner *t[3];
  int k, cuts = 0, which[3];
  t[0] = a; t[1] = b; t[2] = c;
  for (k = 0; k < 3; k++) if (depth < 6 && too_long(t[k], t[(k + 1) % 3], d)) which[cuts++] = k;
  if (!cuts) { put(a, b, c, d); return; }
  now.split++;
  if (cuts == 1) {
    k = which[0];
    { const corner m = halfway(t[k], t[(k + 1) % 3]);
      split(t[k], &m, t[(k + 2) % 3], d, depth + 1); split(&m, t[(k + 1) % 3], t[(k + 2) % 3], d, depth + 1); }
  } else if (cuts == 2) {
    int whole = 3 - which[0] - which[1];                          /* the side that stays */
    const corner *p = t[whole], *q = t[(whole + 1) % 3], *r = t[(whole + 2) % 3];
    const corner m = halfway(q, r), n = halfway(r, p);
    split(p, q, &m, d, depth + 1); split(p, &m, &n, d, depth + 1); split(&n, &m, r, d, depth + 1);
  } else {
    const corner m = halfway(a, b), n = halfway(b, c), o = halfway(c, a);
    split(a, &m, &o, d, depth + 1); split(&m, b, &n, d, depth + 1); split(&o, &n, c, d, depth + 1); split(&m, &n, &o, d, depth + 1);
  }
}
/* Keeps the part where the numbers times plane, plus last, are above 0. Always from the same end, so that neighbours cut a side they share in the same place */
static int cut(corner *p, int n, const float plane[NUMBERS], float last) {
  corner out[MOST + 2];
  float d[MOST];
  int i, k, m = 0, any = 0;
  for (i = 0; i < n; i++) { d[i] = last; for (k = 0; k < NUMBERS; k++) if (plane[k] != 0) d[i] += ((float *)&p[i])[k] * plane[k]; any |= d[i] < 0; }
  if (!any) return n;
  for (i = 0; i < n && m < MOST; i++) {
    const int j = (i + 1) % n;
    if (d[i] >= 0) out[m++] = p[i];
    if ((d[i] >= 0) != (d[j] >= 0) && m < MOST) {
      const int s = d[i] >= 0 ? i : j, e = d[i] >= 0 ? j : i;
      const float t = d[s] / (d[s] - d[e]);
      for (k = 0; k < NUMBERS; k++) ((float *)&out[m])[k] = ((float *)&p[s])[k] + (((float *)&p[e])[k] - ((float *)&p[s])[k]) * t;
      m++;
    }
  }
  memcpy(p, out, (size_t)m * sizeof *p);
  return m;
}
static void put_shape(const corner *a, const corner *b, const corner *c, const drawing *d) {
  corner p[MOST];
  int n = 3, i, k;
  const float margin_x = 1 + 16.f / (float)view_w, margin_y = 1 + 16.f / (float)view_h;
  p[0] = *a; p[1] = *b; p[2] = *c;
  for (i = 0; i < 5 && n > 2; i++) {
    float plane[NUMBERS] = {0};
    plane[3] = i == 0 ? 1 : i < 3 ? margin_x : margin_y;
    if (i) plane[(i - 1) / 2] = i & 1 ? 1 : -1; else plane[2] = 1;       /* not nearer than the near side */
    n = cut(p, n, plane, 0);
  }
  /* outside a picture that doesn't repeat, there's nothing */
  for (i = 0; i < 8 && n > 2; i++) {
    float plane[NUMBERS] = {0};
    if (!(i < 4 ? d->cut_picture : d->cut_light)) continue;
    k = 8 + i / 2; plane[k] = i & 1 ? -1 : 1;
    n = cut(p, n, plane, i & 1 ? 1 : 0);
  }
  for (i = 1; i + 1 < n; i++) split(&p[0], &p[i], &p[i + 1], d, 0);
}

/* ---------------------------------------------------- the same triangles, again ---- */

enum { TIMES = 16, FACTORS = 6, MANY = 4096, INDICES = 32768 };
typedef struct { int picture, env, on; float at[MANY][2]; } sheet;
typedef struct {
  int blending, from, onto, alpha_test, alpha_rule, writes, count, first;
  float level; sheet sheet[2]; rgba color[MANY];
} drawn;
static drawn times[TIMES];
static int taken, points, pool_used;
static uint32_t pool[INDICES];
static float place[MANY][4];
static int marks_offset, marks_two_sided;

static const uint8_t *entry(const uint8_t *at, int stride, int i) { return at + (size_t)stride * (size_t)i; }

/* what it comes to: a sum of these */
enum kind { SOLID, ADDED, COVERS, DARKENS };
typedef struct { int kind, factors, n; struct { int time, sheet; float plus, times; } factor[FACTORS]; int color[TIMES], colored; int form, hides, time; } part;

static void draw_part(const part *t, int step, int steps) {
  const drawn *first = &times[t->time];
  static corner corners[MANY];
  drawing d;
  picture *pic = 0, *light = 0;
  int i, k, f, base = -1, lit = -1, alpha_flat = 1;
  float most = 0, twice = 1;
  int inside[FACTORS];
  memset(&d, 0, sizeof d);
  /* The light goes into its own 1024 places across a picture, so it can't repeat. Light maps never do: they say so */
  for (f = 0; f < t->factors; f++) {
    const sheet *s = &times[t->factor[f].time].sheet[t->factor[f].sheet];
    inside[f] = 1;
    for (i = 0; i < first->count && inside[f]; i++) { const float *a = s->at[pool[first->first + i]]; inside[f] = a[0] > -.002f && a[0] < 1.002f && a[1] > -.002f && a[1] < 1.002f; }
  }
  if (t->factors > 1 && t->kind != COVERS && t->kind != DARKENS) {
    for (f = 0; f < t->factors && lit < 0; f++) if (pictures[times[t->factor[f].time].sheet[t->factor[f].sheet].picture].clamps && !t->factor[f].plus && !(f == 0 && first->alpha_test)) lit = f;
    for (f = 1; f < t->factors && lit < 0; f++) if (inside[f] && !t->factor[f].plus) lit = f;
  }
  for (f = 0; f < t->factors && base < 0; f++) if (f != lit && !t->factor[f].plus) base = f;
  if (base < 0) { base = lit; lit = -1; }
  if (base < 0) return;
  twice = t->factor[base].times * (lit >= 0 ? t->factor[lit].times : 1);
  { const sheet *s = &times[t->factor[base].time].sheet[t->factor[base].sheet]; pic = &pictures[s->picture]; }
  if (!pic->pixels) return;
  if (lit >= 0) light = &pictures[times[t->factor[lit].time].sheet[t->factor[lit].sheet].picture];
  if (light && !light->pixels) { light = 0; lit = -1; }
  for (i = 0; i < points; i++) {
    corner *c = &corners[i];
    memcpy(c->p, place[i], sizeof c->p);
    c->c[0] = c->c[1] = c->c[2] = c->c[3] = 1;
    for (k = 0; k < t->colored; k++) { const rgba v = times[t->color[k]].color[i]; c->c[0] *= (float)v.r / 255; c->c[1] *= (float)v.g / 255; c->c[2] *= (float)v.b / 255; }
    c->c[3] = (float)first->color[i].a / 255;
    memcpy(c->s, times[t->factor[base].time].sheet[t->factor[base].sheet].at[i], sizeof c->s);
    if (lit >= 0) memcpy(c->l, times[t->factor[lit].time].sheet[t->factor[lit].sheet].at[i], sizeof c->l); else c->l[0] = c->l[1] = 0;
    for (f = 0; f < t->factors; f++) if (f != base && f != lit) {
      const sheet *s = &times[t->factor[f].time].sheet[t->factor[f].sheet];
      float v[3];
      if (!pictures[s->picture].pixels) continue;
      if (inside[f] || pictures[s->picture].clamps) sample(&pictures[s->picture], s->at[i][0], s->at[i][1], v); else memcpy(v, average(&pictures[s->picture]), sizeof v);
      if (t->factor[f].plus) { const rgba own = times[t->factor[f].time].color[i]; v[0] *= (float)own.r / 255; v[1] *= (float)own.g / 255; v[2] *= (float)own.b / 255; }
      for (k = 0; k < 3; k++) c->c[k] *= t->factor[f].plus + t->factor[f].times * v[k];
    }
    if (c->c[3] < .998f) alpha_flat = 0;
  }
  d.side = pic->side; d.clamps = pic->clamps; d.two_sided = marks_two_sided;
  d.perspective = stack[1][depth_of[1]][11] != 0;
  d.step = (float)step + (marks_offset ? 3 : 0);
  d.scale = (lit >= 0 ? 64.25f : 127.5f) * (float)brighter * twice;
  if (!flat() && far_end - near_end > .99f && slab == 0) d.look.how |= SLOPPY_PERSPECTIVE;
  if (flat()) d.look.how |= SLOPPY_FINE | SLOPPY_NO_INK;
  if (light) { d.lit = 1; d.world = (float)light->side; d.look.light = sloppy_shine((texture_of(light, LIGHT) & ~63u) + sloppy_level_start(0, 10 - (uint32_t)log_of(light->side)), 10 - (uint32_t)log_of(light->side), 1); }
  if (t->kind != SOLID) { d.cut_picture = d.clamps; d.cut_light = light && light->clamps; }
  if (t->kind == SOLID) {
    int form = PLAIN;
    if (first->alpha_test && pic->clear) { form = first->alpha_rule == G_LESS ? HOLES_ABOVE : first->level > .1f ? HOLES_BELOW : HOLES_ZERO; d.look.how |= SLOPPY_SEE_THROUGH; }
    d.look.texture = texture_of(pic, form); now.solid += first->count / 3;
  } else if (t->kind == ADDED) {
    d.look.texture = texture_of(pic, t->form); d.look.how |= SLOPPY_ADD(255); now.added += first->count / 3;
    if (t->hides) for (i = 0; i < points; i++) for (k = 0; k < 3; k++) corners[i].c[k] *= corners[i].c[3];      /* times the corners' alpha */
  } else if (t->kind == COVERS && t->hides == ALPHA && !pic->clear) {
    d.look.texture = texture_of(pic, PLAIN); now.glass += first->count / 3;
    if (!alpha_flat) d.look.how |= SLOPPY_GLASS(255);              /* put() works out how much */
  } else {
    static struct { uint32_t color, hides; } known[GL_CARD_MATERIALS];
    static int materials; static uint32_t of_recipe;
    uint32_t color = t->kind == DARKENS ? 0 : texture_of(pic, t->form), hides = texture_of(pic, t->hides);
    if (of_recipe != recipe_at) { of_recipe = recipe_at; materials = 0; }
    if (!color) color = hides;                                      /* times 0 */
    for (i = 0; i < materials && (known[i].color != color || known[i].hides != hides); i++) {}
    if (i == materials) {
      uint32_t m[48];
      if (materials == GL_CARD_MATERIALS) return;
      memset(m, 0, sizeof m); m[0] = recipe_at; m[1] = color; m[2] = hides;
      memcpy(card_memory(materials_at + 192 * (uint32_t)i), m, sizeof m); known[i].color = color; known[i].hides = hides; materials++;
    }
    d.veil = hides; d.material = materials_at + 192 * (uint32_t)i; d.mixed = 1; d.look.texture = color; d.look.how |= SLOPPY_MIX(255); now.mixed += first->count / 3;
    for (i = 0; i < points; i++) {
      float *c = corners[i].c;
      if (t->kind == DARKENS) { c[3] = t->hides == DARKNESS ? 1 : (c[0] * .3f + c[1] * .5f + c[2] * .2f); c[0] = c[1] = c[2] = 0; }
      else if (t->hides == ALPHA && t->form == TIMES_ALPHA) for (k = 0; k < 3; k++) c[k] *= c[3];
      else if (t->hides == BRIGHTNESS) c[3] = c[0] * .3f + c[1] * .5f + c[2] * .2f;
      most = fmaxf(most, c[3]);
    }
    if (most <= 0) return;
  }
  for (i = 0; i + 2 < first->count; i += 3) {
    /* flat things are pairs of triangles, such as letters, and each goes in front of the one before: a letter over its own shadow */
    if (flat() && i && i % 6 == 0) d.step += (float)steps;
    put_shape(&corners[pool[first->first + i]], &corners[pool[first->first + i + 1]], &corners[pool[first->first + i + 2]], &d);
  }
}

/* ----------------------------------------------------------- for testing ---- */

/* The same, the way OpenGL says it: each time onto what the last one left, one pixel after the other, with no hurry */
uint32_t *gl_card_plain;
static float (*plain)[3], *plain_depth;
static void plain_look(const picture *p, float s, float t, float area, float out[4]) {      /* four texels around, or their average if the picture is made smaller */
  const int reach = area > 1 ? (int)(sqrtf(area) + .5f) : 1, step = reach / 4 > 1 ? reach / 4 : 1;
  float x = s * (float)p->side - .5f, y = t * (float)p->side - .5f, all = 0;
  int i, j, k;
  for (k = 0; k < 4; k++) out[k] = 0;
  if (reach < 2) {
    const float fx = x - floorf(x), fy = y - floorf(y);
    for (j = 0; j < 2; j++) for (i = 0; i < 2; i++) {
      int u = (int)floorf(x) + i, v = (int)floorf(y) + j; const float part = (i ? fx : 1 - fx) * (j ? fy : 1 - fy); const uint8_t *c;
      if (p->clamps) { u = u < 0 ? 0 : u >= p->side ? p->side - 1 : u; v = v < 0 ? 0 : v >= p->side ? p->side - 1 : v; }
      c = (const uint8_t *)&p->pixels[(v & (p->side - 1)) * p->side + (u & (p->side - 1))];
      for (k = 0; k < 4; k++) out[k] += (float)c[k] / 255 * part;
    }
    return;
  }
  for (j = 0; j < reach; j += step) for (i = 0; i < reach; i += step) {
    int u = (int)floorf(x + .5f) + i - reach / 2, v = (int)floorf(y + .5f) + j - reach / 2; const uint8_t *c;
    if (p->clamps) { u = u < 0 ? 0 : u >= p->side ? p->side - 1 : u; v = v < 0 ? 0 : v >= p->side ? p->side - 1 : v; }
    c = (const uint8_t *)&p->pixels[(v & (p->side - 1)) * p->side + (u & (p->side - 1))];
    for (k = 0; k < 4; k++) out[k] += (float)c[k] / 255;
    all++;
  }
  for (k = 0; k < 4; k++) out[k] /= all;
}
static void plain_factor(int rule, const float from[4], const float onto[3], float out[3]) {
  int k;
  for (k = 0; k < 3; k++) switch (rule) {
    case G_ZERO: out[k] = 0; break;
    case G_SRC_COLOR: out[k] = from[k]; break;
    case G_LESS_SRC_COLOR: out[k] = 1 - from[k]; break;
    case G_SRC_ALPHA: out[k] = from[3]; break;
    case G_LESS_SRC_ALPHA: out[k] = 1 - from[3]; break;
    case G_DST_COLOR: out[k] = onto[k]; break;
    case G_LESS_DST_COLOR: out[k] = 1 - onto[k]; break;
    case G_LESS_DST_ALPHA: out[k] = 0; break;
    default: out[k] = 1;
  }
}
static void plain_draw(const drawn *d) {
  int i, k, q, x, y;
  if (!plain) { plain = calloc((size_t)(width * height), sizeof *plain); plain_depth = calloc((size_t)(width * height), sizeof *plain_depth); if (!plain || !plain_depth) exit(1); for (i = 0; i < width * height; i++) plain_depth[i] = 1; }
  for (i = 0; i + 2 < d->count; i += 3) {
    corner p[MOST];                                                /* s and l are its places on two pictures */
    int n = 3, f;
    for (k = 0; k < 3; k++) {
      const uint32_t v = pool[d->first + i + k];
      memcpy(p[k].p, place[v], 16); p[k].c[0] = (float)d->color[v].r / 255; p[k].c[1] = (float)d->color[v].g / 255; p[k].c[2] = (float)d->color[v].b / 255; p[k].c[3] = (float)d->color[v].a / 255;
      memcpy(p[k].s, d->sheet[0].at[v], 8); memcpy(p[k].l, d->sheet[1].at[v], 8);
    }
    { const float near_side[NUMBERS] = {0, 0, 1, 1}; n = cut(p, n, near_side, 0); }
    for (f = 1; f + 1 < n; f++) {
      const corner *t[3]; double X[3], Y[3], W[3], area; int x0, x1, y0, y1;
      t[0] = &p[0]; t[1] = &p[f]; t[2] = &p[f + 1];
      for (k = 0; k < 3; k++) { W[k] = 1. / t[k]->p[3]; X[k] = view_x + (t[k]->p[0] * W[k] + 1) / 2 * view_w; Y[k] = height - (view_y + (t[k]->p[1] * W[k] + 1) / 2 * view_h); }
      area = (X[1] - X[0]) * (Y[2] - Y[0]) - (Y[1] - Y[0]) * (X[2] - X[0]);
      if (area == 0 || !isfinite(area) || (!marks_two_sided && (cull_side == G_BACK) == (area > 0))) continue;
      x0 = (int)fmax(0, floor(fmin(X[0], fmin(X[1], X[2])))); x1 = (int)fmin(width - 1, ceil(fmax(X[0], fmax(X[1], X[2]))));
      y0 = (int)fmax(0, floor(fmin(Y[0], fmin(Y[1], Y[2])))); y1 = (int)fmin(height - 1, ceil(fmax(Y[0], fmax(Y[1], Y[2]))));
      for (y = y0; y <= y1; y++) for (x = x0; x <= x1; x++) {
        double b[3], at[NUMBERS], right[NUMBERS], over, z; float color[4], src[3], dst[3], *old = plain[y * width + x]; int j;
        for (j = 0; j < 2; j++) {                                  /* here, and at the next pixel, for the size */
          const double px = x + .5 + j, py = y + .5; double *out = j ? right : at;
          b[0] = ((X[1] - px) * (Y[2] - py) - (Y[1] - py) * (X[2] - px)) / area; b[1] = ((X[2] - px) * (Y[0] - py) - (Y[2] - py) * (X[0] - px)) / area; b[2] = 1 - b[0] - b[1];
          if (!j && (b[0] < 0 || b[1] < 0 || b[2] < 0)) break;
          over = 1 / (b[0] * W[0] + b[1] * W[1] + b[2] * W[2]);
          for (k = 0; k < NUMBERS; k++) out[k] = (b[0] * W[0] * ((const float *)t[0])[k] + b[1] * W[1] * ((const float *)t[1])[k] + b[2] * W[2] * ((const float *)t[2])[k]) * over;
        }
        if (!j) continue;
        z = near_end + (at[2] / at[3] + 1) / 2 * (far_end - near_end) - (marks_offset ? 1e-4 : 0);
        if (depth_test && z > plain_depth[y * width + x] + 1e-6) continue;
        for (k = 0; k < 4; k++) color[k] = (float)at[4 + k];
        for (q = 0; q < 2; q++) if (d->sheet[q].on && pictures[d->sheet[q].picture].pixels) {
          const picture *pic = &pictures[d->sheet[q].picture]; float v[4];
          const double du = (right[8 + 2 * q] - at[8 + 2 * q]) * pic->side, dv = (right[9 + 2 * q] - at[9 + 2 * q]) * pic->side;
          plain_look(pic, (float)at[8 + 2 * q], (float)at[9 + 2 * q], (float)fmin(du * du + dv * dv, 1024), v);
          for (k = 0; k < 4; k++) color[k] = d->sheet[q].env == G_ADD && k < 3 ? color[k] + v[k] : color[k] * v[k];
        }
        if (d->alpha_test && !(d->alpha_rule == G_GREATER ? color[3] > d->level : d->alpha_rule == G_LESS ? color[3] < d->level : color[3] >= d->level)) continue;
        plain_factor(d->blending ? d->from : G_ONE, color, old, src); plain_factor(d->blending ? d->onto : G_ZERO, color, old, dst);
        for (k = 0; k < 3; k++) { const float v = color[k] * src[k] + old[k] * dst[k]; old[k] = v < 0 ? 0 : v > 1 ? 1 : v; }
        if (d->writes) plain_depth[y * width + x] = (float)z;
      }
    }
  }
}

static void add_factors(part *t, int time, float plus, float gain) {
  int s;
  for (s = 0; s < 2; s++) if (times[time].sheet[s].on && times[time].sheet[s].env != G_ADD && t->factors < FACTORS) { t->factor[t->factors].time = time; t->factor[t->factors].plus = s ? 0 : plus; t->factor[t->factors].times = s ? 1 : gain; t->factor[t->factors++].sheet = s; }
  if (plus == 0 && t->colored < TIMES) t->color[t->colored++] = time;
}
static void finish_group(void) {
  part parts[2 * TIMES];
  const int above = !flat() && far_end - near_end <= 0;
  int i, k, n = 0;
  if (!taken) return;
  if (gl_card_plain) for (i = 0; i < taken; i++) plain_draw(&times[i]);
  for (i = 0; i < taken; i++) {
    const drawn *t = &times[i];
    const int from = t->blending ? t->from : G_ONE, onto = t->blending ? t->onto : G_ZERO;
    part p;
    now.passes++;
    memset(&p, 0, sizeof p); p.time = i; p.form = PLAIN;
    const float plus = from == G_DST_COLOR && onto == G_DST_ALPHA ? 1 : 0, gain = from == G_DST_COLOR && onto == G_SRC_COLOR ? 2 : 1;       /* there is no alpha in the picture: that's 1 */
    if (from == G_ONE && onto == G_ZERO) { p.kind = SOLID; if (n && t->count == times[parts[0].time].count) n = 0; }
    else if ((from == G_DST_COLOR && (onto == G_ZERO || onto == G_SRC_COLOR || onto == G_DST_ALPHA)) || (from == G_ZERO && onto == G_SRC_COLOR)) {
      if (n && t->count == times[parts[0].time].count) {              /* times all there is, */
        for (k = 0; k < n; k++) add_factors(&parts[k], i, plus, gain);
        if (parts[0].kind == SOLID || onto != G_ZERO || n == 2 * TIMES) continue;
        if (above) {                    /* That's the sky, which is in the list already */
          const float *by = average(&pictures[t->sheet[0].picture]);
          const rgba c = t->color[pool[t->first]];
          const float own[3] = {(float)c.b / 255, (float)c.g / 255, (float)c.r / 255};
          int j;
          for (j = sky_first; j < used; j++) { uint8_t *at = (uint8_t *)card_memory(list_at) + 64 * (size_t)j + 12; for (k = 0; k < 9; k++) at[k] = (uint8_t)((float)at[k] * by[2 - k % 3] * own[k % 3] + .5f); }
          continue;
        }
        memmove(parts + 1, parts, (size_t)n++ * sizeof *parts);       /* and that includes what's behind */
        p.kind = DARKENS; p.hides = DARKNESS; add_factors(&p, i, 0, 1); parts[0] = p;
        continue;
      }
      if (onto != G_ZERO) continue;                                   /* hardly shows */
      p.kind = DARKENS; p.hides = DARKNESS;
    } else if (from == G_ZERO && onto == G_LESS_SRC_COLOR) { p.kind = DARKENS; p.hides = BRIGHTNESS; }
    else if (onto == G_ONE && (from == G_ONE || from == G_SRC_ALPHA)) { p.kind = ADDED; if (from == G_SRC_ALPHA) { p.form = TIMES_ALPHA; p.hides = 1; } }
    else if (onto == G_ONE && from == G_DST_COLOR) {                 /* a lamp's light on something: as much more of its color */
      p.kind = ADDED;
      if (n && parts[0].kind == SOLID) { p = parts[0]; p.kind = ADDED; p.time = i; }
    } else if (from == G_SRC_ALPHA && onto == G_LESS_SRC_ALPHA) { p.kind = COVERS; p.form = TIMES_ALPHA; p.hides = ALPHA; }
    else if (from == G_ONE && onto == G_LESS_SRC_ALPHA) { p.kind = COVERS; p.hides = ALPHA; }
    else if (from == G_ONE && onto == G_LESS_SRC_COLOR) { p.kind = COVERS; p.hides = BRIGHTNESS; }
    else { now.unknown++; p.kind = ADDED; }
    add_factors(&p, i, 0, 1);
    if (n < 2 * TIMES) parts[n++] = p;
    if (t->sheet[1].on && t->sheet[1].env == G_ADD && n < 2 * TIMES) {
      memset(&p, 0, sizeof p); p.time = i; p.kind = ADDED; p.factor[0].time = i; p.factor[0].sheet = 1; p.factor[0].times = 1; p.factors = 1; p.color[0] = i; p.colored = 1; parts[n++] = p;
    }
  }
  if (above) {                                                     /* the sky's sides are next to each other, and its clouds in front */
    const drawn *t = &times[0];
    const int same = t->sheet[0].picture << 1 | t->blending;
    if (!t->blending) sky = 0; else if (same != sky_last) sky = sky + sky_deep > 14 - n ? 14 - n : sky + sky_deep;
    sky_last = same; sky_deep = n;
  }
  for (i = 0; i < n; i++) draw_part(&parts[i], i, n);
  if (flat()) flat_at = fminf(flat_at + (float)(n * ((times[0].count + 5) / 6)), 65500);

  taken = 0; pool_used = 0; points = 0;
}

static void draw_more(int count, const uint32_t *index) {
  drawn *t;
  int i, s, many = 0;
  if (!seen || count < 3) return;
  if (taken == TIMES || pool_used + count > INDICES) finish_group();
  if (count > INDICES) return;
  for (i = 0; i < count; i++) if ((int)index[i] >= many) many = (int)index[i] + 1;
  if (many > MANY) { now.dropped += count / 3; return; }
  if (many > points) {
    const float *m = stack[0][depth_of[0]], *q = stack[1][depth_of[1]];
    for (i = points; i < many; i++) {
      const float *v = (const float *)(const void *)entry(vertices.at, vertices.stride, i);
      float e[4]; int k;
      for (k = 0; k < 4; k++) e[k] = m[k] * v[0] + m[4 + k] * v[1] + m[8 + k] * v[2] + m[12 + k];
      for (k = 0; k < 4; k++) place[i][k] = q[k] * e[0] + q[4 + k] * e[1] + q[8 + k] * e[2] + q[12 + k] * e[3];
    }
    points = many;
  }
  if (!taken) { marks_offset = offset; marks_two_sided = !culling; }
  t = &times[taken++];
  t->blending = blending; t->from = from; t->onto = onto; t->alpha_test = alpha_test; t->alpha_rule = alpha_rule; t->level = alpha_level; t->writes = depth_test && depth_write;
  t->first = pool_used; t->count = count / 3 * 3; memcpy(pool + pool_used, index, (size_t)t->count * sizeof *index); pool_used += t->count;
  for (s = 0; s < 2; s++) {
    sheet *h = &t->sheet[s];
    h->on = unit[s].on && unit[s].bound > 0 && unit[s].bound < PICTURES; h->picture = h->on ? unit[s].bound : 0; h->env = unit[s].env;
    if (h->on) for (i = 0; i < many; i++) {
      if (coords[s].on && coords[s].at) memcpy(h->at[i], entry(coords[s].at, coords[s].stride, i), 8); else h->at[i][0] = h->at[i][1] = 0;
    }
  }
  for (i = 0; i < many; i++) {
    if (colors.on && colors.at) memcpy(&t->color[i], entry(colors.at, colors.stride, i), 4);
    else { rgba c; c.r = (uint8_t)(bounded(plain_color[0], 1) * 255 + .5f); c.g = (uint8_t)(bounded(plain_color[1], 1) * 255 + .5f); c.b = (uint8_t)(bounded(plain_color[2], 1) * 255 + .5f); c.a = (uint8_t)(bounded(plain_color[3], 1) * 255 + .5f); t->color[i] = c; }
  }
  if (!locked) finish_group();
}

/* ------------------------------------------------------------------ OpenGL ---- */

static void glBindTexture_(unsigned target, unsigned name) { (void)target; unit[active].bound = (int)name; }
static void glBlendFunc_(unsigned s, unsigned d) { from = (int)s; onto = (int)d; }
static void set_unused(void) {}
static void glClear_(unsigned mask) {
  int i;
  if (!(mask & G_DEPTH_BIT)) return;
  finish_group();
  if (plain) for (i = 0; i < width * height; i++) plain_depth[i] = 1;
  /* A second view into a world, such as a head on the status bar, goes in front of all there is so far */
  if (used) { slab = flat_at; slab_size = 1500; flat_at = fminf(flat_at + slab_size, 65500); sky = 0; sky_first = used; }
}
static void glColorMask_(unsigned char r, unsigned char g, unsigned char b, unsigned char a) { (void)a; seen = r || g || b; }
static void glCullFace_(unsigned side) { finish_group(); cull_side = (int)side; }
static void glDeleteTextures_(int n, const unsigned *names) {
  int i;
  for (i = 0; i < n; i++) if (names[i] < PICTURES && pictures[names[i]].pixels) { free(pictures[names[i]].pixels); memset(&pictures[names[i]], 0, sizeof *pictures); live--; }
  if (!live) textures_free = textures_at;
}
static void glDepthFunc_(unsigned f) { (void)f; }
static void glDepthMask_(unsigned char on) { depth_write = on; }
static void turn_on(unsigned what, int on) {
  switch (what) {
    case G_TEXTURE_2D: unit[active].on = on; break;
    case G_BLEND: blending = on; break;
    case G_ALPHA_TEST: alpha_test = on; break;
    case G_CULL_FACE: if (culling != on) { finish_group(); culling = on; } break;
    case G_DEPTH_TEST: if (depth_test != on) { finish_group(); depth_test = on; } break;
    case G_POLYGON_OFFSET: offset = on; break;
    default: break;
  }
}
static void glEnable_(unsigned what) { turn_on(what, 1); }
static void glDisable_(unsigned what) { turn_on(what, 0); }
static void glDrawElements_(unsigned mode, int count, unsigned type, const void *indices) {
  static uint32_t wide[INDICES];
  int i;
  if (mode != G_TRIANGLES || count > INDICES) return;
  if (type == G_UINT) { draw_more(count, (const uint32_t *)indices); return; }
  for (i = 0; i < count; i++) wide[i] = ((const uint16_t *)indices)[i];
  draw_more(count, wide);
}
static void glDrawArrays_(unsigned mode, int first, int count) { (void)mode; (void)first; (void)count; now.unknown++; }
static void glGenTextures_(int n, unsigned *names) {
  static unsigned next = 1;
  int i;
  for (i = 0; i < n; i++) {
    while (next < PICTURES && pictures[next].pixels) next++;
    if (next >= PICTURES) { next = 1; while (next < PICTURES && pictures[next].pixels) next++; }
    names[i] = next++;
  }
}
static void glGetBooleanv_(unsigned name, unsigned char *v) { (void)name; *v = 1; }
static unsigned glGetError_(void) { return 0; }
static void glGetIntegerv_(unsigned name, int *v) { *v = name == G_TEXTURE_SIZE ? 1024 : name == G_UNITS ? 2 : 0; }
static const unsigned char *glGetString_(unsigned name) {
  return (const unsigned char *)(name == G_VERSION ? "1.1" : name == G_EXTENSIONS ? "GL_ARB_multitexture GL_EXT_compiled_vertex_array" : "the sloppy triangle machine");
}
static void glPolygonOffset_(float factor, float units) { (void)factor; (void)units; }
static void glReadPixels_(int x, int y, int w, int h, unsigned format, unsigned type, void *to) { (void)x; (void)y; (void)type; memset(to, 0, (size_t)(w * h * (format == G_RGB ? 3 : 4))); }
static void glScissor_(int x, int y, int w, int h) { (void)x; (void)y; (void)w; (void)h; }
static void glTexSubImage2D_(unsigned target, int level, int x0, int y0, int w, int h, unsigned format, unsigned type, const void *pixels) {
  picture *p = unit[active].bound < PICTURES ? &pictures[unit[active].bound] : 0;
  const rgba *in = (const rgba *)pixels;
  int x, y, i, up, across;
  (void)target; (void)format; (void)type;
  if (level || !p || !p->pixels || !pixels) return;
  finish_group();
  up = p->side / p->h; across = p->side / p->w;
  for (y = y0 * up; y < (y0 + h) * up && y < p->side; y++) for (x = x0 * across; x < (x0 + w) * across && x < p->side; x++) p->pixels[y * p->side + x] = in[(y / up - y0) * w + x / across - x0];
  for (i = 0; i < FORMS; i++) { p->old[i] = 1; p->changes |= p->made[i] != 0; }
  p->averaged = 0;
}
static void glTexImage2D_(unsigned target, int level, int inside, int w, int h, int border, unsigned format, unsigned type, const void *pixels) {
  picture *p = unit[active].bound < PICTURES ? &pictures[unit[active].bound] : 0;
  int side = 8, i, x, y;
  (void)border;
  if (level || !p || !w || !h) return;
  finish_group();
  while (side < w || side < h) side *= 2;
  if (side > 1024) { printf("note: a texture of %d by %d is too large\n", w, h); return; }
  if (p->pixels && p->side != side) { free(p->pixels); p->pixels = 0; memset(p->made, 0, sizeof p->made); live--; }
  if (!p->pixels) { p->pixels = calloc((size_t)(side * side), sizeof(rgba)); if (!p->pixels) exit(1); live++; }
  p->side = side; p->w = w; p->h = h; p->clear = 0;
  for (i = 0; i < FORMS; i++) p->old[i] = 1;
  p->averaged = 0;
  if (!pixels) return;
  /* Sides that aren't powers of two are stretched to fit */
  for (y = 0; y < side; y++) for (x = 0; x < side; x++) p->pixels[y * side + x] = ((const rgba *)pixels)[y * h / side * w + x * w / side];
  /* 3, and what's called RGB: OpenGL then forgets the fourth number */
  if (inside == 3 || inside == 0x1907 || inside == 0x8050 || inside == 0x8051 || inside == 0x2a10 || inside == 0x83f0 || inside == 0x1909) for (i = 0; i < side * side; i++) p->pixels[i].a = 255;
  for (i = 0; i < side * side && !p->clear; i++) p->clear = p->pixels[i].a < 255;
  (void)target; (void)format; (void)type;
}
static void glTexParameterf_(unsigned target, unsigned name, float v) {
  (void)target;
  if (name == G_WRAP_S && unit[active].bound < PICTURES) pictures[unit[active].bound].clamps = v != (float)G_REPEAT;
}
static void glTexParameteri_(unsigned target, unsigned name, int v) { glTexParameterf_(target, name, (float)v); }
static void glViewport_(int x, int y, int w, int h) { finish_group(); view_x = x; view_y = y; view_w = w; view_h = h; }
static void glAlphaFunc_(unsigned f, float level) { alpha_rule = (int)f; alpha_level = level; }
static void glColor4f_(float r, float g, float b, float a) { plain_color[0] = r; plain_color[1] = g; plain_color[2] = b; plain_color[3] = a; }
static void glColor3f_(float r, float g, float b) { glColor4f_(r, g, b, 1); }
static void glColor4ubv_(const uint8_t *v) { glColor4f_((float)v[0] / 255, (float)v[1] / 255, (float)v[2] / 255, (float)v[3] / 255); }
static void glColorPointer_(int size, unsigned type, int stride, const void *at) { (void)size; (void)type; colors.at = at; colors.stride = stride ? stride : 4; }
static void glTexCoordPointer_(int size, unsigned type, int stride, const void *at) { (void)size; (void)type; coords[client_active].at = at; coords[client_active].stride = stride ? stride : 8; }
static void glVertexPointer_(int size, unsigned type, int stride, const void *at) { (void)size; (void)type; finish_group(); vertices.at = at; vertices.stride = stride ? stride : 12; }
static void client(unsigned what, int on) { if (what == G_VERTICES) vertices.on = on; else if (what == G_COLORS) colors.on = on; else if (what == G_COORDS) coords[client_active].on = on; }
static void glEnableClientState_(unsigned what) { client(what, 1); }
static void glDisableClientState_(unsigned what) { client(what, 0); }
static void glMatrixMode_(unsigned mode) { matrix_mode = mode == G_PROJECTION; }
static void glLoadMatrixf_(const float *m) { finish_group(); memcpy(MATRIX, m, sizeof MATRIX); }
static void glLoadIdentity_(void) { int i; finish_group(); for (i = 0; i < 16; i++) MATRIX[i] = i % 5 == 0; }
static void times_matrix(const float *b) {
  float a[16]; int i, j, k;
  finish_group();
  memcpy(a, MATRIX, sizeof a);
  for (i = 0; i < 4; i++) for (j = 0; j < 4; j++) { float v = 0; for (k = 0; k < 4; k++) v += a[k * 4 + j] * b[i * 4 + k]; MATRIX[i * 4 + j] = v; }
}
static void glPushMatrix_(void) { if (depth_of[matrix_mode] < 7) { memcpy(stack[matrix_mode][depth_of[matrix_mode] + 1], MATRIX, sizeof MATRIX); depth_of[matrix_mode]++; } }
static void glPopMatrix_(void) { finish_group(); if (depth_of[matrix_mode]) depth_of[matrix_mode]--; }
static void glTranslatef_(float x, float y, float z) { float m[16] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1}; m[12] = x; m[13] = y; m[14] = z; times_matrix(m); }
static void glOrtho_(double l, double r, double b, double t, double n, double f) {
  float m[16] = {0};
  m[0] = (float)(2 / (r - l)); m[5] = (float)(2 / (t - b)); m[10] = (float)(-2 / (f - n)); m[15] = 1;
  m[12] = (float)(-(r + l) / (r - l)); m[13] = (float)(-(t + b) / (t - b)); m[14] = (float)(-(f + n) / (f - n));
  times_matrix(m);
}
static void glTexEnvf_(unsigned target, unsigned name, float v) { (void)target; if (name == G_ENV_MODE) unit[active].env = (int)v; }
static void glDepthRange_(double n, double f) { if (near_end != (float)n || far_end != (float)f) { finish_group(); near_end = (float)n; far_end = (float)f; } }
static void glActiveTextureARB_(unsigned u) { active = u != G_UNIT0; }
static void glClientActiveTextureARB_(unsigned u) { client_active = u != G_UNIT0; }
static void glLockArraysEXT_(int first, int count) { (void)first; (void)count; finish_group(); locked = 1; }
static void glUnlockArraysEXT_(void) { finish_group(); locked = 0; }

/* One corner at a time */
static struct { float at[MANY][3], coord[2][MANY][2]; rgba color[MANY]; int n; unsigned mode; float s[2][2]; } one;
static void glBegin_(unsigned mode) { finish_group(); one.n = 0; one.mode = mode; }
static void glTexCoord2f_(float s, float t) { one.s[0][0] = s; one.s[0][1] = t; }
static void glTexCoord2fv_(const float *v) { glTexCoord2f_(v[0], v[1]); }
static void glMultiTexCoord2fARB_(unsigned u, float s, float t) { one.s[u != G_UNIT0][0] = s; one.s[u != G_UNIT0][1] = t; }
static void glVertex3f_(float x, float y, float z) {
  const int n = one.n, u = colors.on;
  int i;
  if (n == MANY) return;
  one.at[n][0] = x; one.at[n][1] = y; one.at[n][2] = z;
  for (i = 0; i < 2; i++) memcpy(one.coord[i][n], one.s[i], 8);
  (void)u;
  for (i = 0; i < 4; i++) ((uint8_t *)&one.color[n])[i] = (uint8_t)(bounded(plain_color[i], 1) * 255 + .5f);
  one.n++;
}
static void glVertex2f_(float x, float y) { glVertex3f_(x, y, 0); }
static void glVertex3fv_(const float *v) { glVertex3f_(v[0], v[1], v[2]); }
static void glArrayElement_(int i) {
  int s;
  for (s = 0; s < 2; s++) if (coords[s].on && coords[s].at) memcpy(one.s[s], entry(coords[s].at, coords[s].stride, i), 8);
  if (colors.on && colors.at) glColor4ubv_(entry(colors.at, colors.stride, i));
  glVertex3fv_((const float *)(const void *)entry(vertices.at, vertices.stride, i));
}
static void glEnd_(void) {
  static uint32_t index[3 * MANY];
  int i, n = 0;
  if (one.mode == G_TRIANGLES) for (i = 0; i + 2 < one.n; i += 3) { index[n++] = (uint32_t)i; index[n++] = (uint32_t)i + 1; index[n++] = (uint32_t)i + 2; }
  else if (one.mode == G_TRIANGLE_STRIP) for (i = 0; i + 2 < one.n; i++) { index[n++] = (uint32_t)i; index[n++] = (uint32_t)(i + 1 + (i & 1)); index[n++] = (uint32_t)(i + 2 - (i & 1)); }
  else if (one.mode == G_TRIANGLE_FAN || one.mode == G_POLYGON) for (i = 1; i + 1 < one.n; i++) { index[n++] = 0; index[n++] = (uint32_t)i; index[n++] = (uint32_t)i + 1; }
  else if (one.mode == G_QUADS) for (i = 0; i + 3 < one.n; i += 4) { index[n++] = (uint32_t)i; index[n++] = (uint32_t)i + 1; index[n++] = (uint32_t)i + 2; index[n++] = (uint32_t)i; index[n++] = (uint32_t)i + 2; index[n++] = (uint32_t)i + 3; }
  if (n) {                                             /* as arrays, for a moment */
    const int s0 = coords[0].stride, s1 = coords[1].stride, c0 = coords[0].on, c1 = coords[1].on, vs = vertices.stride, cs = colors.stride, co = colors.on;
    const uint8_t *a0 = coords[0].at, *a1 = coords[1].at, *va = vertices.at, *ca = colors.at;
    vertices.at = (const uint8_t *)one.at; vertices.stride = 12; colors.at = (const uint8_t *)one.color; colors.stride = 4; colors.on = 1;
    coords[0].at = (const uint8_t *)one.coord[0]; coords[1].at = (const uint8_t *)one.coord[1]; coords[0].stride = coords[1].stride = 8; coords[0].on = coords[1].on = 1;
    draw_more(n, index); finish_group();
    vertices.at = va; vertices.stride = vs; colors.at = ca; colors.stride = cs; colors.on = co;
    coords[0].at = a0; coords[1].at = a1; coords[0].stride = s0; coords[1].stride = s1; coords[0].on = c0; coords[1].on = c1;
  }
  one.n = 0;
}

typedef void (*any)(void);
void *gl_card_function(const char *name) {
#define F(n) {"gl" #n, (any)(void (*)(void))gl##n##_}
  static const struct { const char *name; any f; } all[] = {
    F(BindTexture), F(BlendFunc), F(Clear), F(ColorMask), F(CullFace), F(DeleteTextures), F(DepthFunc), F(DepthMask), F(Disable), F(DrawArrays), F(DrawElements), F(Enable), F(GenTextures),
    F(GetBooleanv), F(GetError), F(GetIntegerv), F(GetString), F(PolygonOffset), F(ReadPixels), F(Scissor), F(TexImage2D), F(TexParameterf), F(TexParameteri), F(TexSubImage2D), F(Viewport),
    F(AlphaFunc), F(Color4f), F(Color3f), F(Color4ubv), F(ColorPointer), F(DisableClientState), F(EnableClientState), F(LoadIdentity), F(LoadMatrixf), F(MatrixMode), F(PopMatrix), F(PushMatrix),
    F(TexCoordPointer), F(TexEnvf), F(Translatef), F(VertexPointer), F(DepthRange), F(ArrayElement), F(Begin), F(End), F(Ortho), F(TexCoord2f), F(TexCoord2fv), F(Vertex2f), F(Vertex3f), F(Vertex3fv),
    F(ActiveTextureARB), F(ClientActiveTextureARB), F(MultiTexCoord2fARB), F(LockArraysEXT), F(UnlockArraysEXT),
#undef F
    /* these make no difference here */
    {"glClearColor", set_unused}, {"glClearStencil", set_unused}, {"glCopyTexSubImage2D", set_unused}, {"glFinish", set_unused}, {"glFlush", set_unused}, {"glLineWidth", set_unused}, {"glStencilFunc", set_unused},
    {"glStencilMask", set_unused}, {"glStencilOp", set_unused}, {"glShadeModel", set_unused}, {"glClearDepth", set_unused}, {"glDrawBuffer", set_unused}, {"glPolygonMode", set_unused}, {"glClipPlane", set_unused},
    {"glFrustum", set_unused}, {0, 0}};
  int i;
  union { any f; void *p; } out;
  for (i = 0; all[i].name; i++) if (!strcmp(all[i].name, name)) { out.f = all[i].f; return out.p; }
  return 0;
}

static void begin_frame(void) {
  used = 0; sky = 0; sky_first = 0; slab = 0; slab_size = 60000; flat_at = 60001;
  memset(&now, 0, sizeof now);
}
void gl_card_setup(int w, int h, uint32_t list, uint32_t extras, uint32_t textures, uint32_t texture_bytes, const void *recipe, int recipe_bytes, int more) {
  width = w; height = h; brighter = more; list_at = list; extras_at = extras; recipe_at = extras + GL_CARD_LIST_BYTES; materials_at = recipe_at + 4096;
  textures_at = textures_free = textures; textures_end = textures + texture_bytes;
  memcpy(card_memory(recipe_at), recipe, (size_t)recipe_bytes);
  seen = 1; depth_test = 0; cull_side = G_BACK; unit[0].on = 1; view_w = w; view_h = h;
  matrix_mode = 0; glLoadIdentity_(); matrix_mode = 1; glLoadIdentity_(); matrix_mode = 0;
  begin_frame();
}
void gl_card_swap(void) {
  finish_group();
  now.triangles = used; now.texture_bytes = textures_free - textures_at; gl_card_last = now;
  card_flush(list_at, (uint32_t)used * 64); card_flush(extras_at, (uint32_t)used * 64); card_flush(materials_at, GL_CARD_MATERIALS * 192);
  if (plain && gl_card_plain) {
    int i, k;
    for (i = 0; i < width * height; i++) {
      gl_card_plain[i] = 0;
      for (k = 0; k < 3; k++) { gl_card_plain[i] = gl_card_plain[i] << 8 | (uint32_t)(bounded(plain[i][k] * (float)brighter, 1) * 255 + .5f); plain[i][k] = 0; }
      plain_depth[i] = 1;
    }
  }
  card_frame(used);
  begin_frame();
}
