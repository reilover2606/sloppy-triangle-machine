/* Doom, drawn by the sloppy triangle machine.
 *
 * Doom's own code runs the game: this file only replaces the part that draws the
 * view. Where Doom painted walls column by column and floors row by row, it lists
 * triangles for the machine: walls, floors, ceilings, the sky, monsters and things,
 * and the weapon. Doom still paints its status bar, messages, menus and map into a
 * 320x200 picture. That becomes a texture on a rectangle in front of everything.
 *
 * It works on Doom's data structures and follows its renderer (r_*.c) closely, so
 * unlike the rest of this repository it is under Doom's license: you can
 * redistribute it and/or modify it under the terms of the GNU General Public
 * License as published by the Free Software Foundation, either version 2 of the
 * License, or (at your option) any later version. It comes without any warranty.
 */
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "doomdef.h"
#include "doomstat.h"
#include "d_loop.h"
#include "i_swap.h"
#include "i_system.h"
#include "i_video.h"
#include "r_local.h"
#include "r_sky.h"
#include "w_wad.h"
#include "z_zone.h"
#include "card.h"
#include "../squeezed.h"

#define PI 3.14159265358979323846
enum { SEE_THROUGH = 247 };        /* a palette entry that no status bar, menu or letter uses */
static const double NEAREST = 8;   /* nothing closer than this is drawn; Doom keeps walls and things further away */
static const double MARGIN = 8;    /* pixels drawn beyond the view's edges */

static int width, height;
static uint32_t list_at, textures_at, textures_end, textures_free;
static int triangles;
static int in_level;               /* the view was drawn into this frame */

void card_setup(int w, int h, uint32_t list, uint32_t textures, uint32_t texture_bytes) {
  width = w; height = h; list_at = list;
  textures_at = textures_free = textures; textures_end = textures + texture_bytes;
}

/* --------------------------------------------------------------- textures ---- */

static uint32_t *walls, *flats, *patches, overlay;      /* for sloppy_look, 0 if not made yet; patches four times, see below */
static byte canvas[1024 * 1024], solid[1024 * 1024];    /* a texture in Doom's colors, and where it isn't see-through */
static uint32_t shades[2 * 1024 * 1024];

static uint32_t rgb_of(const byte *palette, int i) {
  return 0xff000000u | (uint32_t)palette[3 * i] << 16 | (uint32_t)palette[3 * i + 1] << 8 | palette[3 * i + 2];
}

static uint32_t texture_room(int smaller, int squeezed) {
  const uint32_t at = textures_free;
  textures_free += (picture_bytes((uint32_t)smaller, squeezed) + 4095) & ~4095u;
  if (textures_free > textures_end) I_Error("card: out of memory for textures");
  return at;
}

/* Turns the canvas, size by size texels, into a texture with all its smaller versions. squeeze: it may be squeezed. Sprites aren't: they
 * have few texels and come close, so that would show, and leaving them whole costs little */
static uint32_t make_texture(int size, int squeeze) {
  const byte *palette = W_CacheLumpName("PLAYPAL", PU_CACHE);
  int smaller = 0, squeezed, level, x, y, k;
  uint32_t at, *from = shades, *to;
  byte *memory;
  while (1024 >> smaller > size) smaller++;
  squeezed = squeeze && squeezable((uint32_t)smaller, 1, 0);
  at = texture_room(smaller, squeezed);
  memory = card_memory(at);
  for (x = 0; x < size * size; x++) shades[x] = solid[x] ? rgb_of(palette, canvas[x]) : 0;
  for (level = 0; size >= 4; level++, size /= 2) {
    put_level(memory, (uint32_t)smaller, (uint32_t)level, size, from, squeezed, 0);
    to = from + size * size;
    for (y = 0; y < size / 2; y++) for (x = 0; x < size / 2; x++) {
      uint32_t sum[3] = {0, 0, 0}, n = 0, t = 0;
      for (k = 0; k < 4; k++) {
        const uint32_t c = from[(2 * y + k / 2) * size + 2 * x + k % 2];
        if (!(c >> 31)) continue;
        n++; sum[0] += c & 255; sum[1] += c >> 8 & 255; sum[2] += c >> 16 & 255;
      }
      if (n >= 2) t = 0xff000000u | (sum[2] / n) << 16 | (sum[1] / n) << 8 | sum[0] / n;
      to[y * (size / 2) + x] = t;
    }
    from = to;
  }
  card_flush(at, picture_bytes((uint32_t)smaller, squeezed));
  return picture_name(at, (uint32_t)smaller, squeezed);
}

static int texture_size(int w, int h) {
  int n = 4;
  while (n < w || n < h) n *= 2;
  if (n > 1024) I_Error("card: a picture is too large for a texture");
  return n;
}

/* Paints a patch, Doom's format for pictures with gaps, onto the canvas. */
static void paint_patch(const patch_t *patch, int left, int top, int w, int h, int size) {
  int x;
  for (x = 0; x < SHORT(patch->width); x++) {
    const byte *post = (const byte *)patch + LONG(patch->columnofs[x]);
    if (left + x < 0 || left + x >= w) continue;
    for (; post[0] != 0xff; post += post[1] + 4) {
      int i;
      for (i = 0; i < post[1]; i++) {
        const int y = top + post[0] + i;
        if (y < 0 || y >= h) continue;
        canvas[y * size + left + x] = post[3 + i]; solid[y * size + left + x] = 1;
      }
    }
  }
}

