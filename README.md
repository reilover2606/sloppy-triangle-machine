# The sloppy triangle machine, second try

A graphics card that may be a little wrong. This branch starts it over, around one idea: **don't visit every pixel. Visit a square of four, then send a corrector back
for those that would look wrong.** How wrong they may be is the budget.

There is a model in whole numbers that draws real games and counts what a circuit would have to do, and [a circuit](#the-circuit-so-far) that does all of it but light maps
and recipes.

The first machine, with its circuit in Verilog, is on the branches `main` and `shaders`. It visits every pixel of every triangle, one at a time, and its sloppiness
only saves work inside a visit. That made pictures blockier, but Doom hardly faster (4.5 ms a frame, 4.3 with sloppiness), because the visits were what took the time.

## Try it

    make random        # random triangles, checked against the first machine's exact answers
    make doom          # or quake, or quake3: three pictures, checked against the first machine's exact ones
    make circuit       # the circuit, in simulation, against the model: random triangles. Needs Verilator
    make circuit-games # the same with frames of the three games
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

## The circuit, so far

`rtl/` has the machine for a piece of 64x64 pixels: triangles in, finished pixels out. Shapes, depth, see-through layers, memory, textures and the corrector are done. Light maps
and recipes come next. It has two pixel lines, and each takes every second block of 8x8.

    triangle -> setup -> 64 pixels tested a clock -> block hidden? -> squares, one a clock -> first pixel's depth, light and texel -> the others' depths and texels
                                                                        ^                                                                   |
                                                                        `---- pixels whose texel is too different, each by itself <--- corrector -> hidden? -> memory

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

With no budget each pixel is a visit of its own, and then the picture is the first machine's, bit by bit.

**A pixel that goes back mustn't be overtaken.** With see-through things the order counts. So a block waits while one before it has pixels in common with it that may still go back.

Drawing real frames with their textures, but without light maps and recipes, at 150 MHz and 1008x672, every pixel checked against the model:

| Three frames of | Budget | No budget |
|---|---|---|
| Doom | 1.6 to 2.5 ms | 3.4 to 4.6 ms |
| Quake | 2.5 to 4.1 ms | 5.1 to 7.7 ms |
| Quake III | 4.9 to 10.6 ms | 8.0 to 14.5 ms |

Memory answers after 60 clocks there, and then gives 16 bytes a clock. That's a guess. With 200 clocks these frames take around half as long again. Reading triangles from memory isn't in it.

**Texels are what holds it up now.** The lines spend 40 to 53% of their time waiting for some to come in, and not only because of memory: with an answer after one clock it's just a tenth
faster. A block of 4x4 texels takes four clocks to get from the larger store to a line's own, both lines share that way, and a line stands still while its block arrives. A way twice as wide is the next
thing to try. Without textures the same frames took 1.2 to 1.3, 1.3 to 1.7 and 2.3 to 4.2 ms.

What it takes on a Kria's chip, as Yosys counts (`make size`):

| | With textures and corrector | Without | The chip has |
|---|---|---|---|
| Lookup tables | 50,700 | 29,900 | 117,120 |
| Registers | 45,700 | 26,300 | 234,240 |
| Multipliers | 153 | 87 | 1,248 |
| Memory blocks | 101.5 | 40.5 | 144 |

The first machine, for the same piece and without textures, took 30,200 lookup tables; with everything it was 96,000. Of the memory blocks, about half keep texels. In Vivado those are marked for
the chip's other, larger kind of memory, which Yosys isn't told about, so there should be fewer.

**Clock speed:** `syn/speed.py` tries parts on a Lattice chip, with free tools. Before textures a whole pixel line reached 108 MHz there. By themselves the new parts reach 107 (`cell_reader`), 108
(`block_book`), 133 (`texel_steps`), 148 (`square_colors`) and 171 (`slope_unit`). A line with all of them in it hasn't been tried, nor have the parts taken over from the first machine again. That one's
slowest parts reached 101 to 105, and 173.7 on a Kria by Vivado, so 150 looks within reach. Only Vivado can say: `vivado -mode batch -source vivado/timing.tcl`. That script hasn't been run yet.

## What this doesn't say

- The numbers above the circuit are visits, not milliseconds. Reading triangles, waiting for memory and showing the picture take time too, and aren't in the model.
- Light maps and recipes are still to be built. So Quake and Quake III are drawn too bright or with black patches by the circuit, though not by the model.
- It has what the three games use. Soft edges, ink, paper, shadow maps and the other looks of the first machine aren't in it.

## What's where

- `chip/model.h`: the machine. `chip/game.h`: options, checks and counting for all three games. `chip/compare.py`: the comparison. `chip/random.cpp`: random triangles
- `chip/sloppy.h`, `chip/recipe_text.h`: what a game or an engine writes for it. Triangles, textures and recipes (small programs for pixels) are the same as on `shaders`
- `rtl/`: the circuit. `square_machine.v` is the top. `sim/circuit.cpp` checks it
- `games/`: what makes triangles of each game, and a small OpenGL for Quake III
- `old/`: the first machine's answer key, to check against, and the formats

Doom's, Quake's and Quake III's code is under the GPL and isn't in this repository, but fetched. Programs built with it are under the GPL too.
