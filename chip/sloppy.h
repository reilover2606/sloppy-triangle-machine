/* Driver for the sloppy triangle machine (rtl/sloppy_system.v). Plain C, no
 * libraries. The test bench runs these same functions against the circuit.
 *
 * One frame:
 *
 *   sloppy_settings(m, 64, SLOPPY_FEWER_TRIANGLES | SLOPPY_COARSER_COLORS, 1);
 *   sloppy_picture(m, back_buffer);
 *   for each object: sloppy_draw(m, address, count);
 *   sloppy_end(m);
 *   while (!sloppy_done(m)) ;         or wait for the interrupt
 *   sloppy_show(m, back_buffer);
 *   while (!sloppy_showing(m, back_buffer)) ;     the other buffer is free now
 *
 * Every address is one the machine sees: physical, below 4 GB. Memory the
 * processor writes for the machine must be uncached, or flushed first, and the
 * same goes the other way for reading a picture.
 */
#ifndef SLOPPY_H
#define SLOPPY_H
#include <stdint.h>
#include <string.h>

typedef volatile uint32_t *sloppy_t;      /* where the registers are */
#ifndef SLOPPY_READ
#define SLOPPY_READ(m, r)     ((m)[(r) / 4])
#define SLOPPY_WRITE(m, r, v) ((m)[(r) / 4] = (v))
#endif

enum {
  SLOPPY_ID = 0x00,            /* reads 0x534c5031 */
  SLOPPY_SIZE = 0x04,          /* picture: width, height << 16 */
  SLOPPY_BUILD = 0x08,         /* textures | recipes << 1 | layers << 4 | sort chunks << 8 */
  SLOPPY_STATUS = 0x0c,        /* the bits below; writing ones clears those marked * */
  SLOPPY_IRQ = 0x10,           /* which status bits raise the interrupt */
  SLOPPY_SET = 0x14,           /* budget (1/16 pixel) | switches | clocks per color << 16 */
  SLOPPY_SORT = 0x18,          /* room for sorting, see sloppy_sort_bytes */
  SLOPPY_PICTURE = 0x1c,       /* where to draw, see sloppy_picture_bytes */
  SLOPPY_TEXTURES = 0x20,      /* see rtl/texture_unit.v for the format */
  SLOPPY_TEXTURE_COUNT = 0x24, /* 0, 1, 2 for 1, 2, 4 */
  SLOPPY_RESET = 0x28,         /* any write, between frames: empties the texture cache */
  SLOPPY_STYLE = 0x2c,         /* see sloppy_style */
  SLOPPY_DRAW_ADDRESS = 0x30,
  SLOPPY_DRAW_COUNT = 0x34,    /* writing this queues the draw */
  SLOPPY_END = 0x38,           /* any write ends the frame */
  SLOPPY_ERRORS01 = 0x40,      /* error of version 0 | version 1 << 16 */
  SLOPPY_ERROR2 = 0x44,        /* error of version 2 | focal scale << 16 */
  SLOPPY_DISTANCE = 0x48,
  SLOPPY_LEVEL = 0x4c,
  SLOPPY_SCREEN = 0x50,        /* picture to show, from the next screen frame on */
  SLOPPY_SCREEN_ON = 0x54,
  SLOPPY_BACKGROUND = 0x58,    /* 0xrrggbb */
  SLOPPY_SHOWN = 0x5c,         /* picture being shown */
  SLOPPY_MISSED = 0x60,        /* screen frames that memory was too slow for */
  SLOPPY_FAR01 = 0x64,         /* see sloppy_distance */
  SLOPPY_FAR2 = 0x68,
  SLOPPY_INK = 0x6c,           /* see sloppy_ink */
  SLOPPY_INK_DEPTH = 0x70,
  SLOPPY_PAPER = 0x74,         /* see sloppy_paper */
  SLOPPY_WOBBLE = 0x78,        /* see sloppy_wobble */
  SLOPPY_SUN = 0xb0,           /* the shadow map | shift << 5 | softness << 2 | drawing a map << 1 | shadows on: see sloppy_shadows */
  SLOPPY_SUN_SLACK = 0xb4,
  SLOPPY_TONE = 0xb8,          /* see sloppy_colors */
  SLOPPY_SUN_PLACE = 0xc0,     /* 12 words, in the order of sloppy_sun */
  SLOPPY_COUNTS = 0x80         /* 11 words, in the order of the names below */
};
enum { SLOPPY_TRIANGLES, SLOPPY_COPIES, SLOPPY_TILES, SLOPPY_TESTS, SLOPPY_COLORS, SLOPPY_SOLID, SLOPPY_LAYERS,
       SLOPPY_MERGED, SLOPPY_TEXTURE_READS, SLOPPY_SORT_CLOCKS, SLOPPY_CLOCKS };