/* These two are private to r_data.c. */
typedef struct { short originx, originy; int patch; } texpatch_t;
struct texture_s { char name[8]; short width, height; int index; struct texture_s *next; short patchcount; texpatch_t patches[1]; };
extern struct texture_s **textures;
extern int numtextures, numflats, framecount, *texturewidthmask;

static uint32_t wall_texture(int number) {
  if (!walls[number]) {
    const struct texture_s *t = textures[number];
    const int w = texturewidthmask[number] + 1, h = t->height, size = texture_size(w, h);
    int i, x, y;
    memset(solid, 0, (size_t)size * size); memset(canvas, 0, (size_t)size * size);
    for (i = 0; i < t->patchcount; i++)
      paint_patch(W_CacheLumpNum(t->patches[i].patch, PU_CACHE), t->patches[i].originx, t->patches[i].originy, w, h, size);
    /* it repeats, so fill the square with it */
    for (y = 0; y < size; y++) for (x = 0; x < size; x++) if (x >= w || y >= h) {
      canvas[y * size + x] = canvas[y % h * size + x % w]; solid[y * size + x] = solid[y % h * size + x % w];
    }
    walls[number] = make_texture(size, 1);
  }
  return walls[number];
}

static uint32_t flat_texture(int number) {
  if (!flats[number]) {
    memcpy(canvas, W_CacheLumpNum(firstflat + number, PU_CACHE), 64 * 64); memset(solid, 1, 64 * 64);
    flats[number] = make_texture(64, 1);
  }
  return flats[number];
}

/* player: 0, or 1 to 3 for the other players, whose green is another color */
static uint32_t sprite_texture(int lump, const patch_t *patch, int player) {
  const int number = lump * 4 + player;
  if (!patches[number]) {
    int i;
    const int w = SHORT(patch->width), h = SHORT(patch->height), size = texture_size(w, h);
    memset(solid, 0, (size_t)size * size); memset(canvas, 0, (size_t)size * size);
    paint_patch(patch, 0, 0, w, h, size);
    if (player) for (i = 0; i < size * size; i++) canvas[i] = translationtables[(player - 1) * 256 + canvas[i]];
    patches[number] = make_texture(size, 0);
  }
  return patches[number];
}

/* -------------------------------------------------------------- triangles ---- */

typedef struct { double x, y, z, r, g, b, u, v; } corner;       /* on screen; u and v in texels */

/* A convex shape. how: see sloppy_look. */
static void put_shape(const corner *c, int n, uint32_t texture, uint32_t how) {
  int i, k;
  const sloppy_look look = {texture, how, 0, 0, 0};
  for (i = 1; i + 1 < n; i++) {
    const corner *t[3];
    sloppy_corner out[3];
    double turn;
    t[0] = &c[0]; t[1] = &c[i]; t[2] = &c[i + 1];
    turn = (t[1]->x - t[0]->x) * (t[2]->y - t[0]->y) - (t[1]->y - t[0]->y) * (t[2]->x - t[0]->x);
    if (turn < 0) { const corner *s = t[1]; t[1] = t[2]; t[2] = s; }
    for (k = 0; k < 3; k++) {
      out[k].x = (int16_t)floor(t[k]->x * 16 + .5); out[k].y = (int16_t)floor(t[k]->y * 16 + .5);
      out[k].z = (uint16_t)fmin(65535, fmax(1, floor(t[k]->z + .5)));
      out[k].r = (uint8_t)(t[k]->r + .5); out[k].g = (uint8_t)(t[k]->g + .5); out[k].b = (uint8_t)(t[k]->b + .5);
      out[k].u = (uint16_t)fmin(65535, fmax(0, floor(t[k]->u * 16 + .5))); out[k].v = (uint16_t)fmin(65535, fmax(0, floor(t[k]->v * 16 + .5)));
    }
    if (triangles == CARD_TRIANGLES) return;
    sloppy_put_look((byte *)card_memory(list_at) + 64 * triangles++, 64, out, &look);
  }
}

/* A rectangle straight on the screen. */
static void put_picture(double x0, double y0, double x1, double y1, double z, double light, const double tint[3],
                        double u0, double v0, double u1, double v1, uint32_t texture, uint32_t how) {
  corner c[4];
  int i;
  for (i = 0; i < 4; i++) {
    const int right = i == 1 || i == 2, low = i >= 2;
    c[i].x = right ? x1 : x0; c[i].y = low ? y1 : y0; c[i].z = z;
    c[i].r = 128 * light * tint[0]; c[i].g = 128 * light * tint[1]; c[i].b = 128 * light * tint[2];
    c[i].u = right ? u1 : u0; c[i].v = low ? v1 : v0;
  }
  put_shape(c, 4, texture, how);
}

/* --------------------------------------------------------------- the view ---- */

