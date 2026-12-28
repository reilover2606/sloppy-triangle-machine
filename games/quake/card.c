/* Quake, drawn by the sloppy triangle machine.
 *
 * Quake's own code runs the game. This file lists its view as triangles for the
 * machine: the level, doors and lifts, monsters and things, the weapon, explosions,
 * sparks, sky and water. Walls and floors keep their light apart from their texture, as
 * Quake does: all light goes in a few large light maps, and the machine multiplies the
 * two. Quake still paints its status bar, messages and menus into a 320x240 picture.
 * That becomes a texture on a rectangle in front of everything.
 *
 * Quake also draws the view its own way each time. That keeps its sparks moving, and
 * gives something to compare with, but a board could do without most of it.
 *
 * It works on Quake's data structures and follows its renderer (r_*.c) closely, so
 * unlike the rest of this repository it is under Quake's license: you can redistribute
 * it and/or modify it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 2 of the License, or (at your option)
 * any later version. It comes without any warranty.
 */
#include "quakedef.h"
#include "r_local.h"
#include "d_local.h"
#include "quakegeneric.h"
#include "card.h"
#include "../squeezed.h"

#define PI 3.14159265358979323846
enum { SEE_THROUGH = 255, FIRST_GLOWING = 224 };         /* places in Quake's palette */
static const double NEAREST = 4;   /* nothing closer than this is drawn, the weapon excepted */
static const double MARGIN = 8;    /* pixels drawn beyond the view's edges */

static int width, height;
static uint32_t list_at, textures_at, textures_end, textures_free;
static int triangles, in_level;
static byte palette[768];          /* as it is now: Quake tints it when you're hurt, or under water */
uint32_t card_original[320 * 240];
int card_sharp;

void QG_SetPalette(unsigned char p[768]) { memcpy(palette, p, sizeof palette); }

void card_setup(int w, int h, uint32_t list, uint32_t textures, uint32_t texture_bytes) {
  width = w; height = h; list_at = list;
  textures_at = textures_free = textures; textures_end = textures + texture_bytes;
}

/* --------------------------------------------------------------- textures ---- */

static byte canvas[1024 * 1024];                         /* a texture in Quake's colors */
static uint32_t shades[2 * 1024 * 1024];

static uint32_t room_for(uint32_t bytes) {
  const uint32_t at = textures_free;
  textures_free += (bytes + 4095) & ~4095u;
  if (textures_free > textures_end) Sys_Error("card: out of memory for textures");
  return at;
}

/* Turns the canvas, size by size texels, into a texture with all its smaller versions.
 * glows: it will be drawn with SLOPPY_GLOW, which only matters if it's squeezed.
 * The fourth byte is 255, or 254 where it glows, or 0 where there's nothing. */
static void fill_texture(uint32_t at, int smaller, int see_through, int squeezed, int glows) {
  int size = 1024 >> smaller, level, x, y, k;
  uint32_t *from = shades, *to;
  byte *memory = card_memory(at);
  for (x = 0; x < size * size; x++) {
    const int c = canvas[x];
    shades[x] = see_through && c == SEE_THROUGH ? 0 : (c >= FIRST_GLOWING ? 0xfe000000u : 0xff000000u) |
                (uint32_t)host_basepal[3 * c] << 16 | (uint32_t)host_basepal[3 * c + 1] << 8 | host_basepal[3 * c + 2];
  }
  for (level = 0; size >= 4; level++, size /= 2) {
    put_level(memory, (uint32_t)smaller, (uint32_t)level, size, from, squeezed, glows);
    to = from + size * size;
    for (y = 0; y < size / 2; y++) for (x = 0; x < size / 2; x++) {
      uint32_t sum[3] = {0, 0, 0}, n = 0, glowing = 0, t = 0;
      for (k = 0; k < 4; k++) {
        const uint32_t c = from[(2 * y + k / 2) * size + 2 * x + k % 2];
        if (!(c >> 31)) continue;
        n++; glowing += !(c >> 24 & 1); sum[0] += c & 255; sum[1] += c >> 8 & 255; sum[2] += c >> 16 & 255;
      }
      if (n >= 2) t = (glowing * 2 > n ? 0xfe000000u : 0xff000000u) | (sum[2] / n) << 16 | (sum[1] / n) << 8 | sum[0] / n;
      to[y * (size / 2) + x] = t;
    }
    from = to;
  }
  card_flush(at, picture_bytes((uint32_t)smaller, squeezed));
}

static int smaller_for(int size) {
  int smaller = 0;
  if (size > 1024) Sys_Error("card: a picture is too large for a texture");
  while (smaller < 8 && 1024 >> (smaller + 1) >= size) smaller++;
  return smaller;
}

/* What has been made for something of Quake's: its address and a number tell which. */
typedef struct { const void *what; int part; uint32_t texture; double time; } made;
enum { MADE_LOG = 13 };
static made table[1 << MADE_LOG];
static made *look_up(const void *what, int part) {
  uint32_t i = (uint32_t)(((uintptr_t)what >> 3) * 2654435761u + (uint32_t)part * 40503u) >> 7 & ((1 << MADE_LOG) - 1), n;
  for (n = 0; n < 1 << MADE_LOG; n++, i = (i + 1) & ((1 << MADE_LOG) - 1)) {
    if (!table[i].what) { table[i].what = what; table[i].part = part; table[i].time = -1; return &table[i]; }
    if (table[i].what == what && table[i].part == part) return &table[i];
  }
  Sys_Error("card: too many textures");
  return 0;
}

