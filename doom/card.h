/* Doom, drawn by the sloppy triangle machine. See card.c. */
#ifndef CARD_H
#define CARD_H
#include <stdint.h>

/* What the program around it has to provide. Addresses are the machine's. */
void *card_memory(uint32_t address);                   /* where the processor finds that address */
void card_flush(uint32_t address, uint32_t bytes);     /* make sure memory has what the processor wrote */

enum { CARD_TRIANGLES = 32768, CARD_LIST_BYTES = CARD_TRIANGLES * 64, CARD_TEXTURES_LEAST = 64 << 20 };

/* Hands over memory once, before Doom starts: CARD_LIST_BYTES for triangles, and
 * at least CARD_TEXTURES_LEAST for textures. Both start at a multiple of 4096. */
void card_setup(int width, int height, uint32_t list, uint32_t textures, uint32_t texture_bytes);

/* Call it when Doom has finished a frame (from DG_DrawFrame). Returns how many
 * triangles there are in the list now. The machine must not be reading the last
 * frame any more, and its texture cache must be emptied before it draws this one. */
int card_frame(void);

/* For testing: when this isn't 0, Doom also draws the view its own way first, and
 * keeps it here: 320x200 colors, 0xrrggbb, or 0xffffffff where the view isn't. */
extern uint32_t *card_original;
#endif