enum {                         /* status bits */
  SLOPPY_READY = 1,            /* a frame can be sent */
  SLOPPY_DONE = 2,             /* * a frame is finished */
  SLOPPY_NO_ROOM = 4,          /* it is missing triangles: sorting ran out of room */
  SLOPPY_SCREEN_FRAME = 8,     /* * the screen finished a frame */
  SLOPPY_REFUSED = 16,         /* * a write came at the wrong time and was ignored */
  SLOPPY_QUEUE_FULL = 32,      /* no room for another draw just now */
  SLOPPY_MEMORY_ERROR = 64     /* * memory reported an error, most likely a wrong address */
};
enum { SLOPPY_FEWER_TRIANGLES = 1 << 8, SLOPPY_COARSER_COLORS = 1 << 9, SLOPPY_SOFT_EDGES = 1 << 10,
       SLOPPY_COARSER_LIGHT = 1 << 11 };

static inline int sloppy_found(sloppy_t m) { return SLOPPY_READ(m, SLOPPY_ID) == 0x534c5031u; }
static inline uint32_t sloppy_status(sloppy_t m) { return SLOPPY_READ(m, SLOPPY_STATUS); }

/* how much memory to set aside, and the size of one triangle in it */
/* can a triangle's color be a program? See engine/recipe.h */
static inline int sloppy_has_recipes(sloppy_t m) { return SLOPPY_READ(m, SLOPPY_BUILD) >> 1 & 1; }
static inline uint32_t sloppy_triangle_bytes(sloppy_t m) { return SLOPPY_READ(m, SLOPPY_BUILD) & 1 ? 64 : 32; }
static inline uint32_t sloppy_sort_bytes(sloppy_t m) {
  return (SLOPPY_READ(m, SLOPPY_BUILD) >> 8 & 0xfffff) * 64;
}
static inline uint32_t sloppy_picture_stride(sloppy_t m) {      /* bytes from one row to the next */
  return ((SLOPPY_READ(m, SLOPPY_SIZE) & 0xffff) + 63) / 64 * 256;
}
static inline uint32_t sloppy_picture_bytes(sloppy_t m) {
  return ((SLOPPY_READ(m, SLOPPY_SIZE) >> 16) + 63) / 64 * 64 * sloppy_picture_stride(m);
}

/* A corner: x and y in 1/16 pixel, y down; depth 1 to 65535, nearer is larger;
 * u and v in 1/16 texel. Corners must turn clockwise on screen to be drawn. */
typedef struct { int16_t x, y; uint16_t z; uint8_t r, g, b; uint16_t u, v; } sloppy_corner;

/* How a triangle is textured, if not just by the frame's textures. */
typedef struct {
  uint32_t texture;            /* 0, or from sloppy_texture or sloppy_squeezed */
  uint32_t how;                /* the bits below */
  uint32_t light;              /* 0, or from sloppy_light */
  uint32_t light_u, light_v;   /* where the light map has u = 0, v = 0, in 1/256 of its texels */
} sloppy_look;
enum {
  SLOPPY_PERSPECTIVE = 1,      /* correct for distance: needed unless the triangle is small or faces the viewer */
  SLOPPY_SEE_THROUGH = 2,      /* nothing is drawn where the texture's fourth byte is below 128 */
  SLOPPY_FINE = 4,             /* a color for every pixel, even with SLOPPY_COARSER_COLORS */
  SLOPPY_GLOW = 8              /* where the fourth byte is even, the texture is drawn as it is: no color, no light */
};
/* Add this to how: a number from 0 to 14 for the surface. Outlines go where it changes. Around
 * SLOPPY_NO_INK there are none. */