/* Doom's world, seen from the player: how far ahead, how far to the right, and how
 * much higher than the eyes. u and v are texels. */
typedef struct { double ahead, right, up, u, v; } spot;
enum { MOST = 64 };                /* corners of a shape while it's being cut */

static struct {
  double x, y, z, sine, cosine, angle;      /* the player's eyes */
  double cx, cy, fx, fy, bottom;            /* the middle of the view, pixels per unit at distance 1, the last row */
  double widest;                            /* right / ahead at the edge of the screen */
  double tint[3];                           /* the whole screen turns red when hurt, for one */
  int bright;                               /* light goggles and the like */
} view;

static void seen(double x, double y, double *ahead, double *right) {
  const double dx = x - view.x, dy = y - view.y;
  *ahead = dx * view.cosine + dy * view.sine; *right = dx * view.sine - dy * view.cosine;
}

/* Keeps the part of a shape where a*ahead + r*right + u*up + tu*u + tv*v + c is above 0. */
static int cut(spot *p, int n, double a, double r, double u, double tu, double tv, double c) {
  spot out[MOST + 2];
  double d[MOST];
  int i, m = 0, any = 0;
  for (i = 0; i < n; i++) { d[i] = p[i].ahead * a + p[i].right * r + p[i].up * u + p[i].u * tu + p[i].v * tv + c; any |= d[i] < 0; }
  if (!any) return n;
  for (i = 0; i < n && m < MOST; i++) {
    const int j = (i + 1) % n;
    if (d[i] >= 0) out[m++] = p[i];
    if ((d[i] >= 0) != (d[j] >= 0) && m < MOST) {
      /* always from the same end, so that neighbours cut their shared edge in the same place */
      const spot *s = d[i] >= 0 ? &p[i] : &p[j], *e = d[i] >= 0 ? &p[j] : &p[i];
      const double ds = d[i] >= 0 ? d[i] : d[j], de = d[i] >= 0 ? d[j] : d[i], t = ds / (ds - de);
      out[m].ahead = s->ahead + (e->ahead - s->ahead) * t; out[m].right = s->right + (e->right - s->right) * t;
      out[m].up = s->up + (e->up - s->up) * t; out[m].u = s->u + (e->u - s->u) * t; out[m].v = s->v + (e->v - s->v) * t; m++;
    }
  }
  memcpy(p, out, (size_t)m * sizeof *p);
  return m;
}

static int cut_to_view(spot *p, int n) {
  n = cut(p, n, 1, 0, 0, 0, 0, -NEAREST);
  n = cut(p, n, view.cx + MARGIN, view.fx, 0, 0, 0, 0);
  n = cut(p, n, width - view.cx + MARGIN, -view.fx, 0, 0, 0, 0);
  n = cut(p, n, view.cy + MARGIN, 0, -view.fy, 0, 0, 0);
  return cut(p, n, view.bottom - view.cy + MARGIN, 0, view.fy, 0, 0, 0);
}

static void on_screen(const spot *p, corner *c) {
  c->x = view.cx + view.fx * p->right / p->ahead; c->y = view.cy - view.fy * p->up / p->ahead;
  c->z = NEAREST * 65000 / p->ahead;          /* what's flat on the screen goes in front, above 65000 */
}

/* Doom gets darker with distance: map 0 of its 32 color maps is the brightest, and
 * the map is start - 1280 / distance. That is also just how a color changes evenly
 * across the machine's screen, as long as it doesn't hit either end. */
enum { ALWAYS_BRIGHT = -1 };
static int light_start(int level) {
  int n = (level >> LIGHTSEGSHIFT) + extralight;
  if (view.bright) return ALWAYS_BRIGHT;
  if (n < 0) n = 0;
  if (n > LIGHTLEVELS - 1) n = LIGHTLEVELS - 1;
  return (LIGHTLEVELS - 1 - n) * 4;
}
static double light_at(int start, double ahead) {
  return start == ALWAYS_BRIGHT ? 1 : (32 - fmin(31, fmax(0, start - 1280 / ahead))) / 32;
}

/* One piece of a wall or floor: cut already, with even light. */
static void put_piece(spot *p, int n, uint32_t texture, uint32_t how, int light) {
  const double size = 1024 >> (texture & 15);
  double u0 = 1e9, u1 = -1e9, v0 = 1e9, v1 = -1e9;
  corner c[MOST];
  int i;
  if (n < 3) return;
  for (i = 0; i < n; i++) { u0 = fmin(u0, p[i].u); u1 = fmax(u1, p[i].u); v0 = fmin(v0, p[i].v); v1 = fmax(v1, p[i].v); }
  /* the machine counts texels from 0 to 4095 */
  u0 = floor(u0 / size) * size; v0 = floor(v0 / size) * size;
  if (u1 - u0 > 4095 || v1 - v0 > 4095) {
    const int across = u1 - u0 > 4095;
    const double at = across ? u0 + 2048 : v0 + 2048;
    spot half[MOST];
    memcpy(half, p, (size_t)n * sizeof *p);
    put_piece(half, cut(half, n, 0, 0, 0, across, !across, -at), texture, how, light);
    put_piece(p, cut(p, n, 0, 0, 0, -across, -!across, at), texture, how, light);
    return;
  }
  for (i = 0; i < n; i++) {
    const double l = 128 * light_at(light, p[i].ahead);
    on_screen(&p[i], &c[i]);
    c[i].r = l * view.tint[0]; c[i].g = l * view.tint[1]; c[i].b = l * view.tint[2];
    c[i].u = p[i].u - u0; c[i].v = p[i].v - v0;
  }
  put_shape(c, n, texture, how);
}