/* Does any of it glow? */
static int glowing(const byte *pixels, int n, int see_through) {
  int i;
  for (i = 0; i < n; i++) if (pixels[i] >= FIRST_GLOWING && !(see_through && pixels[i] == SEE_THROUGH)) return 1;
  return 0;
}

/* A picture of w by h, in the corner of a square. repeat: fill the square with it. */
static uint32_t picture_texture(const void *what, int part, const byte *pixels, int w, int h, int repeat, int see_through) {
  made *m = look_up(what, part);
  if (!m->texture) {
    /* a square that isn't a whole number of pictures wide needs room for the longest surface */
    const int whole = !(w & (w - 1)) && !(h & (h - 1)), large = w > h ? w : h;
    const int smaller = smaller_for(repeat && !whole ? large + 272 : large), size = 1024 >> smaller;
    const int glows = glowing(pixels, w * h, see_through), squeezed = squeezable((uint32_t)smaller, see_through, glows);
    const uint32_t at = room_for(picture_bytes((uint32_t)smaller, squeezed));
    int x, y;
    for (y = 0; y < size; y++) for (x = 0; x < size; x++)
      canvas[y * size + x] = repeat || (x < w && y < h) ? pixels[y % h * w + x % w] : see_through ? SEE_THROUGH : pixels[(y < h ? y : h - 1) * w + (x < w ? x : w - 1)];
    fill_texture(at, smaller, see_through, squeezed, glows);
    m->texture = picture_name(at, (uint32_t)smaller, squeezed);
  }
  return m->texture;
}

/* Water, slime, lava and gates: Quake bends them as it draws. 128 texels are a whole wave
 * both ways, so a texture of that size, made again every frame, can hold the result.
 * It's never squeezed, and neither is the sky: that would take the processor too long. */
static uint32_t water_texture(texture_t *t) {
  made *m = look_up(t, 0);
  if (!m->texture) m->texture = sloppy_texture(room_for(sloppy_texture_bytes(3)), 3);
  if (m->time != cl.time) {
    const int *wave = sintable + ((int)(cl.time * SPEED) & (CYCLE - 1));
    const byte *pixels = (byte *)t + t->offsets[0];
    int x, y;
    for (y = 0; y < 128; y++) for (x = 0; x < 128; x++)
      canvas[y * 128 + x] = pixels[(((y << 16) + wave[x]) >> 16 & 63) * 64 + (((x << 16) + wave[y]) >> 16 & 63)];
    fill_texture((m->texture & ~63u) + sloppy_level_start(0, 3), 3, 0, 0, 0);
    m->time = cl.time;
  }
  return m->texture;
}

/* The clouds: a layer with holes in front of another, moving past it. */
static uint32_t sky_texture(texture_t *t) {
  made *m = look_up(t, 0);
  if (!m->texture) m->texture = sloppy_texture(room_for(sloppy_texture_bytes(3)), 3);
  if (m->time != cl.time) {
    const byte *pixels = (byte *)t + t->offsets[0];
    const int shift = (int)(skytime * skyspeed);
    int x, y;
    for (y = 0; y < 128; y++) for (x = 0; x < 128; x++) {
      const byte front = pixels[((y + shift) & 127) * 256 + ((x + shift) & 127)];
      canvas[y * 128 + x] = front ? front : pixels[y * 256 + 128 + x];
    }
    fill_texture((m->texture & ~63u) + sloppy_level_start(0, 3), 3, 0, 0, 0);
    m->time = cl.time;
  }
  return m->texture;
}

/* ------------------------------------------------------------------ light ---- */

/* Every surface has a small light map, a texel for every 16 of its texture's. They are
 * packed into large ones, with a border for what's blended just outside. */
typedef struct { const msurface_t *surface; uint32_t map; short x, y; int styles[MAXLIGHTMAPS]; int lit; } patch;
enum { MAPS = 8, PATCH_LOG = 17 };
static patch *patches;
static uint32_t maps[MAPS];
static int map_count, row_x, row_y, row_height;

/* Newer levels come with a file of colored light, three bytes for every one of the level's. */
static byte *colored;
static int colored_size;
static void find_colors(void) {
  char name[MAX_QPATH];
  FILE *f = 0;
  const char *dot = strrchr(cl.worldmodel->name, '.');
  int size;
  free(colored); colored = 0; colored_size = 0;
  if (!dot || dot - cl.worldmodel->name > MAX_QPATH - 5) return;
  memcpy(name, cl.worldmodel->name, (size_t)(dot - cl.worldmodel->name)); strcpy(name + (dot - cl.worldmodel->name), ".lit");
  size = COM_FOpenFile(name, &f);
  if (!f) return;
  if (size > 8 && (colored = malloc((size_t)size)) && fread(colored, 1, (size_t)size, f) == (size_t)size && !memcmp(colored, "QLIT\1\0\0", 8)) colored_size = size - 8;
  else { free(colored); colored = 0; }
  fclose(f);
}

static patch *patch_for(const msurface_t *s) {
  uint32_t i = (uint32_t)(((uintptr_t)s >> 3) * 2654435761u) >> 9 & ((1 << PATCH_LOG) - 1);
  while (patches[i].surface && patches[i].surface != s) i = (i + 1) & ((1 << PATCH_LOG) - 1);
  return &patches[i];
}