#define SLOPPY_SURFACE(number) ((uint32_t)(number) << 4)
#define SLOPPY_NO_INK SLOPPY_SURFACE(15)
/* Add this to how for glass: how much of what's behind it is hidden, from 1 to 255 in 256.
 * Draw it in any order. A pixel keeps two panes in front of what's solid; with more, the
 * two that are closest together count as one. Glass has no outlines, and its edges are hard. */
#define SLOPPY_GLASS(opacity) ((uint32_t)(opacity) << 8)
/* The same, but where such triangles overlap, only the one that hides the most counts. For shadows:
 * flatten a thing onto the ground, make it black, and move it just a little closer. */
#define SLOPPY_SHADOW(opacity) (SLOPPY_GLASS(opacity) | 1u << 16)
/* Two more kinds of glass. This one adds its light to what's behind it and hides nothing: fire, sparks, glows. strength is from 1 to 255, all of it.
 * It doesn't matter in which order such triangles come, nor how many a pixel has. */
#define SLOPPY_ADD(strength) (SLOPPY_GLASS(strength) | 1u << 17)
/* And with this one each pixel's recipe says it: out.xyz is what's added, and out.w how much of what's behind it is hidden, 0 to 1. For smoke
 * that is thicker in the middle, out.xyz has to be multiplied by out.w already. strength is times both.
 * A pixel's color has to be finished before it can be blended, so this is slower than the others. */
#define SLOPPY_MIX(strength) (SLOPPY_GLASS(strength) | 1u << 18)
/* Add this to how, for shadows from a map: how much of each corner's light comes from the sun, from 0 to 31 in 32.
 * It's what sloppy_shadows takes away. 0 where the sun doesn't shine anyway, such as on the far side. */
#define SLOPPY_SUNLIT(a, b, c) ((uint32_t)(a) << 17 | (uint32_t)(b) << 22 | (uint32_t)(c) << 27)

/* A square texture, 1024 >> smaller texels wide, is stored with its smaller versions
 * after it, down to 4x4. The texel at x, y of version level (0 is the full one) is
 * sloppy_texel bytes from the start: blue, green, red, and 255 or 0 for see-through. */
static inline uint32_t sloppy_level_start(uint32_t smaller, uint32_t level) {
  const uint32_t whole = 1u << (2 * (10 - smaller));               /* texels: this, a quarter of it, ... */
  return (whole - (whole >> (2 * level))) / 3 * 16;
}
static inline uint32_t sloppy_texture_bytes(uint32_t smaller) { return sloppy_level_start(smaller, 9 - smaller); }
static inline uint32_t sloppy_texel(uint32_t smaller, uint32_t level, uint32_t x, uint32_t y) {
  uint32_t block = 0, b;
  for (b = 0; b < 8; b++) block |= (x >> (b + 2) & 1) << (2 * b) | (y >> (b + 2) & 1) << (2 * b + 1);
  return sloppy_level_start(smaller, level) + block * 64 + ((y & 3) * 4 + (x & 3)) * 4;
}
/* What to put in sloppy_look for a texture at that address, a multiple of 64. */
static inline uint32_t sloppy_texture(uint32_t address, uint32_t smaller) {
  return (address - sloppy_level_start(0, smaller)) | smaller;
}

/* A squeezed texture takes an eighth of that, and is read that much faster. Each 4x4 texels are one block of 8 bytes, in the
 * format called BC1 or DXT1: two colors with 5, 6 and 5 bits, and 2 bits for each texel. With SLOPPY_SEE_THROUGH its holes are
 * holes. With SLOPPY_GLOW, see chip/squeeze.h. The size can be 1024 to 8 texels
 * wide. The block with the texel at x, y is sloppy_squeezed_block bytes from the start. Bumps can be squeezed too. */
