/* How the games put their pictures in memory for the machine: squeezed to an eighth, see sloppy_squeezed in chip/sloppy.h, or as they are. */
#ifndef SQUEEZED_H
#define SQUEEZED_H
#include "../chip/sloppy.h"

/* What the program around the game has to provide */
extern int card_squeezed;                                              /* 0, or how large the smallest texture is that gets squeezed, at least 8 */
uint64_t card_squeeze(const uint32_t *texels, int glows);              /* 4x4 texels as one block: see Squeezer in chip/squeeze.h */

/* Can and should this one be squeezed? A block has no room for both holes and glow, and the smallest ones aren't worth it. */
static inline int squeezable(uint32_t smaller, int holes, int glows) { return card_squeezed && (1024 >> smaller) >= card_squeezed && !(holes && glows); }
static inline uint32_t picture_bytes(uint32_t smaller, int squeezed) { return squeezed ? sloppy_squeezed_bytes(smaller) : sloppy_texture_bytes(smaller); }
static inline uint32_t picture_name(uint32_t at, uint32_t smaller, int squeezed) { return squeezed ? sloppy_squeezed(at, smaller) : sloppy_texture(at, smaller); }
/* Writes one size of a texture, size by size texels, row by row. to: where the whole texture starts */
static inline void put_level(uint8_t *to, uint32_t smaller, uint32_t level, int size, const uint32_t *from, int squeezed, int glows) {
  int x, y, i;
  if (!squeezed) {
    for (y = 0; y < size; y++) for (x = 0; x < size; x++) memcpy(to + sloppy_texel(smaller, level, (uint32_t)x, (uint32_t)y), &from[y * size + x], 4);
    return;
  }
  for (y = 0; y < size; y += 4) for (x = 0; x < size; x += 4) {
    uint32_t texels[16]; uint64_t block;
    for (i = 0; i < 16; i++) texels[i] = from[(y + i / 4) * size + x + i % 4];
    block = card_squeeze(texels, glows);
    memcpy(to + sloppy_squeezed_block(smaller, level, (uint32_t)x, (uint32_t)y), &block, 8);
  }
}
#endif