static const patch *light_for(msurface_t *s) {
  const int w = (s->extents[0] >> 4) + 1, h = (s->extents[1] >> 4) + 1, lit = s->dlightframe == r_framecount && s->dlightbits;
  patch *p = patch_for(s);
  int i, k, x, y, changed = lit || p->lit;
  static int sum[64 * 64][3];
  int c;
  const byte *colors = 0;
  if (w > 62 || h > 62) return 0;
  if (!p->surface) {
    if (row_x + w + 2 > 1024) { row_x = 0; row_y += row_height; row_height = 0; }
    if (!map_count || row_y + h + 2 > 1024) {
      if (map_count == MAPS) Sys_Error("card: too much light");
      maps[map_count++] = room_for(1024 * 1024 * 4); row_x = row_y = row_height = 0;
    }
    p->surface = s; p->map = maps[map_count - 1]; p->x = (short)(row_x + 1); p->y = (short)(row_y + 1);
    row_x += w + 2; if (h + 2 > row_height) row_height = h + 2;
    changed = 1;
  }
  for (i = 0; i < MAXLIGHTMAPS && s->styles[i] != 255; i++)
    if (p->styles[i] != d_lightstylevalue[s->styles[i]]) { p->styles[i] = d_lightstylevalue[s->styles[i]]; changed = 1; }
  if (!changed) return p;
  p->lit = lit;
  if (s->samples && colored && s->samples >= cl.worldmodel->lightdata && (s->samples - cl.worldmodel->lightdata + MAXLIGHTMAPS * w * h) * 3 <= colored_size)
    colors = colored + 8 + 3 * (s->samples - cl.worldmodel->lightdata);
  for (k = 0; k < w * h; k++) for (c = 0; c < 3; c++) sum[k][c] = r_refdef.ambientlight << 8;
  if (s->samples) for (i = 0; i < MAXLIGHTMAPS && s->styles[i] != 255; i++)
    for (k = 0; k < w * h; k++) for (c = 0; c < 3; c++) sum[k][c] += (colors ? colors[3 * (i * w * h + k) + c] : s->samples[i * w * h + k]) * p->styles[i];
  if (lit) for (i = 0; i < MAX_DLIGHTS; i++) if (s->dlightbits & (1 << i)) {
    const dlight_t *l = &cl_dlights[i];
    const mtexinfo_t *t = s->texinfo;
    const float away = DotProduct(l->origin, s->plane->normal) - s->plane->dist, strength = l->radius - fabs(away);
    vec3_t at;
    float u, v;
    if (strength < l->minlight) continue;
    for (k = 0; k < 3; k++) at[k] = l->origin[k] - s->plane->normal[k] * away;
    u = DotProduct(at, t->vecs[0]) + t->vecs[0][3] - s->texturemins[0]; v = DotProduct(at, t->vecs[1]) + t->vecs[1][3] - s->texturemins[1];
    for (y = 0; y < h; y++) for (x = 0; x < w; x++) {
      const float du = fabs(u - x * 16), dv = fabs(v - y * 16), far = du > dv ? du + dv / 2 : dv + du / 2;
      if (far < strength - l->minlight) for (c = 0; c < 3; c++) sum[y * w + x][c] += (int)((strength - far) * 256);
    }
  }
  for (y = -1; y <= h; y++) for (x = -1; x <= w; x++) {
    const int *from = sum[(y < 0 ? 0 : y < h ? y : h - 1) * w + (x < 0 ? 0 : x < w ? x : w - 1)];
    uint32_t texel = 0;
    const uint32_t at = p->map + sloppy_texel(0, 0, (uint32_t)(p->x + x), (uint32_t)(p->y + y));
    for (c = 0; c < 3; c++) texel = texel << 8 | (uint32_t)(from[c] > 65535 ? 255 : from[c] >> 8);
    memcpy(card_memory(at), &texel, 4); card_flush(at, 4);
  }
  return p;
}

/* -------------------------------------------------------------- triangles ---- */

typedef struct { double x, y, z, r, g, b, u, v; } corner;       /* on screen; u and v in texels */

/* turned: draw it even if it faces away */
static void put_triangle(const corner *a, const corner *b, const corner *c, const sloppy_look *look, int turned) {
  const corner *t[3];
  sloppy_corner out[3];
  int k;
  const double turn = (b->x - a->x) * (c->y - a->y) - (b->y - a->y) * (c->x - a->x);
  if (turn < 0 && !turned) return;
  t[0] = a; t[1] = turn < 0 ? c : b; t[2] = turn < 0 ? b : c;
  for (k = 0; k < 3; k++) {
    out[k].x = (int16_t)floor(t[k]->x * 16 + .5); out[k].y = (int16_t)floor(t[k]->y * 16 + .5);
    out[k].z = (uint16_t)fmin(65535, fmax(1, floor(t[k]->z + .5)));
    out[k].r = (uint8_t)(fmin(255, t[k]->r) + .5); out[k].g = (uint8_t)(fmin(255, t[k]->g) + .5); out[k].b = (uint8_t)(fmin(255, t[k]->b) + .5);
    out[k].u = (uint16_t)fmin(65535, fmax(0, floor(t[k]->u * 16 + .5))); out[k].v = (uint16_t)fmin(65535, fmax(0, floor(t[k]->v * 16 + .5)));
  }
  if (triangles == CARD_TRIANGLES) return;
  sloppy_put_look((byte *)card_memory(list_at) + 64 * triangles++, 64, out, look);
}
static void put_shape(const corner *c, int n, const sloppy_look *look, int turned) {
  int i;
  for (i = 1; i + 1 < n; i++) put_triangle(&c[0], &c[i], &c[i + 1], look, turned);
}