static inline uint32_t sloppy_squeezed_bytes(uint32_t smaller) { return (sloppy_texture_bytes(smaller) / 8 + 63) & ~63u; }
static inline uint32_t sloppy_squeezed_block(uint32_t smaller, uint32_t level, uint32_t x, uint32_t y) { return sloppy_texel(smaller, level, x & ~3u, y & ~3u) / 8; }
static inline uint32_t sloppy_squeezed(uint32_t address, uint32_t smaller) {
  return (address - sloppy_level_start(0, smaller) / 8) | smaller | 16u;
}

/* Light kept apart from the texture: what's drawn is multiplied by it, and 128 leaves
 * it as it is. A light map is stored like the largest version of a 1024x1024 texture,
 * so many surfaces can share one. One of its texels covers 1 << spacing_log of the
 * triangle's own, both ways, and the machine blends smoothly between them. */
static inline uint32_t sloppy_light(uint32_t address, uint32_t spacing_log) { return address | spacing_log; }

/* Shine: what a shiny thing reflects, drawn over it. It takes the place of the light map in
 * sloppy_look. address has a picture of what's around, stored like a texture 1024 >> smaller texels wide. For
 * metal the color is multiplied by it, and 128 leaves it as it is. For anything else it's added
 * on top, so it's black where there's nothing to see. light_u and light_v say where on it the corners are. */
static inline uint32_t sloppy_shine(uint32_t address, uint32_t smaller, int metal) { return address | smaller | 16u | (metal ? 0 : 32u); }
/* three places across or down the picture, 0 to 1023 */
static inline uint32_t sloppy_places(uint32_t a, uint32_t b, uint32_t c) { return a | b << 10 | c << 20; }

/* A veil, for smoke, glass and writing: a second picture says how much each place hides. For the new machine, where it stands in for a recipe. It takes
 * the light map's place as well, goes with SLOPPY_MIX(255), and its picture has the texture's size and smaller versions: red is how much is hidden, 255 for
 * all. light_u then has how much there is of that at the corners, from sloppy_places with 1023 for all, and light_v nothing. The color is only what's added. */
static inline uint32_t sloppy_veil(uint32_t texture) { return (texture & ~63u) | 28u | (texture >> 4 & 1); }

/* Bumps: for each texel of the triangle's own texture, which way the surface leans there. It takes the
 * place of the light map too. Its picture has the texture's size, with smaller versions as well: red is how far it leans to the
 * right and green how far up, 128 for not at all, and blue is the light it gets either way, normally 128. texture is what
 * sloppy_texture or sloppy_squeezed says for it. light_u and light_v then come from sloppy_places, with a sloppy_lean for each corner. */
static inline uint32_t sloppy_bumps(uint32_t texture) { return (texture & ~63u) | 24u | (texture >> 4 & 1); }
/* How much lighter a corner gets by leaning right (light_u) or up (light_v): 128 for twice as light when it leans all the
 * way, below 0 for darker. From -512 to 511. */
static inline uint32_t sloppy_lean(int lighter) { return (uint32_t)((lighter < -512 ? -512 : lighter > 511 ? 511 : lighter) + 512); }

/* Writes one triangle in the machine's format. bytes is sloppy_triangle_bytes. look
 * needs a machine with textures, and may be 0. */
