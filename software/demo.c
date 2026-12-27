#include "demo.h"

const demo_setting demo_settings[DEMO_SETTINGS] = {
  {"exact",                   0,  0,                                              0xfc5ea634, 52.9},
  {"fewer triangles, 4 px",  64,  SLOPPY_FEWER_TRIANGLES,                         0xc1575bb4, 47.3},
  {"coarser colors, 4 px",   64,  SLOPPY_COARSER_COLORS,                          0xe46abadd, 27.7},
  {"both, 4 px",             64,  SLOPPY_FEWER_TRIANGLES | SLOPPY_COARSER_COLORS, 0x8c33f67f, 22.6},
};

/* Waits for the status bits in mask to become want, but not forever: a machine
 * that gets no answer from memory never finishes. */
static int wait_status(sloppy_t m, uint32_t mask, uint32_t want) {
  const uint64_t start = demo_ns();
  while ((sloppy_status(m) & mask) != want) if (demo_ns() - start > 1000000000u) return 0;
  return 1;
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
  /* 64 rocks of 1700 triangles at most, then 6 MB of scratch */
  end = d->lists + 7 * million;
  if (end + 6 * million - base > bytes) return "not enough memory set aside";
  d->rocks = rocks_make((int)(size & 0xffff), d->rock, d->lists, record, &end);
  demo_flush(d->lists, end - d->lists);
  sloppy_sort_room(m, d->sorting);
  if (textured) {
    rocks_textures((uint8_t *)demo_memory(d->textures), demo_memory(d->lists + 7 * million));
    demo_flush(d->textures, 32 * million);
    sloppy_textures(m, d->textures, 4);
  }
  d->compare = textured && size == (1008u | 672u << 16) && (build >> 4 & 15) == 2;
  return 0;
}

const char *demo_draw(demo *d, int setting, demo_result *r) {
  const demo_setting *s = &demo_settings[setting];
  sloppy_t m = d->m;
  const uint32_t picture = d->pictures[d->back];
  uint32_t at[DEMO_ROCKS], count[DEMO_ROCKS], status, size = SLOPPY_READ(m, SLOPPY_SIZE), stride = sloppy_picture_stride(m), sum = 2166136261u, x, y;
  uint64_t start; int i;
  if (!wait_status(m, SLOPPY_READY, SLOPPY_READY)) return "the machine is stuck in the last frame";
  sloppy_settings(m, s->budget, s->switches, 1);
  sloppy_picture(m, picture);
  SLOPPY_WRITE(m, SLOPPY_STATUS, SLOPPY_REFUSED | SLOPPY_MEMORY_ERROR);
  /* nothing of the last frame here may be written over the machine's work later */
  demo_refresh(picture, d->picture_bytes);
  for (i = 0; i < d->rocks; i++) {
    const demo_rock *o = &d->rock[i];
    const uint32_t level = sloppy_level(m, o->errors, o->scale, o->distance);
    at[i] = o->address[level]; count[i] = o->count[level];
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