/* --------------------------------------------------------------- the view ---- */

/* A corner in the world, seen from the player. u and v are texels; l is light, 128 plain. */
typedef struct { double ahead, right, up, u, v, l; } spot;
enum { MOST = 80 };                /* corners of a shape while it's being cut */

static struct {
  double cx, cy, f, scale;         /* the middle of the view, pixels per unit at distance 1, pixels per one of Quake's */
  double tint[3];
  double sides[4][3];              /* the view's edges, as planes through the eyes */
} view;

static void seen(const double p[3], spot *s) {
  const double d[3] = {p[0] - r_origin[0], p[1] - r_origin[1], p[2] - r_origin[2]};
  s->ahead = DotProduct(d, vpn); s->right = DotProduct(d, vright); s->up = DotProduct(d, vup); s->l = 128;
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
      out[m].up = s->up + (e->up - s->up) * t; out[m].l = s->l + (e->l - s->l) * t;
      out[m].u = s->u + (e->u - s->u) * t; out[m].v = s->v + (e->v - s->v) * t; m++;
    }
  }
  memcpy(p, out, (size_t)m * sizeof *p);
  return m;
}
static int cut_to_view(spot *p, int n, double nearest) {
  n = cut(p, n, 1, 0, 0, 0, 0, -nearest);
  n = cut(p, n, view.cx + MARGIN, view.f, 0, 0, 0, 0);
  n = cut(p, n, width - view.cx + MARGIN, -view.f, 0, 0, 0, 0);
  n = cut(p, n, view.cy + MARGIN, 0, -view.f, 0, 0, 0);
  return cut(p, n, height - view.cy + MARGIN, 0, view.f, 0, 0, 0);
}
static void on_screen(const spot *p, corner *c) {
  c->x = view.cx + view.f * p->right / p->ahead; c->y = view.cy - view.f * p->up / p->ahead;
  c->z = NEAREST * 60000 / p->ahead;          /* the weapon goes in front, above 60000, and what's flat above that */
  c->r = p->l * view.tint[0]; c->g = p->l * view.tint[1]; c->b = p->l * view.tint[2]; c->u = p->u; c->v = p->v;
}

/* A flat shape, cut already. The machine counts texels from 0 to 4095. */
static void put_piece(spot *p, int n, sloppy_look look, double repeat_u, double repeat_v, int turned) {
  double u0 = 1e9, u1 = -1e9, v0 = 1e9, v1 = -1e9;
  corner c[MOST];
  int i;
  if (n < 3) return;
  for (i = 0; i < n; i++) { u0 = fmin(u0, p[i].u); u1 = fmax(u1, p[i].u); v0 = fmin(v0, p[i].v); v1 = fmax(v1, p[i].v); }
  u0 = floor(u0 / repeat_u) * repeat_u; v0 = floor(v0 / repeat_v) * repeat_v;
  if (u1 - u0 > 4090 || v1 - v0 > 4090) {
    const int across = u1 - u0 > 4090;
    const double at = across ? u0 + 2048 : v0 + 2048;
    spot half[MOST];
    memcpy(half, p, (size_t)n * sizeof *p);
    put_piece(half, cut(half, n, 0, 0, 0, across, !across, -at), look, repeat_u, repeat_v, turned);
    put_piece(p, cut(p, n, 0, 0, 0, -across, -!across, at), look, repeat_u, repeat_v, turned);
    return;
  }
  for (i = 0; i < n; i++) { on_screen(&p[i], &c[i]); c[i].u -= u0; c[i].v -= v0; }
  look.light_u += (uint32_t)(int)(u0 * 16); look.light_v += (uint32_t)(int)(v0 * 16);
  put_shape(c, n, &look, turned);
}

/* Quake paints clouds as if on the inside of a flattened ball around the player. The
 * shape only says where they show. Small pieces stand in for the curve. */