static inline void sloppy_put_look(void *to, uint32_t bytes, const sloppy_corner c[3], const sloppy_look *look) {
  uint8_t t[64];
  int i;
  memset(t, 0, sizeof t);
  for (i = 0; i < 3; i++) {
    const uint16_t x = (uint16_t)c[i].x, y = (uint16_t)c[i].y;
    t[2*i] = (uint8_t)x;       t[2*i + 1] = (uint8_t)(x >> 8);
    t[6 + 2*i] = (uint8_t)y;   t[7 + 2*i] = (uint8_t)(y >> 8);
    t[12 + 3*i] = c[i].b;      t[13 + 3*i] = c[i].g;      t[14 + 3*i] = c[i].r;
    t[21 + 2*i] = (uint8_t)c[i].z; t[22 + 2*i] = (uint8_t)(c[i].z >> 8);
    t[32 + 2*i] = (uint8_t)c[i].u; t[33 + 2*i] = (uint8_t)(c[i].u >> 8);
    t[38 + 2*i] = (uint8_t)c[i].v; t[39 + 2*i] = (uint8_t)(c[i].v >> 8);
  }
  if (look) {
    for (i = 0; i < 4; i++) t[44 + i] = (uint8_t)(look->texture >> (8 * i));
    t[48] = (uint8_t)look->how; t[49] = (uint8_t)(look->how >> 8); t[50] = (uint8_t)(look->how >> 16); t[51] = (uint8_t)(look->how >> 24);
    for (i = 0; i < 4; i++) {
      t[52 + i] = (uint8_t)(look->light >> (8 * i));
      t[56 + i] = (uint8_t)(look->light_u >> (8 * i)); t[60 + i] = (uint8_t)(look->light_v >> (8 * i));
    }
  }
  /* Writing and the like never wobble, see rtl/corner_snap.v. That part of the machine sees only 16 bytes, so the lowest bit of the first corner's blue says it */
  t[12] = (uint8_t)((t[12] & 254) | (look && (look->how & SLOPPY_FINE) ? 1 : 0));
  memcpy(to, t, bytes);
}
static inline void sloppy_put(void *to, uint32_t bytes, const sloppy_corner c[3]) { sloppy_put_look(to, bytes, c, 0); }

/* Settings hold until changed. During a frame they wait for the next one. */
static inline void sloppy_settings(sloppy_t m, uint32_t budget, uint32_t switches, uint32_t clocks_per_color) {
  SLOPPY_WRITE(m, SLOPPY_SET, (budget & 127) | switches | clocks_per_color << 16);
}
/* How things look, apart from the budget. All 0 is off.
 * smooth: blend between texels, for every pixel. With SLOPPY_COARSER_COLORS a block of
 *   pixels then shares the choice of texels, not one color, so there are no squares.
 *   Only the first of the frame's textures is used.
 * flatten, 0 to 3: read textures that many sizes smaller, which leaves broad areas of
 *   color. Triangles with SLOPPY_FINE stay as they are.
 * bands, 0 to 7: light comes in steps of 1 << bands, where 128 is normal light. */
static inline void sloppy_style(sloppy_t m, int smooth, uint32_t flatten, uint32_t bands) {
  SLOPPY_WRITE(m, SLOPPY_STYLE, (smooth ? 1u : 0u) | (flatten & 3) << 1 | (bands & 7) << 4);
}
/* Be sloppier with what's farther away. Colors and light can use 2x2 blocks, and flatten
 * can be 1, only where the depth is at most far1. The same for 4x4 and far2, and for 8x8
 * and far3. It goes by the first visible pixel in each 8x8 tile. All 65535 is off. */
static inline void sloppy_distance(sloppy_t m, uint32_t far1, uint32_t far2, uint32_t far3) {
  SLOPPY_WRITE(m, SLOPPY_FAR01, (far1 & 0xffff) | far2 << 16);
  SLOPPY_WRITE(m, SLOPPY_FAR2, far3 & 0xffff);
}
/* Outlines, in color 0xrrggbb: where the surface number changes, and where something is in front
 * of something farther away. Only where the depth is at least from, and twice as wide where
 * it's at least thick: 0 and 65535 make all lines thin. */
static inline void sloppy_ink(sloppy_t m, int on, uint32_t color, uint32_t from, uint32_t thick) {
  SLOPPY_WRITE(m, SLOPPY_INK, (color & 0xffffff) | (on ? 1u << 24 : 0));
  SLOPPY_WRITE(m, SLOPPY_INK_DEPTH, (from & 0xffff) | thick << 16);
}
/* Paper of color 0xrrggbb. fade, 0 to 7: how far everything but the ink fades towards it, in
 * eighths. grain, 0 to 7: how rough the paper is. The background stays as it is. */
