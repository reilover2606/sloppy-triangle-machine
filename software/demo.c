#include "demo.h"
#include "demo_recipes.h"

const demo_setting demo_settings[DEMO_SETTINGS] = {
  {"exact",                   0,  0,                                              0x8706168d, 22.4},
  {"fewer triangles, 4 px",  64,  SLOPPY_FEWER_TRIANGLES,                         0xf51b1985, 21.8},
  {"coarser colors, 4 px",   64,  SLOPPY_COARSER_COLORS,                          0x748bdcdd,  5.9},
  {"both, 4 px",             64,  SLOPPY_FEWER_TRIANGLES | SLOPPY_COARSER_COLORS, 0xf1b3f07f,  5.4},
  {"style: dither",          16,  SLOPPY_FEWER_TRIANGLES | SLOPPY_COARSER_COLORS, 0xaa110560,  9.7},
  {"style: hatch",           16,  SLOPPY_FEWER_TRIANGLES | SLOPPY_COARSER_COLORS, 0x9de58366,  8.7},
  {"style: halftone",        16,  SLOPPY_FEWER_TRIANGLES | SLOPPY_COARSER_COLORS, 0x2548a0be,  9.1},
  {"style: watercolor",      16,  SLOPPY_FEWER_TRIANGLES | SLOPPY_COARSER_COLORS, 0x4f04871c, 11.5},
};

/* Waits for the status bits in mask to become want, but not forever: a machine
 * that gets no answer from memory never finishes. */
static int wait_status(sloppy_t m, uint32_t mask, uint32_t want) {
  const uint64_t start = demo_ns();
  while ((sloppy_status(m) & mask) != want) if (demo_ns() - start > 1000000000u) return 0;
  return 1;
}

/* The rocks' triangles again, but each with a recipe for its color, and what those recipes need: 15 MB from d->lists on, with the
 * first lists in the first 7. A rock's four textures become four materials. All its corners bring along is light, which is in their
 * colors already, so triangles with the same material can share their extras. */
static void demo_styles(demo *d, uint32_t end) {
  const uint32_t million = 1u << 20, pattern = d->lists + 14 * million;
  uint32_t at = pattern + (uint32_t)sloppy_texture_bytes(2), i, l, t;
  d->styled = d->lists + 7 * million;
  memcpy(demo_memory(d->styled), demo_memory(d->lists), end - d->lists);
  rocks_pattern((uint8_t *)demo_memory(pattern));
  for (i = 0; i < DEMO_STYLES; i++) {
    d->programs[i] = at;
    memcpy(demo_memory(at), demo_recipes[i].words, demo_recipes[i].bytes);
    at += demo_recipes[i].bytes;
  }
  d->materials = at;                                   /* four of them, then the extras of each */
  memset(demo_memory(at), 0, 4 * (192 + 64));
  for (t = 0; t < 4; t++) {
    uint32_t *material = (uint32_t *)demo_memory(at + 192 * t), *extras = (uint32_t *)demo_memory(at + 4 * 192 + 64 * t);
    material[1] = sloppy_texture(d->textures + (t << 23), 0);
    material[3] = sloppy_texture(pattern, 2);
    material[8 + 12] = 4096;                           /* how much light, in 1/4096 */
    material[8 + 16] = 4600; material[8 + 17] = 2600; material[8 + 18] = 3900;      /* the rock's red, green and blue: textures are gray */
    extras[15] = at + 192 * t;
  }
  for (i = 0; i < (uint32_t)d->rocks; i++) for (l = 0; l < 4; l++) for (t = 0; t < d->rock[i].count[l]; t++) {
    uint8_t *triangle = (uint8_t *)demo_memory(d->styled + (d->rock[i].address[l] - d->lists) + 64 * t);
    const uint32_t texture = sloppy_texture(d->textures + ((i & 3) << 23), 0), light = (at + 4 * 192 + 64 * (i & 3)) | 15;
    memcpy(triangle + 44, &texture, 4);
    memcpy(triangle + 52, &light, 4);
  }
  demo_flush(d->styled, at + 4 * (192 + 64) - d->styled);
}