static void put_sky(spot *p, int n, texture_t *t) {
  const sloppy_look look = {sky_texture(t), 0, 0, 0, 0};
  const double step = 42, moved = skytime * skyspeed;
  double x0 = 1e9, x1 = -1e9, y0 = 1e9, y1 = -1e9, x, y;
  int i;
  n = cut_to_view(p, n, NEAREST);
  if (n < 3) return;
  for (i = 0; i < n; i++) {
    const double across = view.f * p[i].right / p[i].ahead, up = view.f * p[i].up / p[i].ahead;
    x0 = fmin(x0, across); x1 = fmax(x1, across); y0 = fmin(y0, up); y1 = fmax(y1, up);
  }
  for (y = floor(y0 / step) * step; y < y1; y += step) for (x = floor(x0 / step) * step; x < x1; x += step) {
    spot s[MOST];
    corner c[MOST];
    double u0 = 1e9, v0 = 1e9;
    int m = n;
    memcpy(s, p, (size_t)n * sizeof *p);
    m = cut(s, m, -x, view.f, 0, 0, 0, 0); m = cut(s, m, x + step, -view.f, 0, 0, 0, 0);
    m = cut(s, m, -y, 0, view.f, 0, 0, 0); m = cut(s, m, y + step, 0, -view.f, 0, 0, 0);
    if (m < 3) continue;
    for (i = 0; i < m; i++) {
      double d[3], length;
      int k;
      for (k = 0; k < 3; k++) d[k] = s[i].ahead * vpn[k] + s[i].right * vright[k] + s[i].up * vup[k];
      d[2] *= 3; length = sqrt(DotProduct(d, d));
      on_screen(&s[i], &c[i]);
      c[i].u = moved + 6 * 63 * d[0] / length; c[i].v = moved + 6 * 63 * d[1] / length;
      u0 = fmin(u0, c[i].u); v0 = fmin(v0, c[i].v);
    }
    for (i = 0; i < m; i++) { c[i].u -= floor(u0 / 128) * 128; c[i].v -= floor(v0 / 128) * 128; }
    put_shape(c, m, &look, 1);
  }
}

/* A place and direction in the world for something that moves, or 0 for the level itself. */
typedef struct { vec3_t at, forward, right, up; } place;
static void moved(const place *w, const float *p, double out[3]) {
  int k;
  for (k = 0; k < 3; k++) out[k] = w ? w->at[k] + p[0] * w->forward[k] - p[1] * w->right[k] + p[2] * w->up[k] : p[k];
}

/* Which way a flat surface faces, as a number for outlines: 1 to 6 along an axis, 7 to 11 between. */
static uint32_t surface_number(const msurface_t *s) {
  const float *n = s->plane->normal;
  const int back = (s->flags & SURF_PLANEBACK) != 0;
  int k;
  for (k = 0; k < 3; k++) if (fabs(n[k]) > .999) return (uint32_t)(1 + 2 * k + ((n[k] < 0) != back));
  return 7 + ((uint32_t)(int)floor(n[0] * 7.3 + 100) * 5 + (uint32_t)(int)floor(n[1] * 7.3 + 100) * 7 + (uint32_t)(int)floor(n[2] * 7.3 + 100) * 3 + (uint32_t)back) % 5;
}

static void put_surface(model_t *m, msurface_t *s, const place *w) {
  const mtexinfo_t *t = s->texinfo;
  spot p[MOST];
  int i, n = s->numedges < MOST - 8 ? s->numedges : MOST - 8;
  texture_t *texture;
  sloppy_look look = {0, SLOPPY_PERSPECTIVE | SLOPPY_SURFACE(surface_number(s)), 0, 0, 0};
  const patch *light;
  for (i = 0; i < n; i++) {
    const int e = m->surfedges[s->firstedge + i];
    const float *at = m->vertexes[e >= 0 ? m->edges[e].v[0] : m->edges[-e].v[1]].position;
    double world[3];
    moved(w, at, world); seen(world, &p[i]);
    p[i].u = DotProduct(at, t->vecs[0]) + t->vecs[0][3]; p[i].v = DotProduct(at, t->vecs[1]) + t->vecs[1][3];
  }
  if (s->flags & SURF_DRAWSKY) { put_sky(p, n, t->texture); return; }
  n = cut_to_view(p, n, NEAREST);
  if (n < 3) return;
  if (s->flags & SURF_DRAWTURB) { look.how = SLOPPY_PERSPECTIVE | SLOPPY_SURFACE(12); look.texture = water_texture(t->texture); put_piece(p, n, look, 128, 128, 1); return; }
  texture = R_TextureAnimation(t->texture);
  look.texture = picture_texture(texture, 0, (byte *)texture + texture->offsets[0], (int)texture->width, (int)texture->height, 1, 0);
  if ((light = light_for(s))) {
    look.how |= SLOPPY_GLOW;
    look.light = sloppy_light(light->map, 4);
    look.light_u = (uint32_t)(light->x * 256 - s->texturemins[0] * 16); look.light_v = (uint32_t)(light->y * 256 - s->texturemins[1] * 16);
  }
  put_piece(p, n, look, texture->width, texture->height, 1);
}

static int faces_us(const msurface_t *s, const double eye[3]) {
  const double d = DotProduct(eye, s->plane->normal) - s->plane->dist;
  return s->flags & SURF_PLANEBACK ? d < -.01 : d > .01;
}

/* The level, from near to far, so that most of what's hidden is hidden by something
 * already drawn, and never gets a color. */
static void visit(mnode_t *node, const double eye[3]) {
  int i, k;
  if (node->contents == CONTENTS_SOLID || node->visframe != r_visframecount) return;
  for (i = 0; i < 4; i++) {        /* the box's corner that is furthest inside */
    double d = 0;
    for (k = 0; k < 3; k++) d += view.sides[i][k] * (node->minmaxs[view.sides[i][k] > 0 ? 3 + k : k] - eye[k]);
    if (d < 0) return;
  }
  if (node->contents < 0) {
    mleaf_t *leaf = (mleaf_t *)node;
    for (i = 0; i < leaf->nummarksurfaces; i++) leaf->firstmarksurface[i]->visframe = r_framecount;
    if (leaf->efrags) R_StoreEfrags(&leaf->efrags);        /* torches and the like */
    return;
  }
  k = DotProduct(eye, node->plane->normal) < node->plane->dist;
  visit(node->children[k], eye);
  for (i = 0; i < node->numsurfaces; i++) {
    msurface_t *s = &cl.worldmodel->surfaces[node->firstsurface + i];
    if (s->visframe == r_framecount && faces_us(s, eye)) put_surface(cl.worldmodel, s, 0);
  }
  visit(node->children[!k], eye);
}

