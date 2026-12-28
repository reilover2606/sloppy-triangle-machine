# The sloppy triangle machine, second try

A graphics card that may be a little wrong. This branch starts it over, around one idea: **don't visit every pixel. Visit a square of four, then send a corrector back
for those that would look wrong.** How wrong they may be is the budget.

There is a model in whole numbers that draws real games and counts what a circuit would have to do, and [a circuit](#the-circuit) that draws Doom, Quake and Quake III
completely, in simulation: from triangles in memory to a picture in memory, every pixel checked against the model.

| Frames a second, both sloppy | First machine | New machine |
|---|---|---|
| Doom | 234 | 509 |
| Quake | 175 | 357 |
| Quake III | 60 | 140 |

That's simulated, at an assumed 150 MHz: see [how fast](#how-fast).

The first machine, with its circuit in Verilog, is on the branches `main` and `shaders`. It visits every pixel of every triangle, one at a time, and its sloppiness
only saves work inside a visit. That made pictures blockier, but Doom hardly faster (4.5 ms a frame, 4.3 with sloppiness), because the visits were what took the time.

## Try it

    make random        # random triangles, checked against the first machine's exact answers
    make doom          # or quake, or quake3: three pictures, checked against the first machine's exact ones
    make circuit       # the circuit, in simulation, against the model: random triangles. Needs Verilator
    make circuit-games # the same with frames of the three games
    make whole         # and with everything around it: triangles and pictures in memory
    make benchmark     # how long frames of the three games take on the circuit. About ten minutes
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

Four things were left out to keep it small. The model tried each one first, and `mask-24-chip` has them all:

- **It decides what's hidden once, where it writes.** Looking earlier as well would take a second memory for depths, and squares would have to wait for each other.
- **A block is judged by the triangle's nearest corner,** not by how near it gets in that block.
- **Only the first pixel of a square knows its depth exactly.** The others are a step to the side or down, by how the triangle slopes. That's sums, where it would be multipliers.
- **The same goes for places on the texture,** where it would be three more divisions. And only four texels are at hand: the first pixel's, and those next to it on one side,
  above or below, and between. A pixel that's on none of them goes back.

What that costs, in thousands of visits for a frame (averages over five moments):

| | Doom | off | Quake | off | Quake III | off |
|---|---|---|---|---|---|---|
| Without those (`mask-24`) | 271 | 0.57% | 385 | 0.78% | 718 | 0.64% |
| The first three | 277 | 0.58% | 395 | 0.78% | 750 | 0.64% |
| All four (`mask-24-chip`) | 281 | 0.58% | 406 | 0.77% | 786 | 0.62% |
| No corrector (`mask-256-chip`) | 250 | 0.95% | 337 | 2.02% | 717 | 0.82% |
| Own texel (`mask-24-chip-own`) | 232 | 0.66% | 327 | 1.10% | 758 | 0.93% |

The last one isn't in the circuit. There a pixel with a different texel isn't visited again, but takes its own texel with the first one's light. That saves a fifth of the visits in Doom and
Quake, and is further off, though still closer than with no corrector.

With no budget each pixel is a visit of its own, and then the picture is the first machine's, bit by bit, but for veils.

**A pixel that goes back mustn't be overtaken.** With see-through things the order counts. So a block waits while one before it has pixels in common with it that may still go back.

### How fast

Ten seconds of each game in 1008x672, on both circuits (`make benchmark`). The time is from handing over the list of triangles until the last pixel is in memory. Every
pixel of the new machine was checked against the model, and of the first machine against its own.

| | | Moments | A frame, on average | The slowest | Frames a second |
|---|---|---|---|---|---|
| Doom | First machine, exact | 10 | 4.5 ms | 6.2 ms | 220 |
| Doom | First machine, sloppy | 10 | 4.3 ms | 6.1 ms | 234 |
| Doom | New machine, exact | 30 | 3.6 ms | 4.2 ms | 274 |
| Doom | New machine, sloppy | 30 | 2.0 ms | 2.5 ms | 509 |
| Quake | First machine, exact | 10 | 6.2 ms | 7.5 ms | 161 |
| Quake | First machine, sloppy | 10 | 5.7 ms | 6.9 ms | 175 |
| Quake | New machine, exact | 30 | 5.2 ms | 6.9 ms | 192 |
| Quake | New machine, sloppy | 30 | 2.8 ms | 3.6 ms | 357 |
| Quake III | First machine, exact | 10 | 21.1 ms | 28.4 ms | 47 |
| Quake III | First machine, sloppy | 10 | 16.6 ms | 20.6 ms | 60 |
| Quake III | New machine, exact | 30 | 11.1 ms | 14.5 ms | 90 |
| Quake III | New machine, sloppy | 30 | 7.1 ms | 9.0 ms | 140 |

The first machine's times are from its own benchmark, on the branch `shaders`. They are ten other moments of the same clips.

That assumes 150 MHz, and for both machines the same simulated memory: 16 bytes a clock, 250 ns until an answer, 50 ns more for another row. The game's own work, on a processor, isn't in it, and neither is
showing the picture. Sloppy is 4x4 pixels with one color and light for the first machine, its fastest, and a budget of 24 of 255 for the new one.

**A wider way for texels.** A block of 4x4 texels used to take four clocks to get from the larger store to a line's own, and lines spent about half their time waiting. Now it takes one, the store
answers every clock and is twice as large. With that, frames with light are faster than they were without: Quake III's slowest of three went from 10.6 to 8.2 ms.

**What holds it up now** is mostly memory, in Quake III: texels, triangles and the picture take more than half of all the clocks that memory has. Squeezed textures, which the circuit can read, would
be an eighth of the size. The games don't use them yet.

### How large

On a Kria's chip, as Yosys counts (`make size`):

| | All of it | A piece's machine without light | The chip has |
|---|---|---|---|
| Lookup tables | 70,600 | 50,700 | 117,120 |
| Registers | 60,500 | 45,700 | 234,240 |
| Multipliers | 193 | 153 | 1,248 |
| Memory blocks | 152 | 101.5 | 144 |

The first machine with everything, recipes and the way to a screen included, was 96,000 lookup tables. Of the memory blocks, 64 are the larger store of texels, which Vivado is told to put into 8 of the chip's 64 larger
blocks. Yosys isn't told about those. So it should fit, but only Vivado can say.

**Clock speed:** `syn/speed.py` tries parts on a Lattice chip, with free tools. Before textures a whole pixel line reached 108 MHz there. Before the wider way, the new parts by themselves reached 107 (`cell_reader`), 108
(`block_book`), 133 (`texel_steps`), 148 (`square_colors`) and 171 (`slope_unit`). `cell_reader` and `square_colors` have changed since, and light and the store haven't been tried. A line with all of them in it hasn't either, nor have the parts taken over from the first machine again. That one's
slowest parts reached 101 to 105, and 173.7 on a Kria by Vivado, so 150 looks within reach. Only Vivado can say: `vivado -mode batch -source vivado/timing.tcl`. That script hasn't been run yet.

## What this doesn't say

- The numbers before the circuit are visits, not milliseconds.
- Nothing has run on a real chip. The clock speed is a goal, and memory is a model of memory.
- Frames a second are what the graphics card could do. Whether a game gets there depends on its processor too.
- It has what the three games use. Soft edges, ink, paper, shadow maps and the other looks of the first machine aren't in it.

## What's where

- `chip/model.h`: the machine. `chip/game.h`: options, checks and counting for all three games. `chip/compare.py`: the comparison. `chip/random.cpp`: random triangles
- `chip/sloppy.h`, `chip/recipe_text.h`: what a game or an engine writes for it. Triangles, textures and recipes (small programs for pixels) are the same as on `shaders`
- `rtl/`: the circuit. `frame_machine.v` is the top. `sim/circuit.cpp` checks `square_machine`, and `sim/whole.cpp` all of it. `chip/benchmark.py`: the benchmark and its videos
- `games/`: what makes triangles of each game, and a small OpenGL for Quake III
- `old/`: the first machine's answer key, to check against, and the formats

Doom's, Quake's and Quake III's code is under the GPL and isn't in this repository, but fetched. Programs built with it are under the GPL too.