static inline void sloppy_paper(sloppy_t m, uint32_t color, uint32_t fade, uint32_t grain) {
  SLOPPY_WRITE(m, SLOPPY_PAPER, (color & 0xffffff) | (fade & 7) << 24 | (grain & 7) << 28);
}
/* Corners sway by up to amount * 3/16 pixels, 0 to 15. phase, 0 to 255, is where in their sway
 * they are: change it a few times a second to redraw everything by hand, or leave it. */
static inline void sloppy_wobble(sloppy_t m, uint32_t amount, uint32_t phase) {
  SLOPPY_WRITE(m, SLOPPY_WOBBLE, (amount & 15) | (phase & 255) << 4);
}
/* Shadows of anything on anything. First draw what throws them as the sun sees it, into a picture of its own: that's
 * the map. For that frame call sloppy_map(m, 1), and only solid things count: glass and soft edges leave nothing. Pixels get their depth in
 * place of green and red, and empty ones 0. The settings for looks don't matter then. Then draw the real picture with sloppy_shadows, which darkens what the map has
 * something in front of.
 *
 * A pixel's place on the map comes from its place x, y on the screen and its depth, in three numbers: how far across the
 * map and down it, in 1/16 pixel, and how near the sun, in the map's depth. Each is
 *
 *   eye + (across * x + down * y + start) / depth, with the three in the middle multiplied by 2^(shift - 23)
 *
 * All must fit 27 bits, with their sign. shift is from 15 to 31: the largest that does. Dark is only what has something
 * nearer the sun by more than slack + slack_far * 4^n / 256, where n is how often depth can double before it's 32768 or more.
 * softness is 0 for hard edges, and at most 7: neighbours look 1.5 * 2^softness / 16 of the map's pixels apart. */
typedef struct { int32_t across, down, start, eye; } sloppy_sun_place;
typedef struct { sloppy_sun_place right, down, near; uint32_t shift, slack, slack_far; } sloppy_sun;
static inline void sloppy_shadows(sloppy_t m, uint32_t map, const sloppy_sun *sun, uint32_t softness) {
  const sloppy_sun_place *p[3];
  uint32_t i;
  p[0] = &sun->right; p[1] = &sun->down; p[2] = &sun->near;
  for (i = 0; i < 3; i++) {
    SLOPPY_WRITE(m, SLOPPY_SUN_PLACE + 16 * i, (uint32_t)p[i]->across); SLOPPY_WRITE(m, SLOPPY_SUN_PLACE + 16 * i + 4, (uint32_t)p[i]->down);
    SLOPPY_WRITE(m, SLOPPY_SUN_PLACE + 16 * i + 8, (uint32_t)p[i]->start); SLOPPY_WRITE(m, SLOPPY_SUN_PLACE + 16 * i + 12, (uint32_t)p[i]->eye);
  }
  SLOPPY_WRITE(m, SLOPPY_SUN_SLACK, (sun->slack & 0xffff) | (sun->slack_far & 255) << 16);
  SLOPPY_WRITE(m, SLOPPY_SUN, map | (sun->shift & 31) << 5 | (softness & 7) << 2 | 1);
}
/* on: the next frames are maps. Off: they are pictures, without shadows. */
static inline void sloppy_map(sloppy_t m, int on) { SLOPPY_WRITE(m, SLOPPY_SUN, on ? 2 : 0); }
/* How colors are kept and added up. All 0 is off, and only machines with textures can do it.
 * past_white: light can make a color twice as bright as white before it's cut off.
 * as_light: gloss, glass, soft edges and shadows go by the squares of colors, which are close to amounts of light.
 * table: SLOPPY_TABLE(address) of a color table, a multiple of 4096. Everything but lines and paper is looked up in it, and the
 *   background if something see-through is in front. It's read again for each frame, so a new one can wait at another
 *   address. Without a table, what's brighter than white is cut off at the end. */
