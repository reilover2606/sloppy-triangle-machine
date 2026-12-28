/* Draws the field of rocks with the sloppy triangle machine and times it. The
 * same code runs on a board (software/kv260) and in simulation (make demo), so
 * the checksums of the pictures can be compared. No operating system needed. */
#ifndef DEMO_H
#define DEMO_H
#include "sloppy.h"

/* What the program around it has to provide. Addresses are the machine's. */
void *demo_memory(uint32_t address);                   /* where the processor finds that address */
void demo_flush(uint32_t address, uint32_t bytes);     /* make sure memory has what the processor wrote */
void demo_refresh(uint32_t address, uint32_t bytes);   /* forget old copies, before reading what the machine wrote */
uint64_t demo_ns(void);                                /* time, in billionths of a second */

enum { DEMO_ROCKS = 64, DEMO_PLAIN = 4, DEMO_STYLES = 4, DEMO_SETTINGS = DEMO_PLAIN + DEMO_STYLES };
typedef struct {
  uint16_t errors[3], scale; uint32_t distance;        /* for sloppy_level */
  uint32_t address[4], count[4];                       /* its four versions, simplest first */
} demo_rock;
typedef struct {
  sloppy_t m;
  uint32_t pictures[2], picture_bytes, sorting, textures, lists;
  uint32_t styled, materials, programs[DEMO_STYLES];   /* the lists again, for recipes, and what those need */
  int settings;                                        /* how many this machine can do: styles need recipes */
  int back, rocks, compare;                            /* compare: the checksums below are for this machine */
  demo_rock rock[DEMO_ROCKS];
} demo;
typedef struct { uint32_t triangles, clocks, checksum; uint64_t ns; } demo_result;
typedef struct {
  const char *name; uint32_t budget, switches;
  uint32_t checksum;                                   /* of the simulated picture */
  double ms;                                           /* simulated, at 150 MHz, with eight cooks */
} demo_setting;
extern const demo_setting demo_settings[DEMO_SETTINGS];
#define DEMO_SKY 0xf6bd3bu

/* The first DEMO_PLAIN settings work on any machine. The others are styles from engine/recipes.h. */

/* All of these return 0, or say what went wrong. */
const char *demo_prepare(demo *d, sloppy_t m, uint32_t base, uint32_t bytes);   /* base: a multiple of 1 MB */
const char *demo_draw(demo *d, int setting, demo_result *r);                    /* draws and shows one frame */

/* rocks.c */
int rocks_make(int width, demo_rock *rock, uint32_t address, uint32_t record, uint32_t *end);
void rocks_pattern(uint8_t *to);                       /* for styles, sloppy_texture_bytes(2) */
void rocks_textures(uint8_t *to, void *scratch);       /* 32 MB, with 6 MB of scratch */
#endif