/* ------------------------------------------------- things and their light ---- */

static void put_brushes(entity_t *e) {                 /* doors, lifts, boxes */
  model_t *m = e->model;
  place w;
  double eye[3], d[3];
  int i;
  VectorCopy(e->origin, w.at);
  AngleVectors(e->angles, w.forward, w.right, w.up);
  for (i = 0; i < 3; i++) d[i] = r_origin[i] - e->origin[i];
  if (DotProduct(d, vpn) > m->radius) return;
  eye[0] = DotProduct(d, w.forward); eye[1] = -DotProduct(d, w.right); eye[2] = DotProduct(d, w.up);
  currententity = e;                                    /* for R_TextureAnimation */
  for (i = 0; i < m->nummodelsurfaces; i++) {
    msurface_t *s = &m->surfaces[m->firstmodelsurface + i];
    if (faces_us(s, eye)) put_surface(m, s, &w);
  }
}

extern float r_avertexnormals[162][3];
static int light_at(entity_t *e, int least, int *shade) {
  int i, light = R_LightPoint(e->origin);
  if (light < least) light = least;
  *shade = light;
  for (i = 0; i < MAX_DLIGHTS; i++) if (cl_dlights[i].die >= cl.time && cl_dlights[i].radius) {
    vec3_t d;
    VectorSubtract(e->origin, cl_dlights[i].origin, d);
    if (cl_dlights[i].radius > Length(d)) light += (int)(cl_dlights[i].radius - Length(d));
  }
  if (light > 128) light = 128;
  if (light + *shade > 192) *shade = 192 - light;
  return light < 5 ? 5 : light;
}

static void put_creature(entity_t *e, int weapon) {    /* everything made of a mesh */
  static spot points[MAXALIASVERTS];
  aliashdr_t *h = Mod_Extradata(e->model);
  const mdl_t *m = (mdl_t *)((byte *)h + h->model);
  const stvert_t *st = (stvert_t *)((byte *)h + h->stverts);
  const mtriangle_t *t = (mtriangle_t *)((byte *)h + h->triangles);
  const maliasskindesc_t *skin = (maliasskindesc_t *)((byte *)h + h->skindesc);
  const trivertx_t *v;
  const double now = cl.time + e->syncbase;
  sloppy_look look = {0, 0, 0, 0, 0};
  vec3_t angles;
  place w;
  float toward[3];
  int i, k, shade, light = light_at(e, weapon ? 24 : 0, &shade), part, frame = e->frame;
  {
    const double d[3] = {e->origin[0] - r_origin[0], e->origin[1] - r_origin[1], e->origin[2] - r_origin[2]};
    for (i = 0; i < 4 && !weapon; i++) if (DotProduct(view.sides[i], d) < -e->model->radius - 32) return;
  }
  if (frame < 0 || frame >= m->numframes) frame = 0;
  if (h->frames[frame].type == ALIAS_SINGLE) v = (trivertx_t *)((byte *)h + h->frames[frame].frame);
  else {
    const maliasgroup_t *g = (maliasgroup_t *)((byte *)h + h->frames[frame].frame);
    const float *times = (float *)((byte *)h + g->intervals);
    const double at = fmod(now, times[g->numframes - 1]);
    for (i = 0; i < g->numframes - 1 && times[i] <= at; i++) {}
    v = (trivertx_t *)((byte *)h + g->frames[i].frame);
  }
  part = e->skinnum < 0 || e->skinnum >= m->numskins ? 0 : e->skinnum;
  skin += part; part *= 64;
  if (skin->type == ALIAS_SKIN_GROUP) {
    const maliasskingroup_t *g = (maliasskingroup_t *)((byte *)h + skin->skin);
    const float *times = (float *)((byte *)h + g->intervals);
    const double at = fmod(now, times[g->numskins - 1]);
    for (i = 0; i < g->numskins - 1 && times[i] <= at; i++) {}
    part += i; skin = &g->skindescs[i];
  }
  look.texture = picture_texture(e->model, part, (byte *)h + skin->skin, m->skinwidth, m->skinheight, 0, 0);
  look.how = SLOPPY_SURFACE(weapon ? 14 : 13) | SLOPPY_GLOW | (weapon ? 0 : SLOPPY_PERSPECTIVE) | (card_sharp ? SLOPPY_FINE : 0);

  angles[ROLL] = e->angles[ROLL]; angles[PITCH] = -e->angles[PITCH]; angles[YAW] = e->angles[YAW];
  AngleVectors(angles, w.forward, w.right, w.up); VectorCopy(e->origin, w.at);
  /* the light comes from one side, always the same */
  toward[0] = -w.forward[0]; toward[1] = w.right[0]; toward[2] = -w.up[0];
  for (i = 0; i < m->numverts; i++) {
    const float *normal = r_avertexnormals[v[i].lightnormalindex];
    const float side = DotProduct(normal, toward);
    float p[3];
    double world[3];
    for (k = 0; k < 3; k++) p[k] = v[i].v[k] * m->scale[k] + m->scale_origin[k];
    moved(&w, p, world); seen(world, &points[i]);
    points[i].l = light - (side < 0 ? shade * side : 0);
    points[i].u = (st[i].s >> 16) + .5; points[i].v = (st[i].t >> 16) + .5;
  }
  for (i = 0; i < m->numtris; i++) {
    spot p[MOST];
    corner c[MOST];
    int n = 3;
    for (k = 0; k < 3; k++) {
      p[k] = points[t[i].vertindex[k]];
      if (!t[i].facesfront && st[t[i].vertindex[k]].onseam) p[k].u += m->skinwidth / 2;
    }
    n = cut_to_view(p, n, weapon ? 1 : NEAREST);
    for (k = 0; k < n; k++) {
      on_screen(&p[k], &c[k]);
      if (weapon) c[k].z = 60500 + 4500 * fmin(1, 4 / p[k].ahead);
    }
    put_shape(c, n, &look, 0);
  }
}