#define SLOPPY_TABLE(address) ((address) | 1u)
static inline void sloppy_colors(sloppy_t m, int past_white, int as_light, uint32_t table) {
  SLOPPY_WRITE(m, SLOPPY_TONE, (table & ~4095u) | (table & 1) << 2 | (as_light ? 2u : 0u) | (past_white ? 1u : 0u));
}
/* A color table has SLOPPY_TABLE_SIZE points a side: for that much red, green and blue, what to show. Point i of a side stands for
 * sloppy_table_level(i) / 510 of white with past_white, or / 255 without. The colors to show are from 0 to 1020. */
enum { SLOPPY_TABLE_SIZE = 17, SLOPPY_TABLE_BYTES = 17 * 17 * 17 * 4 };
static inline uint32_t sloppy_table_level(uint32_t i) { return i <= 8 ? i * 32 : i <= 12 ? 256 + (i - 8) * 64 : 512 + (i - 12) * 128; }
static inline void sloppy_put_point(void *table, uint32_t red, uint32_t green, uint32_t blue, uint32_t r, uint32_t g, uint32_t b) {
  ((uint32_t *)table)[red + 17 * (green + 17 * blue)] = r | g << 10 | b << 20;
}
static inline void sloppy_sort_room(sloppy_t m, uint32_t address) { SLOPPY_WRITE(m, SLOPPY_SORT, address); }
static inline void sloppy_picture(sloppy_t m, uint32_t address) { SLOPPY_WRITE(m, SLOPPY_PICTURE, address); }

/* count is 1, 2 or 4. Call it between frames, also when the textures themselves
 * have changed: the machine remembers the ones it has read. */
static inline void sloppy_textures(sloppy_t m, uint32_t address, uint32_t count) {
  SLOPPY_WRITE(m, SLOPPY_TEXTURES, address);
  SLOPPY_WRITE(m, SLOPPY_TEXTURE_COUNT, count >> 1);
  SLOPPY_WRITE(m, SLOPPY_RESET, 1);
}

/* Which version of an object is good enough: 0 is the simplest, 3 the full one.
 * errors and distance have 12 fraction bits, scale 4. Uses this frame's settings. */
static inline uint32_t sloppy_level(sloppy_t m, const uint16_t errors[3], uint16_t scale, uint32_t distance) {
  SLOPPY_WRITE(m, SLOPPY_ERRORS01, errors[0] | (uint32_t)errors[1] << 16);
  SLOPPY_WRITE(m, SLOPPY_ERROR2, errors[2] | (uint32_t)scale << 16);
  SLOPPY_WRITE(m, SLOPPY_DISTANCE, distance);
  return SLOPPY_READ(m, SLOPPY_LEVEL);
}

/* Draws count triangles, waiting for room in the queue. address is a multiple of
 * sloppy_triangle_bytes. Leave the triangles as they are until the frame is done: they are read twice. */
static inline void sloppy_draw(sloppy_t m, uint32_t address, uint32_t count) {
  while (sloppy_status(m) & SLOPPY_QUEUE_FULL) {}
  SLOPPY_WRITE(m, SLOPPY_DRAW_ADDRESS, address);
  SLOPPY_WRITE(m, SLOPPY_DRAW_COUNT, count);
}
static inline void sloppy_end(sloppy_t m) {
  SLOPPY_WRITE(m, SLOPPY_STATUS, SLOPPY_DONE);
  SLOPPY_WRITE(m, SLOPPY_END, 1);
}
static inline int sloppy_done(sloppy_t m) { return (sloppy_status(m) & SLOPPY_DONE) != 0; }
static inline uint32_t sloppy_count(sloppy_t m, int which) { return SLOPPY_READ(m, SLOPPY_COUNTS + 4 * (uint32_t)which); }

static inline void sloppy_screen(sloppy_t m, int on, uint32_t background) {
  SLOPPY_WRITE(m, SLOPPY_BACKGROUND, background);
  SLOPPY_WRITE(m, SLOPPY_SCREEN_ON, on ? 1 : 0);
}
static inline void sloppy_show(sloppy_t m, uint32_t address) { SLOPPY_WRITE(m, SLOPPY_SCREEN, address); }
static inline int sloppy_showing(sloppy_t m, uint32_t address) { return SLOPPY_READ(m, SLOPPY_SHOWN) == address; }
#endif