static void put_surface(spot *p, int n, uint32_t texture, uint32_t how, int light) {
  n = cut_to_view(p, n);
  if (n < 3) return;
  if (light > 0) {                 /* apart where the light reaches either end */
    const double ends[2] = {1280. / light, light > 31 ? 1280. / (light - 31) : 0};
    int k;
    for (k = 0; k < 2; k++) if (ends[k] > 0) {
      spot closer[MOST];
      memcpy(closer, p, (size_t)n * sizeof *p);
      put_piece(closer, cut(closer, n, -1, 0, 0, 0, 0, ends[k]), texture, how, light);
      n = cut(p, n, 1, 0, 0, 0, 0, -ends[k]);
      if (n < 3) return;
    }
  }
  put_piece(p, n, texture, how, light);
}

/* The sky is a picture on the inside of a cylinder that moves with the player. The
 * shape only says where it shows. Upright strips stand in for the curve. */
static void put_sky(spot *p, int n) {
  const uint32_t texture = wall_texture(texturetranslation[skytexture]);
  const double strip = 63, size = 1024 >> (texture & 15);
  double x0 = 1e9, x1 = -1e9, x;
  int i;
  n = cut_to_view(p, n);
  if (n < 3) return;
  for (i = 0; i < n; i++) { const double at = view.fx * p[i].right / p[i].ahead; x0 = fmin(x0, at); x1 = fmax(x1, at); }
  for (x = floor(x0 / strip) * strip; x < x1; x += strip) {
    spot s[MOST];
    corner c[MOST];
    int m = n;
    double u0 = 1e9;
    memcpy(s, p, (size_t)n * sizeof *p);
    m = cut(s, m, -x, view.fx, 0, 0, 0, 0); m = cut(s, m, x + strip, -view.fx, 0, 0, 0, 0);
    if (m < 3) continue;
    for (i = 0; i < m; i++) {
      on_screen(&s[i], &c[i]);
      c[i].u = (atan((c[i].x - view.cx) / view.fx) - view.angle) * 512 / PI;       /* 1024 texels all the way round */
      c[i].v = fmax(0, 100 + (c[i].y - view.cy) * 200 / height);
      c[i].r = 128 * view.tint[0]; c[i].g = 128 * view.tint[1]; c[i].b = 128 * view.tint[2];
      u0 = fmin(u0, c[i].u);
    }
    for (i = 0; i < m; i++) c[i].u -= floor(u0 / size) * size;
    put_shape(c, m, texture, 0);
  }
}

/* ----------------------------------------------- the shapes of the floors ---- */

/* Doom's maps list the walls around each piece of floor, but not all its edges. The
 * rest are the lines the map was divided along. Every edge is moved outwards a
 * little: Doom rounded the corners, and this covers the gaps that would leave. */
static const double SPARE = .5;
typedef struct { double x, y; } point;
typedef struct { int n; point *p; } outline;
typedef struct { double x0, y0, x1, y1; } box;
static outline *floors;
static box (*boxes)[2];            /* what each half of each division holds. Doom's own boxes leave out floor away from walls. */
static int floors_map = -1, floors_count;

static int cut_floor(point *p, int n, double x, double y, double dx, double dy, double side) {
  point out[MOST];
  double d[MOST];
  const double length = sqrt(dx * dx + dy * dy);
  int i, m = 0;
  if (length == 0) return n;
  for (i = 0; i < n; i++) d[i] = side * ((p[i].x - x) * dy - (p[i].y - y) * dx) / length + SPARE;
  for (i = 0; i < n; i++) {
    const int j = (i + 1) % n;
    if (d[i] >= 0 && m < MOST) out[m++] = p[i];
    if ((d[i] >= 0) != (d[j] >= 0) && m < MOST) {
      const double t = d[i] / (d[i] - d[j]);
      out[m].x = p[i].x + (p[j].x - p[i].x) * t; out[m].y = p[i].y + (p[j].y - p[i].y) * t; m++;
    }
  }
  memcpy(p, out, (size_t)m * sizeof *p);
  return m;
}

static void grow(box *b, double x, double y) {
  b->x0 = fmin(b->x0, x); b->x1 = fmax(b->x1, x); b->y0 = fmin(b->y0, y); b->y1 = fmax(b->y1, y);
}

