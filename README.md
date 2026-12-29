# The sloppy triangle machine, second try

A graphics card that may be a little wrong. This branch starts it over, around one idea: **don't visit every pixel. Visit a square of four, then send a corrector back
for those that would look wrong.** How wrong they may be is the budget.

There is a model in whole numbers that draws real games and counts what a circuit would have to do, and [a circuit](#the-circuit) that draws Doom, Quake and Quake III
completely, in simulation: from triangles in memory to a picture in memory, every pixel checked against the model.

| Frames a second in 1024x768, blended and squeezed textures | Exact | Sloppy |
|---|---|---|
| Doom | 404 | 831 |
| Quake | 270 | 554 |
| Quake III | 146 | 243 |

That's simulated, at 256 MHz, which Vivado says is possible on a Kria K26: see [how fast](#how-fast).

The first machine, with its circuit in Verilog, is on the branches `main` and `shaders`. It visits every pixel of every triangle, one at a time, and its sloppiness
only saves work inside a visit. That made pictures blockier, but Doom hardly faster (4.5 ms a frame, 4.3 with sloppiness), because the visits were what took the time.

## Try it

    make random        # random triangles, checked against the first machine's exact answers
    make doom          # or quake, or quake3: three pictures, checked against the first machine's exact ones
    make circuit       # the circuit, in simulation, against the model: random triangles. Needs Verilator
    make circuit-games # the same with frames of the three games
    make whole         # and with everything around it: triangles and pictures in memory
    make benchmark     # how long frames of the three games take on the circuit. About fifteen minutes
    make compare       # all three games: numbers, then videos side by side. Takes about twenty minutes

The first time, this gets the games' code and free levels (Freedoom, LibreQuake, OpenArena). It needs a C and C++ compiler, and for videos ffmpeg and Python's Pillow.

## Two ways to do it

**guess**: one pixel speaks for its whole square: whether the triangle is there, whether it's in front, and what color it is. The corrector redoes squares that an edge
or another surface crosses, and pixels whose color would be too far off.

**mask**: a visit settles for all four pixels whether the triangle is there and in front. That needs only adders, and a pixel memory that compares four at once. Shapes
are then always right, and the corrector is for colors only.

A corrected pixel is one more visit. How far off a color would be is judged from the texture around it, not from its light. With nothing left uncorrected, both give the
first machine's exact picture, bit by bit.

## What came out

Visits in thousands for one frame at 1008x672: averages over ten moments of ten seconds. "Off" is the average difference from the exact picture. Where see-through
layers hold a visit up, the clocks that takes are counted as visits too.

| | Doom | off | Quake | off | Quake III | off |
|---|---|---|---|---|---|---|
| First machine, exact | 1,149 | 0 | 1,495 | 0 | 3,861 | 0 |
| First machine, sloppy (4x4 colors) | 1,149 | 3.9% | 1,495 | 5.9% | 3,861 | 1.7% |
| New, exact | 866 | 0 | 1,123 | 0 | 1,963 | 0 |
| guess, all edges corrected (`guess-0-24`) | 386 | 0.6% | 685 | 0.8% | 816 | 0.5% |
| **mask (`mask-24`)** | **283** | **0.6%** | **380** | **0.8%** | **649** | **0.7%** |
| mask, colors hardly corrected (`mask-64`) | 269 | 0.9% | 334 | 1.5% | 632 | 0.8% |
| mask with squares of 4x4 (`mask-24-x4`) | 269 | 1.5% | 353 | 1.7% | 566 | 1.4% |

- Four times fewer visits in Doom and Quake and six times in Quake III, with pictures that are closer to exact than the first machine's sloppy ones.
- In guess, edges take most of the corrections, and not correcting them (`guess-4-24`) frays them. Mask needs none.
- Larger squares gain little more.

## Smoke

See-through pixels were sorted into their places one by one at first, which was a third of Quake III's visits. Neither of the two things that changed that is sloppy: the
picture is the same, bit by bit.

| Quake III, `mask-24` | visits |
|---|---|
| One by one (`mask-24-one-all`) | 1,447 |
| All four at once (`mask-24-all`) | 1,140 |
| Hidden blocks get no visits (`mask-24-one`) | 956 |
| Both (`mask-24`) | 649 |

- **Four at once.** Finding a pixel's place among the layers takes comparing. Only when it has a layer too many must two become one, which takes multipliers, and that
  happens to 8% of them. So all four are placed in one clock, and only those 8% wait in line for the multipliers.
- **Hidden blocks.** More than half of the smoke's squares were behind something solid. The machine now remembers for each block of 8x8 pixels how far away its farthest
  solid thing is. If nothing of a triangle is nearer than that, the block is done without a visit. This helps solid triangles just as much, and so Doom and Quake.

Pixels that add nothing, a third of all smoke's, aren't sorted in either. The first line has that already; before that it was 1,617.

## The circuit

`rtl/frame_machine.v` is all of it. It sorts triangles into pieces of 64x64 pixels, and `square_machine.v` draws those one after the other. That one has two pixel lines, and each takes every
second block of 8x8.

    triangles in memory -> sorted into pieces -> square_machine, a piece at a time -> picture in memory

    triangle -> setup -> 64 pixels tested a clock -> block hidden? -> squares, one a clock -> first pixel's depth, light and texel -> the others' depths and texels
                                                                        ^                                                                   |
                                                                        `---- pixels whose texel is too different, each by itself <--- corrector -> hidden? -> memory

What sorts triangles and talks to memory comes from the first machine. The rest is new.

**Light** is what the games use of it: light maps (Quake) and shine, a picture of light that every corner has its own place on (Quake III). It's worked out at a square's first pixel, for all of
the square, blended between four texels. Bumps aren't in the circuit.

**Veils in place of recipes.** Quake III's smoke, glass and writing need a second picture that says how much of what's behind they hide. The first machine ran a small program for each pixel, a recipe, on eight
small processors. This one has a fixed part for it instead, `light_blend.v`, which light maps share. So models with recipes of their own can't be drawn by the circuit; the model still can. A veil's picture is like
the recipe's but for the color, which comes from the nearest texel and isn't blended: 0.1 to 0.5% off, over five moments.

Four things were left out to keep it small. The model tried each one first, and `mask-24-chip-shared` has them all:

- **It decides what's hidden once, where it writes.** Looking earlier as well would take a second memory for depths, and squares would have to wait for each other.
- **A block is judged by the triangle's nearest corner,** not by how near it gets in that block.
- **Only the first pixel of a square knows its depth exactly.** The others are a step to the side or down, by how the triangle slopes. That's sums, where it would be multipliers.
- **The same goes for places on the texture,** where it would be three more divisions. And only four texels are at hand: the first pixel's, and those next to it on one side,
  above or below, and between. A pixel that's on none of them goes back.

What that costs, in thousands of visits for a frame in 1008x672, without blended textures (averages over five moments):

| | Doom | off | Quake | off | Quake III | off |
|---|---|---|---|---|---|---|
| Without those (`mask-24`) | 271 | 0.57% | 385 | 0.78% | 718 | 0.64% |
| The first three | 277 | 0.58% | 395 | 0.78% | 750 | 0.64% |
| All four (`mask-24-chip-shared`) | 281 | 0.58% | 406 | 0.77% | 786 | 0.62% |
| No corrector (`mask-256-chip`) | 250 | 0.95% | 337 | 2.02% | 717 | 0.82% |
| Own texel (`mask-24-chip`) | 232 | 0.66% | 327 | 1.10% | 758 | 0.93% |

The last one is what the circuit does now. There a pixel with a different texel isn't visited again, but takes its own texel with the first one's light. That saves a fifth of the visits in Doom and
Quake, and is further off, though still closer than with no corrector. Blended textures need it anyway: see below.

With no budget each pixel is a visit of its own, and then the picture without blending is the first machine's, bit by bit, but for veils.

### Blended textures

Close up, a texture used to show its texels as squares. Now a color is blended from the four texels around a place, as graphics cards of 1999 did it. `blend` turns that on for a whole picture.

- **A square reads four texels, and each of its pixels blends them at its own place.** So there are four sets of multipliers for that in each line (`texel_blend.v`, `pixel_color.v`), and only one reader.
- **A pixel outside of those four takes the color at their edge.** How far outside it is, times how much the four differ, says how wrong that may be, and the corrector goes back for those over the budget.
- **Holes stay sharp.** The nearest texel says whether there is one, and holes don't bleed their color into what's around them.
- **Small writing is worked out pixel by pixel.** Its shape is in a veil, and a square's pixels share the first one's. That lost thin strokes, so what's marked as fine and has a veil doesn't share.
- All of it comes from one size of the texture. Blending two sizes as well, so that there's no line where one becomes the other, isn't in it.

Exact with blending has its own picture to compare with: each pixel visited, each with its own four texels.

**A pixel that goes back mustn't be overtaken.** With see-through things the order counts. So a block waits while one before it has pixels in common with it that may still go back.

### How fast

Ten seconds of each game in 1024x768, thirty moments of each (`make benchmark`). The time is from handing over the list of triangles until the last pixel is in memory. Every pixel was checked
against the model.

| | Textures | A frame, on average | The slowest | Frames a second |
|---|---|---|---|---|
| Doom | whole, blended, exact | 2.7 ms | 3.2 ms | 373 |
| Doom | whole, blended, sloppy | 1.3 ms | 1.7 ms | 745 |
| Doom | whole, nearest, sloppy | 1.2 ms | 1.6 ms | 819 |
| Doom | squeezed, blended, exact | 2.5 ms | 2.9 ms | 404 |
| Doom | squeezed, blended, sloppy | 1.2 ms | 1.5 ms | 831 |
| Quake | whole, blended, exact | 4.0 ms | 5.4 ms | 250 |
| Quake | whole, blended, sloppy | 2.0 ms | 2.7 ms | 489 |
| Quake | whole, nearest, sloppy | 1.8 ms | 2.4 ms | 545 |
| Quake | squeezed, blended, exact | 3.7 ms | 5.0 ms | 270 |
| Quake | squeezed, blended, sloppy | 1.8 ms | 2.5 ms | 554 |
| Quake III | whole, blended, exact | 8.2 ms | 10.5 ms | 122 |
| Quake III | whole, blended, sloppy | 5.0 ms | 6.2 ms | 200 |
| Quake III | whole, nearest, sloppy | 5.0 ms | 6.3 ms | 199 |
| Quake III | squeezed, blended, exact | 6.8 ms | 9.2 ms | 146 |
| Quake III | squeezed, blended, sloppy | 4.1 ms | 5.1 ms | 243 |

These times are at 256 MHz, with a simulated memory: 16 bytes a clock, up to 4.1 GB/s, 250 ns until an answer, 50 ns more for another row. The game's own work, on a processor, isn't in it, and neither is
showing the picture. Sloppy is a budget of 24 of 255.

Before that, at 150 MHz, both machines drew the same clips in 1008x672, which is 14% fewer pixels, without blended textures and with the same memory. The first machine's sloppiest setting is 4x4 pixels with one color and light. Its times are ten
other moments, from its own benchmark on the branch `shaders`. Frames a second:

| | First machine, exact | First, sloppy | New machine, exact | New, sloppy |
|---|---|---|---|---|
| Doom | 220 | 234 | 274 | 509 |
| Quake | 161 | 175 | 192 | 357 |
| Quake III | 47 | 60 | 90 | 140 |

**A wider way for texels.** A block of 4x4 texels used to take four clocks to get from the larger store to a line's own, and lines spent about half their time waiting. Now it takes one, the store
answers every clock and is twice as large. With that, frames with light are faster than they were without: Quake III's slowest of three went from 10.6 to 8.2 ms.

**Squeezed textures.** 4x4 texels are two colors, and 2 bits for each texel that pick one of them or something in between: 8 bytes instead of 64, the format that's called BC1 or DXT1. The games squeeze
their textures when they load them (`games/squeezed.h`, `chip/squeeze.h`), and that takes 7 to 18% off a frame. In one frame of Quake III, 14,000 blocks of texels were read instead of 122,000, and memory was busy for a third of
the time instead of half. Pictures are 0.3 to 1% off for it, on average. Some things stay whole:

- Light maps, whose address has no room to say that they're squeezed.
- Doom's sprites: they have few texels and come close, so it would show.
- What a game repaints every frame, such as Quake's water, sky and status bar. Squeezing takes the processor time, which isn't in these numbers.

**Sloppy triangles** (this branch, `wobbly`). Corners may be off as well: `corner_snap.v` moves each one to the nearest place on a grid, so by up to 1, 2, 4, 8, 16 or 32 pixels each way. Small triangles then have no
area and are never drawn, and corners that were shared still are. Writing and status bars stay. Vivado gives 258.5 MHz with it, aimed at 250, so it costs no speed. Frames a second at 256 MHz, with sloppy colors, over the same clips:

| Corners up to | 0 px | 1 px | 2 px | 4 px | 8 px | 16 px |
|---|---|---|---|---|---|---|
| Doom | 831 | 839 | 848 | 852 | 874 | 896 |
| Quake | 554 | 569 | 586 | 598 | 618 | 647 |
| Quake III | 243 | 262 | 281 | 295 | 315 | 340 |

1 is hard to see. From 4 on, people and weapons fall apart. In Doom, where a wall's corner meets the middle of a floor's edge, black cracks open up. Pictures wobble as things move: `chip/benchmark.py film OUT GAME wobbly`.

### How large

On a Kria's chip, as Yosys counts (`make size`):

| | Vivado | Yosys | The chip has |
|---|---|---|---|
| Lookup tables | 60,388 (52%) | 76,000 | 117,120 |
| Registers | 58,125 (25%) | 71,100 | 234,240 |
| Multipliers | 187 (15%) | 327 | 1,248 |
| Memory blocks | 101 (70%) | 156 | 144 |
| Larger memory blocks | 9 (14%) | doesn't count them | 64 |

So it fits, with half of the chip's lookup tables left. The first machine with everything, recipes and the way to a screen included, was 96,000 lookup tables by Yosys, and this one was 70,600 before textures were blended.

**Clock speed:** `syn/speed.py` tries parts on a Lattice chip, with free tools. The slowest of those tried is `cell_reader`, with 102 MHz. `square_writer` reached 125, `texture_store` 130, `square_colors` 134, `light_blend` 150, `piece_writer` 153
and `texel_blend` 167. A whole pixel line with textures in it hasn't finished there. The first machine's slowest parts reached 101 to 105 there, and 173.7 on a Kria by Vivado.
**Vivado, on a Kria K26: 256.2 MHz,** when aimed at 250 (`vivado -mode batch -source vivado/timing.tcl -tclargs mhz 250`). It's the whole machine by itself, placed and routed, but not on a board. The first run, aimed at 150, gave
177.9. Its slowest path was almost all wire: the number of the slot that a triangle goes to, sent to 1,392 places. With copies of it (`tri_field.v`), the same circuit gave 221.7 when aimed at 200, and then 256.2. Two more slow
paths have been shortened since, which Vivado hasn't seen yet.

## What this doesn't say

- The numbers before the circuit are visits, not milliseconds.
- Nothing has run on a real chip. The clock speed is Vivado's answer, and memory is a model of memory.
- Frames a second are what the graphics card could do. Whether a game gets there depends on its processor too.
- It has what the three games use. Soft edges, ink, paper, shadow maps and the other looks of the first machine aren't in it.

## What's where

- `chip/model.h`: the machine. `chip/game.h`: options, checks and counting for all three games. `chip/compare.py`: the comparison. `chip/random.cpp`: random triangles
- `chip/sloppy.h`, `chip/recipe_text.h`: what a game or an engine writes for it. Triangles, textures and recipes (small programs for pixels) are the same as on `shaders`
- `rtl/`: the circuit. `frame_machine.v` is the top. `sim/circuit.cpp` checks `square_machine`, and `sim/whole.cpp` all of it. `chip/benchmark.py`: the benchmark and its videos
- `games/`: what makes triangles of each game, and a small OpenGL for Quake III
- `old/`: the first machine's answer key, to check against, and the formats

Doom's, Quake's and Quake III's code is under the GPL and isn't in this repository, but fetched. Programs built with it are under the GPL too.