mspriteframe_t *R_GetSpriteframe(msprite_t *sprite);
static void put_sprite(entity_t *e) {                  /* flat pictures: explosions, bubbles */
  const msprite_t *m = e->model->cache.data;
  const mspriteframe_t *f;
  const sloppy_look none = {0, SLOPPY_NO_INK | SLOPPY_SEE_THROUGH | SLOPPY_GLOW, 0, 0, 0};
  sloppy_look look = none;
  vec3_t up, right, forward;
  spot p[MOST];
  int i, k;
  if (card_sharp) look.how |= SLOPPY_FINE;
  currententity = e;
  f = R_GetSpriteframe((msprite_t *)m);
  VectorCopy(vup, up); VectorCopy(vright, right);
  if (m->type == SPR_ORIENTED) AngleVectors(e->angles, forward, right, up);
  else if (m->type == SPR_FACING_UPRIGHT || m->type == SPR_VP_PARALLEL_UPRIGHT) {
    up[0] = up[1] = 0; up[2] = 1;
    right[0] = vpn[1]; right[1] = -vpn[0]; right[2] = 0; VectorNormalize(right);
  } else if (m->type == SPR_VP_PARALLEL_ORIENTED) {
    const float s = sin(e->angles[ROLL] * PI / 180), c = cos(e->angles[ROLL] * PI / 180);
    for (i = 0; i < 3; i++) { right[i] = vright[i] * c + vup[i] * s; up[i] = vright[i] * -s + vup[i] * c; }
  }
  look.texture = picture_texture(f, 0, f->pixels, f->width, f->height, 0, 1);
  for (i = 0; i < 4; i++) {
    const int east = i == 1 || i == 2, low = i >= 2;
    double at[3];
    for (k = 0; k < 3; k++) at[k] = e->origin[k] + right[k] * (east ? f->right : f->left) + up[k] * (low ? f->down : f->up);
    seen(at, &p[i]); p[i].u = east ? f->width : 0; p[i].v = low ? f->height : 0;
  }
  put_piece(p, cut_to_view(p, 4, NEAREST), look, 1024, 1024, 1);
}

/* ---------------------------------------------------------- sparks and smoke ---- */

extern particle_t *active_particles;
static struct { vec3_t at; int color; } sparks[8192];
static int spark_count;
static uint32_t white;
static void find_sparks(void) {                        /* before Quake moves them on */
  particle_t *p;
  spark_count = 0;
  for (p = active_particles; p && spark_count < 8192; p = p->next) if (p->die >= cl.time) {
    VectorCopy(p->org, sparks[spark_count].at); sparks[spark_count++].color = (int)p->color & 255;
  }
}
static void put_sparks(void) {
  const sloppy_look look = {white, SLOPPY_NO_INK, 0, 0, 0};
  int i, k;
  for (i = 0; i < spark_count; i++) {
    const double at[3] = {sparks[i].at[0], sparks[i].at[1], sparks[i].at[2]};
    double size;
    spot s;
    corner c[4], middle;
    seen(at, &s);
    if (s.ahead < 8 || fabs(s.right) * view.f > s.ahead * width || fabs(s.up) * view.f > s.ahead * height) continue;
    s.u = s.v = 2; on_screen(&s, &middle);
    size = fmin(4, fmax(1, 256 / s.ahead)) * view.scale / 2;
    middle.r = palette[3 * sparks[i].color]; middle.g = palette[3 * sparks[i].color + 1]; middle.b = palette[3 * sparks[i].color + 2];
    for (k = 0; k < 4; k++) { c[k] = middle; c[k].x += k == 1 || k == 2 ? size : -size; c[k].y += k >= 2 ? size : -size; }
    put_shape(c, 4, &look, 1);
  }
}

/* ------------------------------------------------------------ the whole view ---- */

static void new_level(void) {
  static char name[MAX_QPATH];
  static msurface_t *surfaces;
  const uint32_t plain = 0xff808080u;
  int i;
  if (surfaces == cl.worldmodel->surfaces && !strcmp(name, cl.worldmodel->name)) return;
  surfaces = cl.worldmodel->surfaces; strcpy(name, cl.worldmodel->name);
  textures_free = textures_at; map_count = 0; find_colors();
  memset(table, 0, sizeof table);
  if (!patches) patches = malloc(sizeof(patch) << PATCH_LOG);
  memset(patches, 0, sizeof(patch) << PATCH_LOG);
  white = room_for(sloppy_texture_bytes(8));
  for (i = 0; i < 16; i++) memcpy((byte *)card_memory(white) + 4 * i, &plain, 4);
  card_flush(white, 64); white = sloppy_texture(white, 8);
}

