/* Quake, drawn by the sloppy triangle machine. See card.c and host.c. */
#ifndef CARD_H
#define CARD_H
#include <stdint.h>

/* What the program around it has to provide. Addresses are the machine's. */
void *card_memory(uint32_t address);                   /* where the processor finds that address */
void card_flush(uint32_t address, uint32_t bytes);     /* make sure memory has what the processor wrote */
void card_frame(int triangles);                        /* a frame is ready: draw that many from the start of the list */

enum { CARD_TRIANGLES = 32768, CARD_LIST_BYTES = CARD_TRIANGLES * 64, CARD_TEXTURES_LEAST = 64 << 20 };

/* Hands over memory once, before Quake starts: CARD_LIST_BYTES for triangles, and at
 * least CARD_TEXTURES_LEAST for textures and light. Both start at a multiple of 4096.
 * The machine must have finished a frame before card_frame returns, and its texture
 * cache must be emptied before every frame: light and water change all the time. */
void card_setup(int width, int height, uint32_t list, uint32_t textures, uint32_t texture_bytes);
int card_list(void);                                   /* host.c calls this: finishes the list, returns how many */

/* How Quake drew the same view itself: 320x240 colors, 0xrrggbb, or 0xffffffff
 * where the view isn't. */
extern uint32_t card_original[320 * 240];

/* When this isn't 0, monsters, things and the weapon get a color for every pixel,
 * whatever happens to the rest. */
extern int card_sharp;

/* host.c: starts the game with the files in directory/id1, and runs it for that long. */
void quake_start(const char *directory, const char *commands);
void quake_command(const char *command);               /* as if typed in Quake's console */
void quake_run(double seconds);
double quake_time(void);                               /* since the level started, 0 if there's none */
#endif