static void find_floors(int node, const point *p, int n, box *around) {
  point part[MOST];
  int k;
  if (node & NF_SUBSECTOR) {
    const int number = node == -1 ? 0 : node & ~NF_SUBSECTOR;
    const subsector_t *s = &subsectors[number];
    memcpy(part, p, (size_t)n * sizeof *p);
    for (k = 0; k < s->numlines; k++) {
      const seg_t *l = &segs[s->firstline + k];
      grow(around, l->v1->x / 65536., l->v1->y / 65536.); grow(around, l->v2->x / 65536., l->v2->y / 65536.);
      n = cut_floor(part, n, l->v1->x / 65536., l->v1->y / 65536., (l->v2->x - l->v1->x) / 65536., (l->v2->y - l->v1->y) / 65536., 1);
    }
    floors[number].n = n > 2 ? n : 0;
    for (k = 0; k < floors[number].n; k++) grow(around, part[k].x, part[k].y);
    if (n > 2) { floors[number].p = malloc((size_t)n * sizeof *p); memcpy(floors[number].p, part, (size_t)n * sizeof *p); }
    return;
  }
  for (k = 0; k < 2; k++) {
    const node_t *d = &nodes[node];
    const box nothing = {1e9, 1e9, -1e9, -1e9};
    box *half = &boxes[node][k];
    int m;
    memcpy(part, p, (size_t)n * sizeof *p);
    m = cut_floor(part, n, d->x / 65536., d->y / 65536., d->dx / 65536., d->dy / 65536., k ? -1 : 1);
    *half = nothing;
    find_floors(d->children[k], part, m, half);
    if (half->x0 <= half->x1) { grow(around, half->x0, half->y0); grow(around, half->x1, half->y1); }
  }
}

static void new_map(void) {
  const point all[4] = {{-33000, -33000}, {-33000, 33000}, {33000, 33000}, {33000, -33000}};
  const int map = gameepisode * 100 + gamemap;
  box whole = {0, 0, 0, 0};
  int i;
  if (map == floors_map) return;
  for (i = 0; i < floors_count; i++) free(floors[i].p);
  free(floors); free(boxes);
  floors_map = map; floors_count = numsubsectors;
  floors = calloc((size_t)numsubsectors, sizeof *floors);
  boxes = calloc((size_t)numnodes + 1, sizeof *boxes);
  find_floors(numnodes ? numnodes - 1 : -1, all, 4, &whole);
  /* another map uses other textures: start over */
  textures_free = textures_at; overlay = 0;
  free(walls); free(flats); free(patches);
  walls = calloc((size_t)numtextures, 4); flats = calloc((size_t)numflats, 4); patches = calloc((size_t)numspritelumps * 4, 4);
}

/* ------------------------------------------------- what hides what's behind ---- */

/* The parts of the screen that walls already fill from top to bottom, from left to
 * right, as right / ahead. */
typedef struct { double from, to; } range;
static range filled[1024];
static int filled_count;

static int is_filled(double from, double to) {
  int i;
  for (i = 0; i < filled_count; i++) if (filled[i].from <= from && filled[i].to >= to) return 1;
  return 0;
}
static void fill(double from, double to) {
  int i = 0, j;
  while (i < filled_count && filled[i].to < from) i++;
  for (j = i; j < filled_count && filled[j].from <= to; j++) { from = fmin(from, filled[j].from); to = fmax(to, filled[j].to); }
  if (j == i && filled_count == 1024) return;
  memmove(&filled[i + 1], &filled[j], (size_t)(filled_count - j) * sizeof *filled);
  filled_count += 1 - (j - i);
  filled[i].from = from; filled[i].to = to;
}

/* From where to where a line is seen. Returns 0 if it isn't. */
static int line_seen(double x1, double y1, double x2, double y2, double *from, double *to) {
  double a1, r1, a2, r2;
  int k;
  seen(x1, y1, &a1, &r1); seen(x2, y2, &a2, &r2);
  for (k = -1; k <= 1; k += 2) {
    const double d1 = a1 * view.widest + k * r1, d2 = a2 * view.widest + k * r2;
    if (d1 <= 0 && d2 <= 0) return 0;
    if (d1 < 0) { const double t = d1 / (d1 - d2); a1 += (a2 - a1) * t; r1 += (r2 - r1) * t; }
    else if (d2 < 0) { const double t = d2 / (d2 - d1); a2 += (a1 - a2) * t; r2 += (r1 - r2) * t; }
  }
  *from = r1 / fmax(a1, 1e-6); *to = r2 / fmax(a2, 1e-6);
  return 1;
}

static int box_seen(const box *b) {
  const double x0 = b->x0, x1 = b->x1, y0 = b->y0, y1 = b->y1;
  const point p[5] = {{x0, y0}, {x1, y0}, {x1, y1}, {x0, y1}, {x0, y0}};
  double least = 1e9, most = -1e9, from, to;
  int i;
  if (view.x >= x0 - 1 && view.x <= x1 + 1 && view.y >= y0 - 1 && view.y <= y1 + 1) return 1;
  for (i = 0; i < 4; i++) if (line_seen(p[i].x, p[i].y, p[i + 1].x, p[i + 1].y, &from, &to)) {
    least = fmin(least, fmin(from, to)); most = fmax(most, fmax(from, to));
  }
  return least <= most && !is_filled(least, most);
}

/* ------------------------------------------------------- walls and floors ---- */