/* Takes the place of the function of this name in r_main.c, which is renamed when that
 * file is compiled. */
void R_NotThisOne(void);
extern vrect_t scr_vrect;
extern cvar_t r_drawviewmodel;
void R_RenderView(void) {
  const vrect_t r = scr_vrect;
  double eye[3];
  int i, k, x, y;
  new_level();
  find_sparks();
  R_NotThisOne();
  for (y = 0; y < 240; y++) for (x = 0; x < 320; x++) {
    const byte *c = &palette[3 * vid.buffer[y * (int)vid.rowbytes + x]];
    const int inside = x >= r.x && x < r.x + r.width && y >= r.y && y < r.y + r.height;
    card_original[y * 320 + x] = inside ? (uint32_t)c[0] << 16 | (uint32_t)c[1] << 8 | c[2] : 0xffffffffu;
  }
  for (y = r.y; y < r.y + r.height; y++) memset(vid.buffer + y * (int)vid.rowbytes + r.x, SEE_THROUGH, (size_t)r.width);

  /* the same proportions as Quake's, with more to see at the sides and behind the status bar */
  view.scale = height / 240.;
  view.f = r.width / 2. / tan(r_refdef.fov_x * PI / 360) * view.scale;
  view.cx = width / 2.; view.cy = (r.y + r.height / 2.) * view.scale;
  for (i = 0; i < 3; i++) {
    view.sides[0][i] = vpn[i] * view.cx + vright[i] * view.f; view.sides[1][i] = vpn[i] * (width - view.cx) - vright[i] * view.f;
    view.sides[2][i] = vpn[i] * view.cy - vup[i] * view.f;    view.sides[3][i] = vpn[i] * (height - view.cy) + vup[i] * view.f;
    eye[i] = r_origin[i];
  }
  for (i = 0; i < 4; i++) {
    const double length = sqrt(DotProduct(view.sides[i], view.sides[i]));
    for (k = 0; k < 3; k++) view.sides[i][k] /= length;
  }
  /* when Quake tints its palette, a gray in the middle shows how */
  for (i = 0; i < 3; i++) view.tint[i] = fmin(1.9, (double)palette[3 * 5 + i] / host_basepal[3 * 5 + i]);

  triangles = 0; in_level = 1;
  if (r_drawviewmodel.value && !(cl.items & IT_INVISIBILITY) && cl.stats[STAT_HEALTH] > 0 && cl.viewent.model && !chase_active.value) put_creature(&cl.viewent, 1);
  currententity = &cl_entities[0];
  visit(cl.worldmodel->nodes, eye);
  for (i = 0; i < cl_numvisedicts; i++) {
    entity_t *e = cl_visedicts[i];
    if (e == &cl_entities[cl.viewentity] && !chase_active.value) continue;
    if (e->model->type == mod_brush) put_brushes(e);
    else if (e->model->type == mod_alias) put_creature(e, 0);
    else put_sprite(e);
  }
  put_sparks();
}

/* What Quake painted itself: everything outside a level, or else the status bar and
 * whatever is written across the view. */
int card_list(void) {
  static uint32_t overlay;
  static uint32_t overlay_at;
  sloppy_look look = {0, SLOPPY_NO_INK | SLOPPY_SEE_THROUGH | SLOPPY_FINE, 0, 0, 0};
  const double scale = height / 240., left = (width - 320 * scale) / 2;
  int first = 240, last = 0, x, y, i, n;
  byte *memory;
  if (!overlay_at) {               /* for good: at the start, where no level will take it back */
    overlay_at = room_for(sloppy_texture_bytes(1)); textures_at = textures_free; overlay = sloppy_texture(overlay_at, 1);
  }
  memory = card_memory(overlay_at);
  for (y = 0; y < 240; y++) for (x = 0; x < 320; x++) {
    const int c = vid.buffer[y * (int)vid.rowbytes + x];
    const uint32_t t = in_level && c == SEE_THROUGH ? 0 : 0xff000000u | (uint32_t)palette[3 * c] << 16 | (uint32_t)palette[3 * c + 1] << 8 | palette[3 * c + 2];
    memcpy(memory + sloppy_texel(1, 0, (uint32_t)x, (uint32_t)y), &t, 4);
    if (t) { if (y < first) first = y; last = y + 1; }
  }
  card_flush(overlay_at, 512 * 512 * 4);
  if (!in_level) triangles = 0;
  look.texture = overlay;
  if (first < last) {
    corner c[4];
    for (i = 0; i < 4; i++) {
      const int right = i == 1 || i == 2, low = i >= 2;
      c[i].x = left + (right ? 320 * scale : 0); c[i].y = (low ? last : first) * scale; c[i].z = 65535;
      c[i].r = c[i].g = c[i].b = 128; c[i].u = right ? 320 : 0; c[i].v = low ? last : first;
    }
    put_shape(c, 4, &look, 1);
  }
  in_level = 0;
  n = triangles;
  card_flush(list_at, (uint32_t)n * 64);
  return n;
}
