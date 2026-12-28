# The sloppy triangle machine, second try

A graphics card that may be a little wrong. This branch starts it over, around one idea: **don't visit every pixel. Visit a square of four, then send a corrector back
for those that would look wrong.** How wrong they may be is the budget.

So far it's software only: a model in whole numbers that draws real games and counts what a circuit would have to do. There is no circuit yet.

The first machine, with its circuit in Verilog, is on the branches `main` and `shaders`. It visits every pixel of every triangle, one at a time, and its sloppiness
only saves work inside a visit. That made pictures blockier, but Doom hardly faster (4.5 ms a frame, 4.3 with sloppiness), because the visits were what took the time.

## Try it

    make random        # random triangles, checked against the first machine's exact answers
    make doom          # or quake, or quake3: three pictures, checked against the first machine's exact ones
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

## What this doesn't say

- These are visits, not milliseconds. Reading triangles, waiting for memory and showing the picture take time too, and aren't in the model.
- Four pixels at once need a wider memory for solid things and for layers, four places that sort instead of one, and a depth kept for each block. And the first machine already filled its chip nearly to the top. Whether this fits isn't known.
- It has what the three games use. Soft edges, ink, paper, shadow maps and the other looks of the first machine aren't in it.

## What's where

- `chip/model.h`: the machine. `chip/game.h`: options, checks and counting for all three games. `chip/compare.py`: the comparison. `chip/random.cpp`: random triangles
- `chip/sloppy.h`, `chip/recipe_text.h`: what a game or an engine writes for it. Triangles, textures and recipes (small programs for pixels) are the same as on `shaders`
- `games/`: what makes triangles of each game, and a small OpenGL for Quake III
- `old/`: the first machine's answer key, to check against, and the formats

Doom's, Quake's and Quake III's code is under the GPL and isn't in this repository, but fetched. Programs built with it are under the GPL too.