static double units(fixed_t f) { return f / 65536.; }

enum { AS_SKY = 256 };             /* in place of the bits for sloppy_look */

/* Part of a wall between two heights. first is the height of the texture's first row. */
static void put_wall(const seg_t *l, double low, double high, int number, double first, uint32_t how, int light) {
  spot p[MOST];
  const double x1 = units(l->v1->x), y1 = units(l->v1->y), x2 = units(l->v2->x), y2 = units(l->v2->y);
  const double u1 = units(l->sidedef->textureoffset) + units(l->offset), u2 = u1 + sqrt((x2 - x1) * (x2 - x1) + (y2 - y1) * (y2 - y1));
  int i;
  if (high <= low || (number == 0 && how != AS_SKY)) return;
  seen(x1, y1, &p[0].ahead, &p[0].right); seen(x2, y2, &p[1].ahead, &p[1].right);
  p[0].u = u1; p[1].u = u2;
  p[2] = p[1]; p[3] = p[0];
  for (i = 0; i < 4; i++) { const double at = i < 2 ? high : low; p[i].up = at - view.z; p[i].v = first - at; }
  if (how == AS_SKY) put_sky(p, 4);
  else put_surface(p, 4, wall_texture(texturetranslation[number]), how, light);
}
static void put_line(const seg_t *l) {
  const sector_t *front = l->frontsector, *back = l->backsector;
  const side_t *side = l->sidedef;
  const int flags = l->linedef->flags;
  const double floor1 = units(front->floorheight), ceiling1 = units(front->ceilingheight), shift = units(side->rowoffset);
  double from, to, floor2, ceiling2, top = ceiling1;
  int light;
  if (!line_seen(units(l->v1->x), units(l->v1->y), units(l->v2->x), units(l->v2->y), &from, &to) || from >= to) return;   /* or seen from behind */
  if (is_filled(from, to)) return;
  l->linedef->flags |= ML_MAPPED;
  /* Doom lights walls along one axis less than those along the other */
  light = light_start(front->lightlevel + (l->v1->y == l->v2->y ? -16 : l->v1->x == l->v2->x ? 16 : 0));

  if (!back) {
    put_wall(l, floor1, ceiling1, side->midtexture,
             (flags & ML_DONTPEGBOTTOM ? floor1 + units(textureheight[side->midtexture]) : ceiling1) + shift, SLOPPY_PERSPECTIVE, light);
    fill(from, to);
    return;
  }
  floor2 = units(back->floorheight); ceiling2 = units(back->ceilingheight);
  if (front->ceilingpic == skyflatnum && back->ceilingpic == skyflatnum) {
    /* no wall between two pieces of sky, but nothing behind it shows either */
    put_wall(l, ceiling2, ceiling1, 0, 0, AS_SKY, 0);
    top = ceiling2;
  } else if (ceiling2 < ceiling1)
    put_wall(l, fmax(ceiling2, floor1), ceiling1, side->toptexture,
             (flags & ML_DONTPEGTOP ? ceiling1 : ceiling2 + units(textureheight[side->toptexture])) + shift, SLOPPY_PERSPECTIVE, light);
  if (floor2 > floor1)
    put_wall(l, floor1, fmin(floor2, ceiling1), side->bottomtexture, (flags & ML_DONTPEGBOTTOM ? top : floor2) + shift, SLOPPY_PERSPECTIVE, light);
  if (side->midtexture) {          /* a grate or the like: hangs there once, doesn't repeat downwards */
    const double tall = units(textureheight[side->midtexture]), low = fmax(floor1, floor2), high = fmin(ceiling1, ceiling2);
    const double first = (flags & ML_DONTPEGBOTTOM ? low + tall : high) + shift;
    put_wall(l, fmax(low, first - tall + .05), fmin(high, first), side->midtexture, first, SLOPPY_PERSPECTIVE | SLOPPY_SEE_THROUGH, light);
  }
  if (ceiling2 <= floor1 || floor2 >= ceiling1 || ceiling2 <= floor2) fill(from, to);
}

static void put_floor(const outline *f, double at, int number, int light) {
  spot p[MOST];
  int i;
  for (i = 0; i < f->n; i++) {
    seen(f->p[i].x, f->p[i].y, &p[i].ahead, &p[i].right);
    p[i].up = at - view.z; p[i].u = f->p[i].x; p[i].v = -f->p[i].y;
  }
  if (number == skyflatnum) put_sky(p, f->n);
  else put_surface(p, f->n, flat_texture(flattranslation[number]), SLOPPY_PERSPECTIVE, light);
}

/* --------------------------------------------------------- monsters and things ---- */

