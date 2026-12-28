/* A small OpenGL 1.1 for the sloppy triangle machine: as much of it as Quake III's renderer uses. See card.c. */
#ifndef GL_CARD_H
#define GL_CARD_H
#include <stdint.h>

/* What the program around it has to provide. Addresses are the machine's. */
void *card_memory(uint32_t address);                   /* where the processor finds that address */
void card_flush(uint32_t address, uint32_t bytes);     /* make sure memory has what the processor wrote */
void card_frame(int triangles);                        /* a frame is ready: draw that many from the start of the list */

/* The program for see-through pixels, for sloppy::write_recipe. image0 has the color, already times its opacity, and image1 the opacity */
#define GL_CARD_RECIPE \
  "every block\n" \
  "  tex r0, uv, image0\n" \
  "  tex r1, uv, image1\n" \
  "  mul out.xyz, r0, color\n" \
  "  mul out.w, r1.x, in0.x\n"

enum { GL_CARD_TRIANGLES = 65536, GL_CARD_LIST_BYTES = GL_CARD_TRIANGLES * 64, GL_CARD_MATERIALS = 4096,
       GL_CARD_EXTRA_BYTES = GL_CARD_LIST_BYTES + GL_CARD_MATERIALS * 192 + 4096 };
/* Hands over memory once, before any OpenGL: all addresses are multiples of 4096. extras has GL_CARD_EXTRA_BYTES. recipe is the
 * program above, as the machine reads it. brighter: what the finished picture is multiplied by, 1 or 2. Quake III keeps its colors at half
 * for bright light, and then has the monitor double them; the machine does that by itself, before anything is cut off. */
void gl_card_setup(int width, int height, uint32_t list, uint32_t extras, uint32_t textures, uint32_t texture_bytes, const void *recipe, int recipe_bytes, int brighter);
void gl_card_swap(void);                               /* the frame is finished */
void *gl_card_function(const char *name);              /* by its name in OpenGL, or 0 */

/* Whether see-through things are veils, which only the new machine knows, and not recipes, which only the first one does. See sloppy_veil. 0 unless it's set */
extern int gl_card_veils;

typedef struct { int triangles, solid, added, glass, mixed, split, passes, unknown, dropped; uint32_t texture_bytes; } gl_card_counts;
/* For testing: when this isn't 0, it also draws everything exactly as OpenGL says, and leaves the finished frame here: width*height colors, 0xrrggbb. Slow */
extern uint32_t *gl_card_plain;
extern gl_card_counts gl_card_last;                    /* of the last frame */
#endif