const char *demo_prepare(demo *d, sloppy_t m, uint32_t base, uint32_t bytes) {
  const uint32_t million = 1u << 20, record = sloppy_triangle_bytes(m), textured = SLOPPY_READ(m, SLOPPY_BUILD) & 1;
  const uint32_t size = SLOPPY_READ(m, SLOPPY_SIZE), build = SLOPPY_READ(m, SLOPPY_BUILD);
  uint32_t end;
  if (!sloppy_found(m)) return "the machine doesn't answer";
  d->m = m; d->back = 0;
  d->picture_bytes = sloppy_picture_bytes(m);
  d->pictures[0] = base;
  d->pictures[1] = d->pictures[0] + (d->picture_bytes + million - 1) / million * million;
  d->sorting = 2 * d->pictures[1] - base;
  d->textures = d->sorting + sloppy_sort_bytes(m);
  d->lists = d->textures + (textured ? 32 * million : 0);
  /* 64 rocks of 1700 triangles at most, then 6 MB of scratch, where the styles' 8 MB go later */
  end = d->lists + 7 * million;
  d->settings = textured && sloppy_has_recipes(m) ? DEMO_SETTINGS : DEMO_PLAIN;
  if (end + 8 * million - base > bytes) return "not enough memory set aside";
  d->rocks = rocks_make((int)(size & 0xffff), d->rock, d->lists, record, &end);
  demo_flush(d->lists, end - d->lists);
  sloppy_sort_room(m, d->sorting);
  if (textured) {
    rocks_textures((uint8_t *)demo_memory(d->textures), demo_memory(d->lists + 7 * million));
    demo_flush(d->textures, 32 * million);
    sloppy_textures(m, d->textures, 4);
  }
  if (d->settings > DEMO_PLAIN) demo_styles(d, end);
  d->compare = textured && size == (1008u | 672u << 16) && (build >> 4 & 15) == 2;
  return 0;
}

/* Another program for the same materials. The machine has to forget the last one. */
static void demo_style_on(demo *d, int setting) {
  uint32_t t;
  if (setting < DEMO_PLAIN) return;
  for (t = 0; t < 4; t++) memcpy(demo_memory(d->materials + 192 * t), &d->programs[setting - DEMO_PLAIN], 4);
  demo_flush(d->materials, 4 * 192);
  sloppy_textures(d->m, d->textures, 4);
}

const char *demo_draw(demo *d, int setting, demo_result *r) {
  const demo_setting *s = &demo_settings[setting];
  sloppy_t m = d->m;
  const uint32_t picture = d->pictures[d->back];
  uint32_t at[DEMO_ROCKS], count[DEMO_ROCKS], status, size = SLOPPY_READ(m, SLOPPY_SIZE), stride = sloppy_picture_stride(m), sum = 2166136261u, x, y;
  uint64_t start; int i;
  if (setting >= d->settings) return "this machine can't do that setting";
  if (!wait_status(m, SLOPPY_READY, SLOPPY_READY)) return "the machine is stuck in the last frame";
  demo_style_on(d, setting);
  sloppy_settings(m, s->budget, s->switches, 1);
  sloppy_picture(m, picture);
  SLOPPY_WRITE(m, SLOPPY_STATUS, SLOPPY_REFUSED | SLOPPY_MEMORY_ERROR);
  /* nothing of the last frame here may be written over the machine's work later */
  demo_refresh(picture, d->picture_bytes);
  for (i = 0; i < d->rocks; i++) {
    const demo_rock *o = &d->rock[i];
    const uint32_t level = sloppy_level(m, o->errors, o->scale, o->distance);
    at[i] = o->address[level] + (setting >= DEMO_PLAIN ? d->styled - d->lists : 0); count[i] = o->count[level];
  }
  start = demo_ns();
  for (i = 0; i < d->rocks; i++) {
    if (!wait_status(m, SLOPPY_QUEUE_FULL, 0)) return "the machine stopped taking triangles; memory may not be answering";
    sloppy_draw(m, at[i], count[i]);
  }
  sloppy_end(m);
  if (!wait_status(m, SLOPPY_DONE, SLOPPY_DONE)) return "the frame never finished; memory may not be answering";
  r->ns = demo_ns() - start;
  status = sloppy_status(m);
  if (status & SLOPPY_MEMORY_ERROR) return "memory reported an error";
  if (status & SLOPPY_NO_ROOM) return "sorting ran out of room";
  if (status & SLOPPY_REFUSED) return "the machine refused a command";
  r->triangles = sloppy_count(m, SLOPPY_TRIANGLES);
  r->clocks = sloppy_count(m, SLOPPY_CLOCKS);
  demo_refresh(picture, d->picture_bytes);
  for (y = 0; y < size >> 16; y++) {
    const uint32_t *row = (const uint32_t *)demo_memory(picture + y * stride);
    for (x = 0; x < (size & 0xffff); x++) sum = (sum ^ row[x]) * 16777619u;
  }
  r->checksum = sum;
  sloppy_show(m, picture);
  start = demo_ns();
  while (!sloppy_showing(m, picture)) if (demo_ns() - start > 1000000000u) return "the screen side is stuck";
  d->back ^= 1;
  return 0;
}