static void put_thing(const mobj_t *thing, int light) {
  const spriteframe_t *frame = &sprites[thing->sprite].spriteframes[thing->frame & FF_FRAMEMASK];
  const int turn = frame->rotate ? (int)((R_PointToAngle(thing->x, thing->y) - thing->angle + (unsigned)(ANG45 / 2) * 9) >> 29) : 0;
  const int lump = frame->lump[turn];
  const patch_t *patch = W_CacheLumpNum(firstspritelump + lump, PU_CACHE);
  const double w = SHORT(patch->width), h = SHORT(patch->height);
  double ahead, right, top = units(thing->z) + units(spritetopoffset[lump]), lit, nearer, lower, below;
  uint32_t texture;
  spot p[MOST];
  corner c[MOST];
  int i, n;
  seen(units(thing->x), units(thing->y), &ahead, &right);
  if (ahead < NEAREST || fabs(right) > 4 * ahead) return;
  /* A little closer than it is, so that a wall it leans into doesn't cut it. Doom also
   * lets things reach below the floor, and paints that part over the floor in front. The
   * same line of sight meets the floor sooner, so the lower end has to come closer. */
  nearer = NEAREST * 65000 / fmax(NEAREST, ahead - 8);
  lower = nearer; below = units(thing->floorz) - (top - h);
  if (below > 0 && below < 32 && thing->floorz < viewz)
    lower = fmax(nearer, 1.02 * NEAREST * 65000 / ahead * (1 + below / fmax(8, view.z - units(thing->floorz))));
  right -= units(spriteoffset[lump]);
  for (i = 0; i < 4; i++) {
    const int far_side = i == 1 || i == 2;
    p[i].ahead = ahead; p[i].right = right + (far_side ? w : 0); p[i].up = (i < 2 ? top : top - h) - view.z;
    p[i].u = far_side != frame->flip[turn] ? w : 0; p[i].v = i < 2 ? 0 : h;
  }
  n = cut_to_view(p, 4);
  if (n < 3) return;
  texture = sprite_texture(lump, patch, (thing->flags & MF_TRANSLATION) >> MF_TRANSSHIFT);
  lit = thing->flags & MF_SHADOW ? .06 : thing->frame & FF_FULLBRIGHT ? 1 : light_at(light, ahead);
  for (i = 0; i < n; i++) {
    on_screen(&p[i], &c[i]);
    c[i].z = fmin(65000, nearer + (lower - nearer) * p[i].v / h);
    c[i].r = 128 * lit * view.tint[0]; c[i].g = 128 * lit * view.tint[1]; c[i].b = 128 * lit * view.tint[2];
    c[i].u = p[i].u; c[i].v = p[i].v;
  }
  put_shape(c, n, texture, SLOPPY_SEE_THROUGH);
}

static void put_weapon(const pspdef_t *w) {
  const double across = view.fx / 160, down = height / 200.;
  const spriteframe_t *frame;
  const patch_t *patch;
  double left, top, wide, light;
  int lump, start;
  if (!w->state) return;
  frame = &sprites[w->state->sprite].spriteframes[w->state->frame & FF_FRAMEMASK];
  lump = frame->lump[0];
  patch = W_CacheLumpNum(firstspritelump + lump, PU_CACHE);
  wide = SHORT(patch->width);
  left = units(w->sx) - 160 - units(spriteoffset[lump]);
  top = units(w->sy) - units(spritetopoffset[lump]) - 100.5;       /* from the middle of the view */
  start = light_start(viewplayer->mo->subsector->sector->lightlevel);
  light = w->state->frame & FF_FULLBRIGHT || start < 0 ? 1 : (32 - fmin(31, fmax(0, start - 23))) / 32;
  if (viewplayer->powers[pw_invisibility] > 4 * 32 || viewplayer->powers[pw_invisibility] & 8) light = .06;
  put_picture(view.cx + left * across, view.cy + top * down, view.cx + (left + wide) * across, view.cy + (top + SHORT(patch->height)) * down,
              65400, light, view.tint, frame->flip[0] ? wide : 0, 0, frame->flip[0] ? 0 : wide, SHORT(patch->height),
              sprite_texture(lump, patch, 0), SLOPPY_SEE_THROUGH);
}

/* ------------------------------------------------------------ the whole view ---- */

/* From near to far, so that most of what's hidden is hidden by something already
 * drawn, and never gets a color. */
static void visit(int node) {
  int side;
  if (!(node & NF_SUBSECTOR)) {
    const node_t *n = &nodes[node];
    side = R_PointOnSide(viewx, viewy, (node_t *)n);
    visit(n->children[side]);
    if (box_seen(&boxes[node][side ^ 1])) visit(n->children[side ^ 1]);
    return;
  }
  {
    const int number = node == -1 ? 0 : node & ~NF_SUBSECTOR;
    const subsector_t *s = &subsectors[number];
    sector_t *sector = s->sector;
    const int light = light_start(sector->lightlevel);
    int i;
    if (is_filled(-view.widest, view.widest)) return;
    if (sector->validcount != validcount) {        /* a sector can be in several pieces */
      mobj_t *t;
      sector->validcount = validcount;
      for (t = sector->thinglist; t; t = t->snext) put_thing(t, light);
    }
    for (i = 0; i < s->numlines; i++) put_line(&segs[s->firstline + i]);
    if (units(sector->floorheight) < view.z) put_floor(&floors[number], units(sector->floorheight), sector->floorpic, light);
    if (units(sector->ceilingheight) > view.z) put_floor(&floors[number], units(sector->ceilingheight), sector->ceilingpic, light);
  }
}

/* Takes the place of the function of this name in r_main.c, which is renamed when
 * that file is compiled. */
void R_NotThisOne(player_t *player);
uint32_t *card_original;
void R_RenderPlayerView(player_t *player) {
  const byte *palette = W_CacheLumpName("PLAYPAL", PU_CACHE);
  int i, y;
  if (card_original) {
    R_NotThisOne(player);
    for (y = 0; y < SCREENHEIGHT; y++) for (i = 0; i < SCREENWIDTH; i++) {
      const int inside = y >= viewwindowy && y < viewwindowy + viewheight && i >= viewwindowx && i < viewwindowx + scaledviewwidth;
      const byte c = I_VideoBuffer[y * SCREENWIDTH + i];
      card_original[y * SCREENWIDTH + i] = inside ? (uint32_t)colors[c].r << 16 | (uint32_t)colors[c].g << 8 | (uint32_t)colors[c].b : 0xffffffffu;
    }
  }
  new_map();
  viewplayer = player;
  viewx = player->mo->x; viewy = player->mo->y; viewz = player->viewz; viewangle = player->mo->angle + viewangleoffset;
  extralight = player->extralight;
  framecount++; validcount++;
  view.x = units(viewx); view.y = units(viewy); view.z = units(viewz);
  view.angle = viewangle * (PI / 2147483648.);
  view.sine = sin(view.angle); view.cosine = cos(view.angle);
  /* the same proportions as Doom on a 4:3 screen, with more to see at the sides */
  view.fy = viewwidth / 2 * (height / 200.); view.fx = view.fy / 1.2;
  view.cx = width / 2.; view.cy = (viewwindowy + viewheight / 2) * (height / 200.);
  view.bottom = (viewwindowy + viewheight) * (height / 200.);
  view.widest = width / 2. / view.fx;
  view.bright = player->fixedcolormap != 0;
  /* When you are hurt, or pick something up, Doom changes the palette. White shows how. */
  view.tint[0] = (double)colors[4].r / palette[12]; view.tint[1] = (double)colors[4].g / palette[13]; view.tint[2] = (double)colors[4].b / palette[14];
  for (i = 0; i < 3; i++) view.tint[i] = fmin(1.9, view.tint[i]);

  triangles = 0; in_level = 1;
  for (y = 0; y < viewheight; y++) memset(I_VideoBuffer + (viewwindowy + y) * SCREENWIDTH + viewwindowx, SEE_THROUGH, (size_t)scaledviewwidth);
  NetUpdate();
  for (i = NUMPSPRITES - 1; i >= 0; i--) put_weapon(&player->psprites[i]);
  filled_count = 0;
  visit(numnodes ? numnodes - 1 : -1);
  NetUpdate();
}

/* What Doom painted itself: everything outside a level, or else the status bar and
 * whatever is written across the view. */
static void put_overlay(void) {
  static const double plain[3] = {1, 1, 1};
  int first = 0, last = SCREENHEIGHT, x, y, k, part;
  byte *memory;
  if (!overlay) overlay = sloppy_texture(texture_room(1, 0), 1);
  memory = card_memory((overlay & ~63u) + sloppy_level_start(0, 1));
  for (y = 0; y < SCREENHEIGHT; y++) for (x = 0; x < SCREENWIDTH; x++) {
    const int c = I_VideoBuffer[y * SCREENWIDTH + x];
    const uint32_t t = in_level && c == SEE_THROUGH ? 0 : 0xff000000u | (uint32_t)colors[c].r << 16 | (uint32_t)colors[c].g << 8 | (uint32_t)colors[c].b;
    memcpy(memory + sloppy_texel(1, 0, (uint32_t)x, (uint32_t)y), &t, 4);
  }
  card_flush((overlay & ~63u) + sloppy_level_start(0, 1), 512 * 512 * 4);
  /* one rectangle for the status bar, one around what's written in the view */
  for (part = 0; part < 2; part++) {
    const int from = in_level && !part ? viewwindowy + viewheight : 0, to = in_level && part ? viewwindowy + viewheight : SCREENHEIGHT;
    if (!in_level && part) break;
    first = to; last = from;
    for (y = from; y < to; y++) for (k = 0; k < SCREENWIDTH; k++) if (!in_level || I_VideoBuffer[y * SCREENWIDTH + k] != SEE_THROUGH) {
      if (y < first) first = y;
      last = y + 1;
      break;
    }
    if (first < last) put_picture(0, first * (height / 200.), width, last * (height / 200.), 65535, 1, plain,
                                  0, first, SCREENWIDTH, last, overlay, SLOPPY_SEE_THROUGH | SLOPPY_FINE);
  }
}

int card_frame(void) {
  int n;
  if (!in_level) triangles = 0;
  if (!walls) {                    /* no map yet */
    walls = calloc((size_t)numtextures, 4); flats = calloc((size_t)numflats, 4); patches = calloc((size_t)numspritelumps * 4, 4);
  }
  put_overlay();
  in_level = 0;
  n = triangles;
  card_flush(list_at, (uint32_t)n * 64);
  return n;
}
