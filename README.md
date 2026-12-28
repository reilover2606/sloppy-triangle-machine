# sloppy-triangle-machine

A graphics card in Verilog that is allowed to be wrong by a few pixels. It draws
triangles exactly, or saves work by staying within an error budget measured in
pixels.

```
corners -> triangle_setup -> tile_walker -> pixel_pipe -> memory -> scan_out -> picture
                                     (8x8 testers)
```

With outside memory, the same machine draws the picture one 64x64 square at a time:

```
triangles in memory -> sorter -> a list of their addresses per square, in memory
    -> square_reader -> sloppy_machine (one square) -> pixel_writer -> picture in memory
```

`sloppy_system.v` puts that machine behind a processor's registers and adds a screen:

```
processor -> control (AXI4-Lite registers, interrupt) -> tiled_machine <-> memory
                                              memory -> screen_out -> 1280x720 video
```

| File in `rtl/` | What it does |
| --- | --- |
| `sloppy_system.v` | Everything, with the port names Vivado's block design recognizes |
| `control.v` | The registers, the queue of draws and the interrupt |
| `screen_out.v`, `crossing_fifo.v` | Reads a picture and sends it out as video, on the screen's own clock |
| `tiled_machine.v` | The machine with outside memory, behind one 128-bit AXI4 port |
| `list_reader.v`, `sorter.v`, `square_reader.v`, `pixel_writer.v` | Its stages |
| `texture_unit.v` | Reads textures through a 32 KB cache, multiplies them into the colors |
| `texture_store.v` | 128 KB more, shared by both pipes' textures and light |
| `unsqueeze.v` | Unpacks squeezed textures on their way out of that store |
| `light_unit.v` | Works out the light on each pixel from a light map, apart from the texture |
| `cell_pick.v`, `cell_blend.v` | Find the four texels around a pixel and blend them, for light and smooth textures |
| `perspective_divide.v`, `log_steps.v` | Correct a texture for distance, and pick its size, pixel by pixel |
| `ask_share.v`, `read_share.v` | Let light, textures and triangles share the memory port |
| `record_reader.v`, `burst_writer.v` | The reading and writing halves of the memory port |
| `sloppy_machine.v` | The whole machine: settings, memory, frame control, counters |
| `lod_select.v` | Triangle budget: picks an object's simplest version within the budget, without dividing |
| `wobble.v`, `triangle_front.v`, `triangle_setup.v` | Swaying corners, bounding box and back-face removal, then edge values and slopes |
| `quick_recip.v`, `quick_root.v`, `leading_one.v` | Dividing and square roots from small tables, a new one every clock |
| `tile_walker.v`, `tester_grid.v`, `pixel_tester.v` | 64 pixel testers, and the tiles of 8x8 pixels they visit |
| `pixel_pipe.v`, `tri_field.v` | Depth test, color, coarser shading, soft edges, for several triangles at once |
| `edge_share.v`, `edge_ramp.v`, `mix3.v` | The pixel pipe's arithmetic, in short steps |
| `layer_insert.v`, `share_of.v` | Keep a pixel's see-through layers sorted, and merge two when there are too many |
| `map_out.v` | The short way out for a shadow map: just depths, twice as fast |
| `scan_out.v`, `pixel_blend.v`, `blend_layer.v` | Blend the layers and send the picture out, a pixel per clock for each pipe |
| `shadows.v`, `shadow_place.v`, `recip16.v`, `shadow_lane.v`, `shadow_blur.v` | Shadows from a map, on the way out: where a pixel is on the map, a 16 KB cache for each pipe, and soft edges |
| `color_table.v`, `root_pipe.v` | Color grades from a table, and square roots for blending light |
| `ink_lines.v`, `ink_test.v`, `paper.v` | Outlines, and the paper's color and grain, on the way out |
| `kitchen.v`, `cook_entrance.v`, `next_of.v` | Colors pixels by recipes: hands pixels to eight cooks, and puts the answers in order |
| `recipe_desk.v`, `pantry.v` | Between the kitchen and the machine: tickets for colors that aren't there yet; recipes, materials and corners from memory |
| `cook.v`, `cook_math.v`, `cook_table.v` | A cook: a small processor that runs recipes for up to 32 pixels and blocks |
| `cook_texture.v` | Reads textures for all cooks |
| `sync_fifo.v`, `pixel_ram.v`, `delay.v`, `pixel_ring.v`, `clock_ring.v` | Queue, memory and delay lines |

## Run it

Needs Verilator, a C++17 compiler and Node.js. Tested with Verilator 5.020.

```bash
make test    # random triangles in every mode
make scene   # the simulator page's rocks, with pictures in build/pictures
make scale   # bigger scenes, takes minutes
make tiled   # random triangles with outside memory that stalls at random
make memory  # bigger scenes at four memory speeds, takes minutes
make textures       # random triangles with textures
make texture-scale  # bigger scenes with textures, takes about 25 minutes
make system         # everything together, run by software/sloppy.h
make screen         # the rocks on a 1280x720 screen, with pictures of the screen
make doom           # Doom, drawn by the circuit; gets the game and its levels first
make quake3 RECIPES=1   # Quake III, the same way
make benchmark       # all three games, exact and sloppy, with videos side by side
make view           # a GLB file of yours, at once; make glb has the circuit draw it
make lint
make timing  # clock speed on a Lattice ECP5; needs Yosys and nextpnr, and is slow
```

Everything is built with two pixels per clock; `PIPES=1` builds the smaller version with one. Run
`make clean` before switching.

`make test FRAMES=5000 SEED=7` runs longer. `make scene LAYERS=4` changes how many
see-through layers each pixel keeps (2 unless you say otherwise).

Every frame also goes through `sim/golden.h`, a whole-number answer key that works
each pixel out directly from the formulas. Every pixel and every counter must match.

## Use it from software

`software/sloppy.h` is a small driver in plain C, with the list of registers. A frame looks like this:

```c
sloppy_settings(m, 64, SLOPPY_FEWER_TRIANGLES | SLOPPY_COARSER_COLORS, 1);  /* 4 pixels */
sloppy_picture(m, back);
sloppy_draw(m, triangles, count);
sloppy_end(m);
while (!sloppy_done(m)) {}                /* or wait for the interrupt */
sloppy_show(m, back);
while (!sloppy_showing(m, back)) {}       /* now the other picture is free to draw in */
```

`make system` runs these same functions against the circuit, with random clocks, delays and slow
memory, and checks the picture in memory and every pixel sent to the screen.

At 100 MHz, with 4 textures, 1-clock colors and memory like a Kria's, `make screen` measures the
1008x672 picture of 51 rocks:

| Setting | Triangles | One frame | Frames a second |
| --- | --- | --- | --- |
| Exact | 65,280 | 65.2 ms | 15 |
| Both savings, 4 px | 38,400 | 32.0 ms | 31 |

(Times here are from before [the waiting was removed](#no-more-waiting), for one pixel per clock.) At 150 MHz, `make screen MHZ=150` gives 49.4 ms (20 a second) and
22.5 ms (44 a second). That is less than 1.5 times as fast, because memory answers no sooner.

## Vivado and the KV260

`timing.tcl` works in Vivado 2025.2. Aiming for 150 MHz, with textures and two pipes, at 1008x672, it found
**173.7 MHz for the machine** and 181.2 MHz for the screen side, by itself on a K26. `build.tcl`
built the whole KV260 design with recipes and eight cooks, with every signal in time at 150 MHz: up to 166.9 MHz for the
machine and 161.8 MHz for the screen side. **It has not run on a board yet.**

You need Vivado's free Standard edition, with *Zynq UltraScale+ MPSoCs* ticked in the installer (and
*Kria SOMs*, if it is listed). Open a terminal in this folder. On Linux, first run
`source <where Vivado is>/settings64.sh`; on Windows, use the *Vivado Tcl Shell* from the Start menu.

**1. How fast is it on a Kria?** No board needed.

```bash
vivado -mode batch -source vivado/timing.tcl
```

It ends with the top speed of the machine and of the screen side, and puts the details in
`build/vivado/timing.txt`. To change the settings, add pairs at the end, like
`-tclargs mhz 200 texture 0`. `mhz` is the speed to aim for; Vivado stops trying once it gets there.

**2. Build it for the board**, at a speed below what step 1 found:

```bash
vivado -mode batch -source vivado/build.tcl -tclargs mhz 100
```

This needs the KV260 board files, from *Tools > Vivado Store > Boards*. It makes
`build/vivado/sloppy.bit` for the chip and `sloppy.xsa` for software tools. How fast and how full it got is in
`build/vivado/build.txt`, also when it didn't fit. With recipes the chip is nearly full: that's
`-tclargs mhz 150 recipes 1`, and add `cooks 4` if it's too much. The registers are at
`0x80000000`, and pictures, triangles and textures must be in the first 2 GB of memory. Video leaves
through the chip's own DisplayPort circuit.

**3. Make the board's program.** This one needs *Vitis Embedded Development*, a separate tick in
the same free installer (about 35 GB):

```bash
vitis -s software/kv260/program.py
```

**4. Run it.** Give the board power, connect its micro-USB socket to the computer and a monitor to its
HDMI or DisplayPort socket, and open a serial terminal at 115200 baud on the board's console port. Then:

```bash
xsdb software/kv260/run.tcl
```

The program draws the rocks four ways, and in four styles if the chip has recipes, 20 frames each. It prints the real times next to the simulated
ones. It compares a checksum of every picture with the simulation, so it can tell whether the chip draws
exactly the right pixels. After that it switches between exact, sloppy and the styles every 4 seconds. If the colors
on the monitor are wrong, press `c` until the sky is orange-yellow, and the rocks are purple when it says `exact`. Nothing is
stored on the board.

`make demo` runs the drawing part in simulation, at 150 MHz, and `make demo RECIPES=1` with the styles too.
`make demo-parts` does each picture by itself, four at a time:

| Setting | Triangles | One frame | Frames a second |
| --- | --- | --- | --- |
| Exact | 65,280 | 22.4 ms | 45 |
| Fewer triangles, 4 px | 38,400 | 21.8 ms | 46 |
| Coarser colors, 4 px | 65,280 | 5.9 ms | 170 |
| Both, 4 px | 38,400 | 5.4 ms | 186 |
| Style: dither | 65,280 | 9.7 ms | 103 |
| Style: hatch | 65,280 | 8.7 ms | 116 |
| Style: halftone | 65,280 | 9.1 ms | 110 |
| Style: watercolor | 65,280 | 11.5 ms | 87 |

The program is in C, so its recipes are in [`software/demo_recipes.h`](software/demo_recipes.h) the way the machine reads them.
`make demo-recipes` makes that file again after a change in `engine/recipes.h`, and `make demo RECIPES=1` says if the file or a
checksum is out of date.

Step 3 works in Vitis 2025.2. **Step 4 has not been tried, because it needs a board.** The display setup
has only been run against a pretend monitor.

## Results

The field of rocks at 360x240. "Work" uses the simulator page's prices: 50 a triangle,
1 a pixel check, 60 a color, 2 a byte. Clocks are counted by the circuit while drawing,
with a color taking 1 clock or 60.

| Setting | Budget | Work | Work on the page | Picture error | Clocks, 1-clock colors | Clocks, 60-clock colors |
| --- | --- | --- | --- | --- | --- | --- |
| Exact | none | 100% | 100% | 0.20% | 100% | 100% |
| Fewer triangles | 1 px | 88% | 91% | 0.21% | 82% | 95% |
| | 2 px | 75% | 80% | 0.28% | 57% | 89% |
| | 4 px | 57% | 63% | 0.80% | 25% | 79% |
| Coarser shading | 1 px | 86% | 80% | 0.29% | 100% | 66% |
| | 2 px | 86% | 80% | 0.29% | 100% | 66% |
| | 4 px | 81% | 71% | 0.38% | 100% | 52% |
| Both | 1 px | 74% | 71% | 0.31% | 82% | 61% |
| | 2 px | 60% | 59% | 0.38% | 57% | 53% |
| | 4 px | 35% | 33% | 1.08% | 25% | 23% |
| Soft edges | 1 px | 327% | 396% | 0.19% | 215% | 340% |
| | 2 px | 667% | 750% | 0.42% | 217% | 715% |
| | 4 px | 1588% | 1666% | 0.98% | 235% | 1748% |

With 1-clock colors, triangle setup is the slowest stage, so coarser shading saves no time.

### Why the work differs from the page

- Pixels are checked 64 at a time, so small triangles cost more checks.
- Only visible pixels calculate colors. The page always shades in 2x2 groups, as real
  graphics cards do.

### At scale

Clocks for a whole frame, read-out included, with both savings on at 4 px. "Of 1 px" compares
with triangles reduced to 1 px, closer to what careful software already does.
Colors take 60 clocks, except in the last column.

| Picture | Rocks | Triangles in full | Clocks | Of 1 px | Picture error | Clocks, 1-clock colors |
| --- | --- | --- | --- | --- | --- | --- |
| 360x240 | 51 | 65,280 | 24% | 25% | 1.08% | 30% |
| 360x240 | 51 | 1,044,480 | 16% | 28% | 0.91% | 9% |
| 720x480 | 51 | 261,120 | 24% | 25% | 0.52% | 29% |
| 720x480 | 205 | 1,049,600 | 23% | 29% | 1.06% | 17% |
| 1008x672 | 51 | 65,280 | 22% | 22% | 0.29% | 82% |
| 1008x672 | 205 | 1,049,600 | 23% | 26% | 0.84% | 21% |
| 1008x672 | 810 | 4,147,200 | 20% | 28% | 1.55% | 12% |

The two savings cover for each other: big triangles leave little to drop but plenty of colors to
share, and tiny triangles the reverse. The weak case is big triangles with cheap colors, 82%.

### With real memory

The same settings on the machine with outside memory (`make memory`), against the exact picture at
the same memory speed. "Board" is about what a Kria's memory port gives at 100 MHz: 16 bytes a clock,
25 clocks away. The last column has an eighth of that, as when memory is shared with much else.

| Picture | Triangles in full | Color takes | Always fast | Board | A quarter | An eighth |
| --- | --- | --- | --- | --- | --- | --- |
| 360x240, 51 rocks | 65,280 | 60 clocks | 25% | 25% | 24% | 24% |
| 1008x672, 51 rocks | 65,280 | 60 clocks | 23% | 23% | 24% | 27% |
| 720x480, 205 rocks | 1,049,600 | 60 clocks | 23% | 23% | 19% | 17% |
| 1008x672, 810 rocks | 4,147,200 | 60 clocks | 18% | 18% | 14% | 12% |
| 360x240, 51 rocks | 65,280 | 1 clock | 30% | 30% | 27% | 27% |
| 1008x672, 51 rocks | 65,280 | 1 clock | 81% | 81% | 78% | 78% |
| 720x480, 205 rocks | 1,049,600 | 1 clock | 17% | 17% | 14% | 13% |
| 1008x672, 810 rocks | 4,147,200 | 1 clock | 12% | 12% | 9% | 8% |

Fewer triangles means less to read, sort and read again: the biggest scene moves 187 MB a frame drawn
exactly, 64 MB with triangles reduced to 1 px, and 14 MB with both savings at 4 px. Coarser shading
alone saves no memory traffic here, because every pixel is still written.

Compared with the 1 px triangles of careful software, both savings at 4 px take 23% to 29% of the
clocks at every memory speed, with 60-clock colors.

### With textures

Built with `TEXTURE=1`, each new color is multiplied by 1, 2 or 4 textures read from the same memory
(`make texture-scale`). Small triangles and coarser colors read smaller versions of a texture. Both
savings at 4 px, against the exact picture:

| Picture | Color takes | Textures | Always fast | Board | A quarter | An eighth |
| --- | --- | --- | --- | --- | --- | --- |
| 360x240, 51 rocks | 1 clock | 4 | 27% | 26% | 22% | 21% |
| 1008x672, 51 rocks | 1 clock | 4 | 53% | 49% | 39% | 37% |
| 720x480, 205 rocks | 1 clock | 4 | 17% | 17% | 13% | 12% |
| 1008x672, 810 rocks | 1 clock | 4 | 12% | 12% | 9% | 8% |
| 360x240, 51 rocks | 60 clocks | 4 | 25% | 24% | 23% | 22% |
| 1008x672, 51 rocks | 60 clocks | 4 | 24% | 24% | 26% | 29% |
| 720x480, 205 rocks | 60 clocks | 4 | 21% | 21% | 17% | 15% |
| 1008x672, 810 rocks | 60 clocks | 4 | 17% | 17% | 12% | 10% |

- Texture traffic falls to 10% to 15% of what the exact picture reads.
- The 1008x672 picture of 51 rocks with 1-clock colors, the weakest case, goes from 81% without
  textures to 73% with one and 49% with four.
- Against the 1 px triangles of careful software, with four textures, both savings take 20% to 53% of
  the clocks. With 60-clock colors it is 22% to 29%.
- The cost shows more. The average error goes from about 0.4% to 0.6% for the exact picture to 0.8% to
  1.9%, and up close the 4x4 blocks of color visibly blur the surface.

### Two layers are enough

Soft edges and [glass](#glass) use the see-through layers. When a pixel has one too many, the two closest in
depth merge: coverages add up, and the color comes from whichever covers more. Throwing away the
farthest, as this machine used to, lets background show through.

| Soft-edge picture error | 1 px | 2 px | 4 px |
| --- | --- | --- | --- |
| 8 layers, farthest thrown away | 0.18% | 0.49% | 1.38% |
| 2 layers, farthest thrown away | 1.51% | 3.83% | 7.72% |
| 2 layers, closest two merged | 0.19% | 0.42% | 0.98% |

## Doom

`make doom` runs the real game code of Doom ([doomgeneric](https://github.com/ozkl/doomgeneric)) with
the free levels of [Freedoom](https://freedoom.github.io). Instead of Doom's own way of drawing the
view, [`doom/card.c`](doom/card.c) lists it as triangles, and the simulated circuit draws them at
1008x672. The first frame's screen output is checked too. Neither the game nor the levels are part of this repository: the first run
downloads them into `build/`. `doom/card.c` works on Doom's insides, so it is under Doom's license, the
GPL (version 2 or later).

This needed three additions to the machine, chosen for each triangle in bytes that were spare (see
`texture_unit.v`): a texture of its own, correction for distance, and see-through texels.

At 150 MHz, with memory like a Kria's, six frames of each recorded game, every pixel checked. (These
times are from before the additions for Quake, and for one pixel per clock.)

| | Exact | Coarser colors, 4 px |
| --- | --- | --- |
| `demo1`, average (worst) | 16.4 ms (18.2) | 16.1 ms (17.8) |
| `demo3`, average (worst) | 15.2 ms (16.6) | 15.1 ms (16.4) |
| Colors worked out | 750,000 to 880,000 | 150,000 to 180,000 |

- **50 to 70 frames a second**: the slowest frame seen took 19.3 ms. Doom's world moves 35 times a second. This is drawing time only: the
  game and the listing of triangles run on the PC here, and take time on a board's processor too.
- **Being sloppy hardly helps.** It skips four colors out of five, but a Doom color takes a single
  clock. What's left is visiting every pixel, one per clock. It would take costlier colors,
  or more pixels per clock, for the savings to show. [Two per clock](#two-pixels-per-clock) and [less waiting](#no-more-waiting) came later.
- **It looks like Doom.** `DOOM_RUN='frames 6 skip 150 every 300 quick compare'` also lets Doom draw the same moments
  its own way. In 48 of them most differ by 2% to 5%, mainly from having more pixels.
- **Not the same:** when you're hurt or pick something up, Doom blends the whole screen towards red or
  yellow. The machine can only multiply colors, so dark places stay too dark. Shadowy monsters are
  just dark, and the inverted colors of invulnerability are missing.
- There is no sound, no keyboard and no version for the board yet: it plays the games recorded in the levels file.

## Quake

`make quake` does the same with Quake: its game code ([quakegeneric](https://github.com/erysdren/quakegeneric)),
the free levels of [LibreQuake](https://github.com/lavenderdotpet/LibreQuake), and
[`quake/card.c`](quake/card.c), which lists the view as triangles. As with Doom, neither is part of this
repository, and the files in `quake/` are under the game's license, the GPL.

Quake keeps light apart from textures, in small light maps that are stretched over the walls. The machine
now does too (`light_unit.v`), so each can be as sloppy as it likes:

- **Light of its own**, in color, blended smoothly between the light map's points and multiplied into
  whatever is drawn. With `SLOPPY_COARSER_LIGHT`, each 2x2, 4x4 or 8x8 block of pixels shares one look at the
  light map (from a budget of 1, 3 and 6 pixels), but every pixel still blends for its own place. So there
  are no visible squares.
- **Glowing texels**, for signs and flames that light doesn't change.

A walk through the fourth level at 150 MHz, 1008x672, with memory like a Kria's: six moments, every pixel checked,
one pixel per clock.

| | Average | Worst | Colors | Looks at light | Blocks read from memory |
| --- | --- | --- | --- | --- | --- |
| Exact | 20.1 ms | 22.2 ms | 850,000 to 1,060,000 | 800,000 to 980,000 | 17,000 to 34,000 |
| Coarser light, 8 px | 20.1 ms | 22.2 ms | the same | 17,000 to 19,000 | the same |
| Coarser colors and light, 4 px, things sharp | 20.0 ms | 22.1 ms | 110,000 to 260,000 | 58,000 to 68,000 | 1,600 to 3,600 |
| Soft edges, 4 px | 23.2 ms | 25.7 ms | 1,070,000 to 1,280,000 | 960,000 to 1,130,000 | 21,000 to 42,000 |

- **Coarser light can't be seen.** It takes 2% of the looks, and pictures differ from the exact ones by
  0.03% on average.
- **It saves no time here.** The exact version is nearly as cheap: neighbouring pixels mostly blend between
  the same four points, which `light_unit` keeps at hand. What's left is visiting every pixel, one per
  clock, as with Doom. Coarser colors do cut what is read from memory to about a tenth.
- **Sloppiness per object is a style.** `sharp` keeps monsters, the weapon and explosions fine
  (`SLOPPY_FINE`) in front of a coarse world.
- **It looks like Quake.** Most moments differ from Quake's own drawing by 1% to 3%, mainly from having more
  pixels, and by up to 8% when an explosion lights a scene or tints the screen. The newer levels'
  colored light is used too, which the original can't show.
- **Not the same:** the view doesn't sway under water, and tints when hurt are multiplied in, not mixed.
  There is no sound or keyboard. Quake also still draws each view its own way, to compare.

```bash
make quake QUAKE_RUN='frames 6 skip 60 every 150 quick'                     # answer key only: much faster
make quake QUAKE_RUN='frames 2 skip 30 colors light sharp budget 64'        # sloppy; budget is in 1/16 pixel
```

`build/quake/bench` lists its other options, and can run any of Quake's commands at set moments.

### Styles

What sloppiness looks like can be chosen, with `sloppy_style` and `sloppy_distance` in
[`software/sloppy.h`](software/sloppy.h). They change the picture, not the budget:

- **Smooth textures.** Every pixel blends the four texels around it. With coarser colors, a block shares the
  choice of the four instead of one color, so sloppiness turns into softness instead of squares.
- **Sloppier with distance.** Three depths decide from where on blocks may be 2x2, 4x4 and 8x8.
- **Flatten** reads textures up to three sizes smaller, which leaves broad areas of color.
- **Bands** make light fall in steps, like in a comic. The steps are in brightness, so the color stays.

Three moments of the same walk, one pixel per clock, every pixel checked:

| Style | Options for `build/quake/bench` | Average | Worst |
| --- | --- | --- | --- |
| Square texels, exact | | 19.7 ms | 20.9 ms |
| Square texels, coarser | `colors light sharp` | 19.6 ms | 20.8 ms |
| Smooth textures, exact | `smooth` | 25.4 ms | 26.5 ms |
| Sloppier with distance | `smooth colors light budget 100 far 700 400 200` | 21.3 ms | 22.3 ms |
| Painted, light in steps | `smooth colors light flatten 1 bands 6 sharp` | 19.9 ms | 21.1 ms |
| Watercolor, soft edges | `smooth colors light flatten 1 soft sharp` | 22.9 ms | 24.5 ms |

**Ink, wobble and paper** (`sloppy_ink`, `sloppy_wobble`, `sloppy_paper`) came later, and cost no drawing time:

- **Ink** draws outlines where something stands in front of something farther away, and where the surface's
  number changes. That number is up to the program: 4 bits in each triangle (`SLOPPY_SURFACE`). For Quake it says
  which way a wall faces, so rooms get lines in their corners. Lines can be any color, and thicker nearby.
- **Wobble** moves every corner along a smooth wave, by up to about 3 pixels. Corners in the same place move together, so
  triangles stay joined. Changing the phase a few times a second looks like every frame was drawn by hand. Where a corner
  touches the middle of another triangle's edge, a strong wobble does show dots of background. In Quake, 6 or less looks fine.
- **Paper** fades everything but the ink towards a color, and presses a grain into the picture that stays in place.

| Look | Options for `build/quake/bench` |
| --- | --- |
| Outlines | `smooth ink` |
| Pen on paper | `smooth ink colors light flatten 2 bands 6 thick 900 fade 6 paper 3 pen 302010 wobble 5` |
| Chalk | `smooth ink pen e8e0d0 thick 900 colors light flatten 2 bands 6` |
| Blueprint | `smooth ink pen f0f0f0 fade 5 sheet 183060 thick 900 paper 2 flatten 3 colors light` |

**Here sloppiness does save time**: smooth textures cost 29% when exact, and next to nothing when blocks share.
An exact pixel often needs four new texels, one per clock. A block needs them once.

## Quake III

`make quake3 RECIPES=1` runs the real engine ([ioquake3](https://github.com/ioquake/ioq3)) with the free game [OpenArena](http://openarena.ws), and
plays a recorded match. Neither is part of this repository. `quake3/host.c` is under the engine's license, the GPL.

Doom and Quake each got a drawing program of their own. Quake III's renderer runs as it is: it asks for OpenGL, and [`gl/card.c`](gl/card.c) is a small one for this
machine, as cards had in 1997. That file doesn't know about Quake III's code, so other old OpenGL programs could start from it. It has only the calls Quake III makes.

- **It collects before it draws.** OpenGL draws a wall several times over: the picture, then the light, then a glow. The machine wants each pixel once. So the driver
  waits until the same triangles stop coming, and works out what they come to: one solid triangle with a light map, and see-through layers in front.
- **Smoke, blood and writing** are layers with a recipe of four steps, which a block of pixels shares. Lamps, flames and clouds only add light, and need none.
- **It can be checked.** With `compare`, the driver also draws everything exactly as OpenGL says, slowly. The machine's pictures are 1.3% to 2.3% from that,
  and about 2% to 3% at the sloppiest.
- **Not the same:** a wall's third texture, usually a fine grain, only counts with its average color. Things can't be multiplied by a color through glass, only made darker.
  There are no mirrors, sound, keyboard or network.

```bash
make quake3 RECIPES=1 QUAKE3_RUN='frames 4 skip 200 every 100 quick compare'      # answer key only
make quake3 RECIPES=1 QUAKE3_RUN='frames 1 skip 365 sloppy light'                 # the circuit; options are in sim/game.h
```

## Three games, exact and sloppy

`make benchmark` plays ten seconds of each game at three settings, and puts videos side by side in `build/pictures-benchmark`: Doom's own recording, a scripted walk to a
temple in Quake, and a fight on a bridge in Quake III. The circuit draws ten moments of each at 150 MHz, 1008x672, with two pixels per clock and recipes, and every pixel is checked. For the videos, the answer key draws all 300 frames.
Times are the machine's alone, without the game's own work on a processor.

| | | Average | Worst | A second | Colors looked up | Lights | Texture blocks read | Away from exact |
|---|---|---|---|---|---|---|---|---|
| Doom | Exact | 4.5 ms | 6.2 ms | 220 | 856,000 | 0 | 9,432 | 0.0% |
| Doom | Gentle: 1 pixel, 2x2 colors | 4.3 ms | 6.1 ms | 230 | 317,000 | 0 | 2,664 | 2.6% |
| Doom | Sloppy: 4 pixels, 4x4 colors | 4.3 ms | 6.1 ms | 234 | 179,000 | 0 | 1,262 | 3.7% |
| Quake | Exact | 6.2 ms | 7.5 ms | 161 | 1,117,000 | 535,000 | 19,936 | 0.0% |
| Quake | Gentle: 1 pixel, 2x2 colors | 5.8 ms | 7.0 ms | 172 | 596,000 | 141,000 | 7,676 | 3.8% |
| Quake | Sloppy: 4 pixels, 4x4 colors | 5.7 ms | 6.9 ms | 175 | 460,000 | 39,000 | 5,208 | 5.5% |
| Quake III | Exact | 21.1 ms | 28.4 ms | 47 | 1,939,000 | 846,000 | 87,038 | 0.0% |
| Quake III | Gentle: 1 pixel, 2x2 colors | 17.3 ms | 21.6 ms | 58 | 640,000 | 242,000 | 29,906 | 1.3% |
| Quake III | Sloppy: 4 pixels, 4x4 colors | 16.6 ms | 20.6 ms | 60 | 293,000 | 77,000 | 18,372 | 1.6% |

- **It saves 21% of the time in Quake III, and 5% to 8% in the others.** A look at a color from a texture is one the circuit has room for anyway: it visits every pixel at the same pace, whether it needs a
  new color or not. A recipe is different, because the cooks have to work for it, so there sharing pays.
- **It saves memory traffic everywhere:** 7.5 times less in Doom, 3.8 in Quake and 4.7 in Quake III. That only becomes time where memory is what everything waits for: a slower
  one, or more of these machines sharing one. Neither has been measured.
- **Smoke was what took the time.** Its recipe first ran for every pixel, at every setting, and sloppiness saved 6%. Now its steps are all under `every block`. When there's nothing for each pixel, the pixels
  of a block are all alike, and only the first goes to the kitchen: the others take its ticket, or its color. The slowest moment went from 27.1 to 20.6 ms, of which moving the steps alone gave 4.6.
  It costs about 170 logic cells, by Yosys' count, and any recipe can use it. What's left is mostly visiting every pixel of every puff.
- **How it looks depends on the textures.** Doom's things are small pictures of few pixels, and turn into blocks (`sharp` keeps such things fine in Quake). Quake III, with soft textures and dark light, hardly changes. Status bars and messages are always exact, but numbers that float in the world, such as points, turn into blocks too.

## Your own models

`engine/` is a starting point for an engine written in C++ that uses GLB files:

```
make view MODEL=thing.glb LOOK=pen                          # a picture at once, no circuit
make view MODEL=thing.glb LOOK=chalk RUN="frames 60 spin 6" # a turn around it, with its animation
make glb  MODEL=thing.glb LOOK=pen                          # the circuit draws it, every pixel checked
```

The looks are `plain`, `outlines`, `pen`, `comic`, `chalk` and `blueprint`, and `RUN` can change
them: `budget`, `wobble`, `flatten`, `grain`, `fade`, `ink`, `paper`, `crease` and more (run
`build/glb/preview` by itself for the list). `make view` needs only a C++ compiler and `curl`, `make glb`
also Verilator. Without `MODEL` they fetch a sample fox. Pictures go to `build/pictures-view` and
`build/pictures-glb`.

| File | What it does | Needs |
|---|---|---|
| `scene.h`, `scene.cpp` | meshes, images, matrices and a camera in; the machine's list of triangles out | `sloppy.h` |
| `squeeze.h` | makes textures an eighth of the size, see [Squeezed textures](#squeezed-textures) | |
| `looks.h` | the looks, and the settings for one | `scene.h` |
| `glb.h`, `glb.cpp` | loads GLB and glTF files, and moves them | [cgltf](https://github.com/jkuhlmann/cgltf), [stb_image](https://github.com/nothings/stb) (fetched) |
| `fire.h` | a fire with sparks and smoke, see [Blending](#blending) | `scene.h` |
| `grade.h` | Oklab, color grades and the table for them, see [Colors](#colors-and-grading) | |
| `preview.cpp`, `viewer.h` | `make view` | the answer key in `sim/` |

An engine with a loader of its own only needs the first two files and `squeeze.h`. The processor does what a graphics
card's vertex step would: move, light and cut the triangles. Outlines need a number for each surface, and
`number_surfaces` finds those: triangles that meet at less than 35 degrees belong together, and
surfaces that touch get different numbers.

These took this long on the circuit at 150 MHz (1008x672, two frames each):

| Model | Triangles | Look | ms |
|---|---|---|---|
| Fox | 576 | plain | 4.2 |
| Lantern | 5394 | outlines | 4.5 |
| Milk truck | 3624 | pen | 4.8 |
| Milk truck, from up close | 3624 | pen | 5.9 |
| Boom box | 6036 | comic | 4.9 |
| Avocado | 682 | chalk | 4.1 |
| Walking man | 4672 | blueprint | 4.4 |

Most of that is the picture itself, not the model: an almost empty one takes 3.8 ms.

What it can't show: images that are clearer in some places than in others (they get one opacity), reflections in glass,
shapes that morph, and compressed GLB files (Draco,
meshopt, KTX2, WebP). Images are stored as squares of at most 1024. `make view` says what it left out of a file.

`make test-engine` checks `scene.cpp` against rays: 291 stretched, turned and mirrored boxes seen from inside, where
nothing may show through and the images must be in the right place.

The samples are from Khronos's [glTF-Sample-Assets](https://github.com/KhronosGroup/glTF-Sample-Assets), and aren't
part of this repository. The milk truck and the walking man are by Cesium (CC BY 4.0), the fox is by PixelMannen (CC0), with
animation by tomkranis and conversion by @AsoboStudio and @scurest (both CC BY 4.0); the lantern, boom box and avocado are Microsoft's (CC0).

## Glass

A triangle can be glass: `SLOPPY_GLASS(opacity)` in its `how`, or `material.opacity` in `engine/`, says how much of
what's behind it is hidden. **Nothing has to be sorted.** Each pixel already kept two see-through layers in order of depth, for
soft edges, and glass uses the same two. All looks, images and light work on it. GLB files that say `BLEND` or have
transmission come out as glass.

| | How it blends |
|---|---|
| Soft edges | They add up: two halves of a pixel make a whole one |
| Glass | It multiplies: behind two panes that each hide half, a quarter is left |

- **Up to two panes in front of something are right,** in any order: `make test-engine` finds no color more than 1.7 of 255 off.
- **With more, the two that are closest together become one.** That loses nothing, unless another pane turns out to be in between them later: see [Blending](#blending). Random stacks
  of up to six panes in random colors are 0.9 of 255 off on average, and 1.8 with soft edges on. Before, when one of the two colors was kept, it was 7.0 and 5.8.
- **Glass has hard edges,** even with soft edges on, or every seam between a pane's triangles would show as a line.
- **With soft edges on, only one pane is sure to be right.** The seams of the solid triangles behind it need layers as well.
- **Glass has no outlines,** but lines behind it show through.

On the circuit at 150 MHz, with every pixel checked: a vase of flowers takes 8.1 ms (14,036 triangles, plain), a candle in a glass 7.7 ms
from close by, and a broken window 4.6 ms. Solid scenes take as long as before. It needs about 1% more logic (23,600
LUT4 and 67,300 registers for two pipes, as Yosys counts), 6 more multipliers and no more memory. The clock speed hasn't been measured
again with it.

The candle and the window are by Eric Chadwick for Wayfair (CC BY 4.0). The vase is by Eric Chadwick, with flowers by Rico Cilliers (CC0).

### Blending

Fire adds light and hides nothing, and smoke is thicker in some places than in others. For that, a see-through layer isn't a color and an opacity, but *what it adds* and *how much it hides*:

| | It adds | It hides |
|---|---|---|
| Glass | its color times its opacity | its opacity |
| Fire, sparks, glows: `SLOPPY_ADD(strength)` | its color | nothing |
| Smoke, and anything a recipe wants: `SLOPPY_MIX(strength)` | what the recipe says, in `out.xyz` | what the recipe says, in `out.w` |
| Dark marks | nothing | how dark they are |

Two of those layers can be made into one of the same kind, and nothing is lost: it adds what the near one adds, and what's left of what the far one adds. It's still wrong if something later turns out to be
in between the two. Things that only add light don't mind that either, so any number of them is right, in any order.

`make blending` compares it with as many layers as it takes, for random things in random order. How far off colors are, of 255 on average, with two layers a pixel:

| | 2 things | 4 | 8 | 16 |
|---|---|---|---|---|
| Glass and smoke, with the rule before that: the color of whichever hides more | 0.7 | 19.2 | 37.4 | 52.1 |
| Glass and smoke | 0.0 | 1.4 | 6.5 | 11.5 |
| Only added light | 0.0 | 0.0 | 0.0 | 0.0 |
| Fire in smoke | 0.0 | 0.9 | 7.2 | 16.7 |

Random order is the worst case. `make effects MODEL=build/models/Lantern.glb` draws a fire with sparks and smoke, 102 sprites that nobody sorted, and is 0.06 off on average, with 1 pixel in 1,000 off by more than 8.

```
make glb RECIPES=1 MODEL=build/models/Lantern.glb RUN="fire 1 color 1 backdrop 1a2030"     # the circuit draws the fire
```

On the circuit at 150 MHz, 1008x672, with every pixel checked, the lantern takes 4.1 ms, and with the fire 12.2 ms. That's 644,000 see-through pixels, and 277,000 times two layers became one.

- **In memory** a layer is one bit larger: whether its color is what it adds, or a soft edge's. That fits in the blocks there are. Glass's color is multiplied right after its light, see `share_of.v`.
- **Colors from recipes have to be there** before they can be multiplied and added up, so see-through pixels with recipes wait for them, as those with `kill` do. That was slow at first, 23.1 ms for the fire: a
  pixel only looked for its color once it was first in line, five clocks each. Now the next eight are fetched ahead, which made it 13.5 ms. The rest is from flames and sparks doing without a recipe, which only smoke needs.
- **Logic:** about 1,500 LUTs and 14 multipliers more for the whole machine, as Yosys counts for this chip. It hasn't been through Vivado yet.
- **What it can't do:** tinted glass that colors what's behind it, because a layer hides red, green and blue alike. And a layer from the soft edge of something solid still goes by the old rule.

## Shadows

```
make view MODEL=thing.glb LOOK=pen RUN="ground f0f0f0 tilt 25"
```

A shadow is the model once more, flattened onto the ground along the light and drawn as black glass. In `engine/`:

```
sloppy::Ground ground;                         // a point on it, which way is up, and where it ends, if it does
scene.draw(floor, floor_material, place);      // the ground itself is a mesh like any other
scene.shadow(mesh, material, model_matrix, ground);
scene.draw(mesh, material, model_matrix);      // in any order
```

Flattened triangles overlap, and glass would get darker with every one. So the circuit has one new rule: `SLOPPY_SHADOW(opacity)` is
glass that a pixel has only once. Where a second one lands, the darker of the two stays. The rest is up to
`scene.shadow`: it leaves out what's under the ground, cuts the shadow off where the ground ends, keeps the holes of cutout images,
makes the shadows of glass lighter, and works out from the light how dark they are (or set `scene.light.shadow`). With a look that
wobbles, set `scene.sway = sloppy::sway_of(look)`, or the ground pokes through.

**Only flat ground gets these.** Things don't shade each other or themselves: [full shadows](#full-shadows) do that, but need the scene drawn twice. These have hard edges, and each takes one of a pixel's two
see-through layers, so behind two panes of glass it's approximate.

With a square of ground and a shadow, on the circuit at 150 MHz, every pixel checked:

| Model | Look | ms |
|---|---|---|
| Fox | plain | 6.1 (4.1 without ground and shadow) |
| Lantern | comic | 6.4 |
| Walking man | outlines | 6.8 |
| Milk truck | pen | 8.0 |
| Flowers in glass vases | plain | 13.9 |

`make test-engine` compares 550 random shadows with rays from the ground to the light. The rule adds about 1% more logic (23,900 LUT4 and 67,500
registers for two pipes), and 4 more memory blocks.

## Shine

Metal shows what's around it in its own color. Paint and plastic show it on top of theirs, much fainter. Both keep their own
image. In `engine/`:

```
int chrome = scene.add_shine(0.05f, true);     // how rough, 0 to 1, and whether it's metal; once, for all chrome
material.shine = chrome;
```

What's around is a picture made once: a sky, a bright horizon, the ground (`sloppy::Surroundings`), and the sun where `scene.light` has it. The
rougher the thing, the more blurred the picture. It stays put in the world, so highlights move as they should when the camera
or the thing turns. It isn't the scene itself: things don't see each other.

**In the circuit** this is the light map's path, which already read a second image and multiplied the color by it. New are a place on that
image for each corner, separate from the texture's, and adding instead of multiplying, for gloss. See `sloppy_shine` in
`software/sloppy.h`. A triangle has either a light map or shine. Where on the picture a pixel looks is blended straight from the corners, without the
correction for distance. `make test-engine` compares metal balls with rays: 1.2 to 1.4 of 255 off on average.

On the circuit at 150 MHz, every pixel checked:

| Model | Triangles | With shine | Without |
|---|---|---|---|
| Boom box, plain | 6,036 | 5.4 ms | 5.1 ms |
| Toy car on a cloth, plain, close by | 108,936 | 39.5 ms | 39.5 ms |

The car takes long because of its many triangles, not its shine.

- **A triangle is all metal or not at all,** and has one roughness. The GLB loader splits a model along that, so where an image changes from one to the other,
  the edges of triangles can show faintly.
- **Glass gets gloss too, but faint,** as it's see-through like the rest of the pane.
- It adds about 1% more logic (24,200 LUT4 and 68,900 registers for two pipes), 12 multipliers and 3 memory blocks.

The toy car is by Guido Odendahl and Eric Chadwick (CC0).

## Bumps

Dents, seams and wood grain that aren't in the shape, from an ordinary normal map. In `engine/`:

```
int carved = scene.add_bumps(normal_map, w, h, image);     // lies on that image, or on just a color without one
material.bumps = carved;
```

A normal map says for each texel which way the surface leans. Normally a card turns that, the light and the eye into the same
directions for every pixel and works out the light there. Here the program works out three things for each corner, once: the light on it, and
how much lighter it would get by leaning a bit to the right or a bit up on the image. The machine blends the last two
between the corners, multiplies them by how far the texel leans, and that's the change in light: two small multiplications a pixel.
It takes the light's shape for a straight line, so very steep bumps come out a bit wrong.

**In the circuit** this is the light map's path again. New are smaller versions of its image, so that bumps don't
flicker far away, and those multiplications. See `sloppy_bumps` in `software/sloppy.h`. `make test-engine` compares wavy sheets, turned and
mirrored every way, with the real light: 4.8 of 255 off on average, and 15 without bumps.

On the circuit at 150 MHz, every pixel checked:

| Model | Triangles | With bumps | Without |
|---|---|---|---|
| Corset, plain | 18,324 | 9.5 ms | 7.4 ms |
| Corset, plain, close by | 18,324 | 8.0 ms | 7.2 ms |
| Damaged helmet, plain | 15,452 | 7.1 ms | 7.1 ms |

The time goes to looking up bumps where there is a new texel for every pixel: the light's path reads four texels one by one, and the
texture's reads them all at once. A larger cache made no difference.

- **A triangle has a light map, shine or bumps, one of them.** Metal with bumps still reflects, but worked out at its corners, so less
  sharply. Gloss with bumps can't show on black, as it's multiplied by the image. So the GLB loader keeps sharp shine where most of
  a surface is flat, and gives up its bumps.
- **Bumps throw no shadows** and the outline of a thing stays as it is.
- It adds about 1% more logic (24,500 LUT4 and 69,700 registers for two pipes), 4 multipliers and 2 memory blocks.

The corset is by Microsoft and UX3D (CC0). The damaged helmet is by theblueturtle_ (CC BY-NC) and ctxwing (CC BY).

## Full shadows

Shadows of anything on anything: a handle on its own box, a car on the cloth below it.

```
make view MODEL=thing.glb LOOK=pen RUN="ground f0f0f0 tilt 25 shadows 3"        # 0 for hard edges, up to 7 for very soft ones
```

The machine draws the scene twice. First as the sun sees it, into a picture that keeps depths instead of colors: that's the map.
Then the real picture. When a pixel of that leaves the machine, it looks up its own place on the map. If something there is nearer the sun, it's in
shadow. In `engine/`:

```
uint32_t map = scene.set_aside(sloppy_picture_bytes(machine));            // once
scene.begin_map(middle, radius);                                          // shadows fall from and on what's in this ball
scene.cast(mesh, material, model_matrix);                                 // everything that throws one
sloppy::apply_map(machine, scene, map);    sloppy_draw(...); sloppy_end(machine);            // wait until it's done
scene.begin(camera); scene.draw(mesh, material, model_matrix);            // the picture, as always
sloppy::apply(machine, look, ...); sloppy::apply_shadows(machine, scene, map); sloppy_draw(...);
```

If neither the sun nor the things in its light move, the same map will do for the next picture too.

- **Only pixels that end up in the picture look at the map**, once each, however many triangles were drawn there.
- **Soft edges are sloppy on purpose.** Normally a card reads the map many times for each pixel. Here the four pixels of each 2x2 square look a bit to
  four different sides, and each pixel takes the average with its neighbours. So there are five steps from light to dark, which show
  as bands when the edge is very soft.
- **A shadow takes away only the sun's part of the light.** Each corner says how much that is, 0 to 31 in 32, in 15 bits of a triangle that were free. What
  glows, and outlines, stay as they are.
- **Glass throws no shadow and gets none**, but what's behind it does. Bumps throw none either.
- **The map is as large as the picture**, so a large ball means coarse shadows with jagged edges. There is one sun and one map.
- What nearly touches can lose a bit of its shadow, as surfaces move a little away from the sun on the map. Without that, they would shade themselves.

On the circuit at 150 MHz, every pixel of both the map and the picture checked:

| Model | Triangles | Look | Full shadows | Of which the map | Only on the ground |
|---|---|---|---|---|---|
| Fox | 576 | pen | 7.5 ms | 2.5 ms | 5.0 ms |
| Walking man | 4,672 | comic | 8.4 ms | 3.2 ms | 5.9 ms |
| Lantern | 5,394 | plain | 8.9 ms | 3.1 ms | 6.3 ms |
| Boom box | 6,036 | plain | 9.8 ms | 3.6 ms | 7.5 ms |
| Damaged helmet | 15,452 | plain | 14.0 ms | 5.6 ms | 11.4 ms |
| Corset | 18,324 | plain | 15.3 ms | 5.6 ms | 12.6 ms |
| Toy car, without ground | 108,936 | plain | 67.4 ms | 26.5 ms | none: 40.9 ms |

What shadows cost is the drawing of the map. Looking things up in it is as good as free: the rest takes no longer than with shadows on the ground
only, or for the car none. So for a sun and things that stand still they cost nothing extra.

`make test-engine` compares 60 scenes of boxes floating every which way with rays to the sun. Of 1.65 million pixels, 20 were wrong, where boxes go through
each other. It leaves out the edges of shadows, by a few of the map's pixels. Shadows add about 16% more logic (28,300 LUT4 and 78,500 registers for two pipes), 38 multipliers and
46 memory blocks.

## Colors and grading

```
make view MODEL=thing.glb RUN="ground 6080c0 shadows 3 exposure 1.8 color 3"        # or make glb, for the circuit
```

`color` goes up in steps:

1. **Colors brighter than white are kept until the end.** Cutting red, green and blue off at 255, each by itself, turns a fox in strong light
   yellow. So they have 10 bits on the chip, where 510 is white, and at the end what's too bright is squeezed in without changing its hue.
2. **Light is added right.** A screen's numbers aren't amounts of light: they can be multiplied as if they were, but not added. So `Light::added_right`
   adds the sun to the rest of the light before turning the sum into such a number, once for each corner. The machine goes by squares, which are close to
   amounts of light: it blends glass and soft edges as squares and takes the root at the end, and darkens shadows by the root of what's left of the light.
3. **And it's graded in [Oklab](https://bottosson.github.io/posts/oklab)**: `chroma`, `contrast`, `lift` and `turn-hue FROM,BY,WIDTH`. Without those it's a sample grade.

In `engine/`:

```
scene.wide = scene.light.added_right = true;
uint32_t table = scene.set_aside(SLOPPY_TABLE_BYTES);                     // once
sloppy::write_table(scene.memory(table), grade);                          // when the grade changes
sloppy::apply(machine, look, ...); sloppy::apply_colors(machine, scene, table);        // each frame
```

The grade is a table: a grid of 17x17x17 colors, with the color to show for each, and a blend of the closest four in between. So it can be anything that depends on
nothing but a pixel's color. For a grade of your own, set `Grade::own` in `engine/grade.h`: it gets lightness, a and b, once for each of the 4,913 points.
The machine reads the table from memory, 20 KB, at the start of every frame. So several can wait in memory, and another one is just another address.
Ink and paper aren't graded, so they have just the colors a look asks for. The rest is, also glass and shadows.

**It costs no time that shows.** On the circuit at 150 MHz, every pixel checked:

| Model | Look | With `color 3` | Without |
|---|---|---|---|
| Fox | plain, full shadows | 8.0 ms | 8.0 ms |
| Boom box | plain, full shadows | 10.0 ms | 10.0 ms |
| Milk truck | comic | 6.8 ms | 6.8 ms |
| Toy car, 104,180 triangles | plain, full shadows | 71.8 ms | 71.8 ms |

- **Sloppy where it's cheap to be:** gloss should be added as the root of two squares. It's the most of four simple sums instead, about 3% off at most, and takes no multipliers.
- **The table is sloppy too.** This is how far it is from working out every pixel, on whole pictures with the sample grade, in steps of 255. The machine has 17 points:

| Picture | 17 points: average | 99% within | 33 points: average | 99% within |
|---|---|---|---|---|
| Toy car | 1.1 | 8 | 0.2 | 2 |
| Fox | 0.8 | 13 | 0.2 | 4 |
| Milk truck | 2.4 | 13 | 0.9 | 5 |
| Boom box | 0.8 | 2 | 0.1 | 1 |

- Single pixels are up to 43 off, or 36 with 33 points.
- Textures are still blended, and made smaller, by the screen's numbers.
- It adds about 18% more logic (33,300 LUT4 and 88,300 registers for two pipes), 42 multipliers and 27 memory blocks, 16 of them for the table.

`make test-engine` checks Oklab against its author's numbers, that a grade that does nothing changes nothing, that squeezing colors in turns no hue by more than 0.1 degrees,
and half of the scenes with shadows from a map with light added right.

## Two pixels per clock

In Doom and Quake the time went into visiting pixels, one per clock. So now two pixel pipes work side by
side. The 8x8 tiles of the picture alternate between them like the squares of a chessboard, so they never
touch the same pixel, and the picture stays exactly the same.

| 1008x672 at 150 MHz, average | One pipe | Two pipes |
| --- | --- | --- |
| Quake, square texels, exact | 19.7 ms | 13.3 ms |
| Quake, smooth textures, exact | 25.4 ms | 16.5 ms |
| Quake, sloppier with distance | 21.3 ms | 14.2 ms |
| Quake, painted, light in steps | 19.9 ms | 13.3 ms |
| 65,280 tiny triangles, exact | 49.4 ms | 52.9 ms |
| 38,400 tiny triangles, coarser colors, 4 px | 22.5 ms | 22.6 ms |

- **Why not twice as fast?** Because the machine waited a lot. That's what the next step is about.
- **Tiny triangles gained nothing.** Most lie in a single tile, so one pipe had nothing to do. Each pipe also has a
  texture cache of its own, so some blocks are read from memory twice (about 1.5 times as many in Quake).

## No more waiting

A count of what the machine did in each clock of a Quake frame showed that most of them were spent waiting:
39% on sending finished squares out while nothing was drawn, and 36% on letting one triangle leave the pipes
before the next came in. With tiny triangles that second part was about 80%.

- **Triangles follow each other closely.** Up to 16 can be in the pipes at once (32 [by now](#faster-small-triangles)). Every stage looks up the numbers of
  its own pixel's triangle in a small table. A tile waits only if it has a pixel in common with one that's still in the
  pipe, and neighbours in a mesh don't.
- **The next square is drawn while the last one goes out**, so there are two memories for a square.
- **Two pixels per clock go out too.**

| 1008x672 at 150 MHz, two pipes, average | Before | After | Frames a second then |
| --- | --- | --- | --- |
| Quake, square texels, exact | 13.3 ms | 5.6 ms | 177 |
| Quake, smooth textures, exact | 16.5 ms | 9.8 ms | 102 |
| Quake, sloppier with distance | 14.2 ms | 7.2 ms | 138 |
| Quake, painted, light in steps | 13.3 ms | 6.0 ms | 167 |
| Doom, exact, first recorded game | 12.9 ms | 5.3 ms | 189 |
| 65,280 tiny triangles, exact | 52.9 ms | 37.2 ms | 27 |
| 38,400 tiny triangles, coarser colors, 4 px | 22.6 ms | 12.0 ms | 83 |

This is drawing time only. The games themselves run on the PC here.

- **Sloppiness now pays in full.** With smooth textures, the painted look takes 39% less time than the exact one. Before,
  the waiting hid most of that.
- **What it costs**, on a Lattice ECP5: 168 memory blocks instead of 120, mostly the second memory for each
  square, 68,000 registers instead of 59,000, and 196 multipliers instead of 187.

## Textures without the queue

Counting again showed two different holdups. The rocks, with four textures each, waited for memory: both pipes read the
same blocks, and forgot them too soon. Smooth textures waited for the cache, which gave one texel per clock.

- **A shared store.** Everything that reads textures or light now shares 128 KB behind the small caches. Replaying
  the recorded lookups through different designs in software showed that half of that helps the rocks hardly at all.
- **Up to four texels at once.** The four around a pixel are mostly in the same 4x4 block, so one lookup is
  enough, instead of four. On average it takes about one and a half.

| 1008x672 at 150 MHz, average | Before | After | Frames a second |
| --- | --- | --- | --- |
| Quake, square texels, exact | 5.6 ms | 5.3 ms | 189 |
| Quake, smooth textures, exact | 9.8 ms | 6.6 ms | 152 |
| Quake, sloppier with distance | 7.2 ms | 6.2 ms | 161 |
| Quake, painted, light in steps | 6.0 ms | 6.0 ms | 167 |
| 65,280 tiny triangles, exact | 37.2 ms | 30.1 ms | 33 |
| 38,400 tiny triangles, coarser colors, 4 px | 12.0 ms | 11.1 ms | 90 |
| Blocks a smooth Quake frame reads from memory | 41,000 to 57,000 | 5,700 to 8,900 | |

**Being exact got cheaper than being sloppy did.** Smooth exact Quake now takes only 10% longer than the painted look. What
sloppiness still saves is memory traffic, about three quarters of it, which counts when memory is slow or shared.

## Faster small triangles

With small triangles, nearly all time went into getting each one ready. A count for the toy car, 104,180 triangles: 43 clocks each
for dividing, one bit at a time, 9 for the last one to get out of the way, and 8 for sorting, as that wrote a copy of every triangle to memory.

- **Dividing with a table.** Every triangle needs a division for its area, and for soft edges three more and three square roots. Now a
  table of 512 entries and one multiplication do each, with a new one every clock. So one divider and one root serve all of them,
  and a triangle can start every 4 clocks. That is sloppy, but hardly: it's off by less than 2 in a million. In five pictures, at most 0.008%
  of the pixels changed at all, nearly all of them by 1 or 2 of 255.
- **The next triangle's tiles follow right behind the last one's.** 32 triangles can be in the pixel pipes, not 16.
- **Sorting writes addresses, not triangles**: 4 bytes instead of 64, collected on the chip until there are 16. The room it needs in memory
  went from 64 MB to 4 MB. For software one thing changes: leave the triangles as they are until the frame is done.
- **Bumps and shine take one lookup for most pixels, not four**, and their cache is 16 KB per pipe instead of 4. With the rest out of the way,
  that was what the toy car waited for.

| 1008x672 at 150 MHz | Triangles | Before | After |
| --- | --- | --- | --- |
| Toy car, plain, full shadows | 104,180 | 71.8 ms | 24.8 ms |
| Corset, plain, full shadows | 18,324 | 15.4 ms | 9.9 ms |
| Damaged helmet, plain, full shadows | 15,452 | 14.1 ms | 9.9 ms |
| Boom box, plain, full shadows | 6,036 | 10.0 ms | 8.5 ms |
| Walking man, comic, full shadows | 4,672 | 8.4 ms | 7.2 ms |
| Milk truck, comic | 3,606 | 6.8 ms | 5.8 ms |
| Fox, plain, full shadows | 576 | 8.0 ms | 7.9 ms |
| Tiny rocks, exact | 65,280 | 30.1 ms | 23.4 ms |
| Tiny rocks, coarser colors, 4 px | 38,400 | 11.1 ms | 5.9 ms |
| Quake, first recorded game | | 5.5 ms | 4.7 ms |

Tables further up are from before this. The toy car reads about 8 MB of textures a frame, which the next part brings down.

## Squeezed textures

A texture can now be stored at an eighth of its size. Every 4x4 texels are two colors, and 2 bits per texel pick one of them or something in
between: 8 bytes instead of 64. It's the format that graphics cards call BC1 or DXT1, so textures made for those work as well.
That is sloppy in color: 4x4 texels only get four shades on one line between two colors.

- **They stay squeezed in the shared store**, and are unpacked on the way out (`unsqueeze.v`). So its 128 KB hold eight times as much, and one read
  from memory brings eight blocks. The small caches in front of it didn't have to change, only the addresses they ask for.
- **Glow fits in too.** In a block of the second kind everything glows except the first choice, so a thin bright line
  can have something dark next to it. A texture with both glow and holes isn't squeezed.
- **Bumps are squeezed the same way.** A more exact format with twice the bytes looked hardly better.
- What things reflect isn't squeezed, and neither are images of up to 128 texels wide, which fit in the store as they are.

The engine does it by itself (`squeeze` in `scene.h`; `squeeze 0` in `RUN` turns it off). For software of your own there is
`sloppy_squeezed` in `sloppy.h`, and `Squeezer::block` in `squeeze.h` makes the blocks. The machine still reads uncompressed ones too.

All with full shadows and Oklab colors, at 1008x672 and 150 MHz. The slow memory gives 16 bytes every 4 clocks instead of every clock:

| | Textures read a frame | Time | With slow memory |
| --- | --- | --- | --- |
| Toy car | 8.34 -> 2.04 MB | 24.9 -> 24.7 ms | 65.0 -> 56.7 ms |
| Damaged helmet | 2.14 -> 0.78 MB | 9.8 -> 9.8 ms | 23.6 -> 21.7 ms |
| Corset | 1.88 -> 0.31 MB | 9.9 -> 9.9 ms | 20.5 -> 18.5 ms |
| Boom box | 0.97 -> 0.34 MB | 8.5 -> 8.5 ms | 18.4 -> 17.6 ms |

- **It saves memory traffic, not time**, as long as memory is fast: the machine wasn't waiting for it. With slow memory it's 4% to 13% faster. The
  rest of the traffic is the picture, the shadow map and the triangles.
- **It hardly shows.** In eight models with a plain look, about 0.5% of the pixels or fewer are off by more than 8 of 255. Very close to the boom box, with
  a color grade, it's 1.7%, and the edge of its glowing button gets a little jagged. In the milk truck's comic
  look it's 1.5%, because light and color go in steps there, and a small difference can end up on the other side of one.
- What's left for the helmet is mostly what it reflects.

## Where the time goes

The toy car's 24.7 ms at this point, counted clock by clock. Within the drawing, every clock of one of the two pixel pipes counts for one reason:

| | ms |
| --- | --- |
| Shadow map: sorting | 1.9 |
| Shadow map: drawing | 2.5 |
| Shadow map: waiting until the last square has gone to memory | 2.0 |
| Picture: sorting | 3.0 |
| Picture: testing pixels, one every clock | 5.9 |
| Picture: no tile, as the walker can't get rid of one for the other pipe | 3.1 |
| Picture: no tile for other reasons, or getting one ready | 3.3 |
| Picture: a tile waits until an earlier one with the same pixels has its colors | 1.4 |
| Picture: stopped, because the pixels before it wait for their colors | 1.2 |
| Picture: the rest | 0.4 |

Then the same frame with one thing out of the way at a time, in simulation only:

| | Toy car | Damaged helmet |
| --- | --- | --- |
| As it is | 24.7 ms | 9.8 ms |
| Memory that answers at once | 23.9 ms | 9.6 ms |
| Tiles never wait for an earlier one's colors (some pixels are wrong then) | 23.9 ms | 9.7 ms |
| Longer queues, 128 triangles and 64 tiles in the pipes | 23.6 ms | 9.7 ms |
| Small caches 16 to 32 times as large | 22.6 ms | 9.6 ms |
| The last three together | 20.7 ms | 9.4 ms |

So the pixel pipes have no single holdup, and even all of that saves only 4 ms. The two plain ones were elsewhere:

- **Sorting took 4.9 ms because it read too much.** It got all 64 bytes of a triangle, 4 clocks each, and used 12 of them. Now it reads just
  the first 16, and takes 2.9 ms.
- **The shadow map left at two pixels per clock**, however little was on it. The wait for that was 2.0 ms here, and 2.1 of the helmet's 9.8 ms. Now
  it has a way out of its own (`map_out.v`), without blending, lines and colors, at four pixels per clock. That's all the
  memory port can take. For that, even and odd columns have a memory each. Only solid things are on a map now: glass and soft edges leave nothing there.

| 1008x672 at 150 MHz | Before | After | Slow memory, before | after |
| --- | --- | --- | --- | --- |
| Toy car, plain, full shadows | 24.7 ms | 21.6 ms | 56.7 ms | 43.2 ms |
| Damaged helmet, plain, full shadows | 9.8 ms | 8.5 ms | 21.7 ms | 20.4 ms |
| Corset, plain, full shadows | 9.9 ms | 8.6 ms | | |
| Boom box, plain, full shadows | 8.5 ms | 7.3 ms | | |
| Fox, plain, full shadows | 7.9 ms | 6.7 ms | | |
| Lantern, pen, full shadows | 7.2 ms | 5.9 ms | | |
| Walking man, comic, full shadows | 7.2 ms | 5.9 ms | | |

Without shadows, only models with many triangles gain. Sorting now makes a request to memory for each triangle. The simulated memory
takes those without a break, but a real port may allow fewer at a time, and then it would gain less.

## Recipes

This branch, `shaders`, tries out what the machine could do if a small program worked out each pixel's color, in place of the fixed texture, light, shine and bumps.
`main` stays with the fixed ones. The answer key (`sim/recipe.h`) runs the programs, one whole number at a time. **[A circuit](#the-kitchen) does the same**,
and a machine built with `RECIPES=1` [has it](#recipes-on-the-machine).

A recipe is text, and [`engine/recipe.h`](engine/recipe.h) has all of the language: 16 kinds of steps, 8 registers of four numbers, up to four images. It can have two parts:

```
define normal in0
define sunward c0
every block                         ; once for each block of pixels that share a color
  dp3.sat r1.w, normal, sunward
  mad r1.xyz, c1, r1.w, c2          ; the sun's light, and what comes from everywhere
every pixel                         ; and this for each pixel
  tex r0, uv, image0
  mul r0.xyz, r0, color
  mul out.xyz, r0, r1
```

`every block` is where the error budget comes in: the blocks are the ones that coarser colors already use, so a larger budget means that part runs less often.

```bash
make view MODEL=build/models/ToyCar.glb LOOK=plain RUN="recipe everything zoom 3 color 1"
```

`recipe` takes `everything`, `sloppier`, `hatched` or a file with your own. In a program it's `Scene::add_recipe`, and `Material.recipe` says who gets it, with three more images and
20 numbers for each material. Numbers only go from -32 to 32, so something like a pattern across the screen has to take what's after the point first. From the engine a recipe also gets the normal, both directions of the image and the direction to the eye, all blended between the corners.

**Do they look like the fixed ones?** `as-recipes 1` turns everything the circuit does by itself into recipes. On eight models with smooth textures, at most
0.02% of a picture's pixels change by more than 8 of 255. There's one real difference: the circuit cuts colors off at white before the light comes, and recipes don't. Looks with
flat colors, such as comic, don't have their bands yet.

| The machine's own | Steps |
| --- | --- |
| Texture and corner colors | 2 |
| with metal shine | 4 |
| with gloss | 4, or 8 when light is added right |
| with bumps | 6 |
| holes, glow | 1 and 3 more |

**What's new:** `everything` has bumps, reflections that are sharp or blurred, and how rough and metal it is, all from pixel to pixel. The circuit can have only bumps or
reflections, and metal only for a whole triangle. `sloppier` is the same, but works out light and reflections once for each block. `hatched` is a pen drawing that hatches where it's dark.

| 1008x672, budget of 4 pixels | `everything` | `sloppier` | Pixels that differ by more than 8 of 255 | `hatched`, without blocks |
| --- | --- | --- | --- | --- |
| Toy car | 20.7 million steps | 7.7 | 1.6% | 13.3 |
| Damaged helmet | 7.3 | 2.3 | 9.7% | 4.7 |
| Corset | 6.2 | 1.9 | 1.8% | 4.0 |
| Water bottle | 6.7 | 1.9 | 4.8% | 4.3 |

`everything` takes 31 steps for each pixel, and `sloppier` 9 to 12. For both, `metal_numbers` prepares the material's numbers, which saves steps. The helmet shows what sharing costs: fine bumps in something that reflects get blocky.

`make test-recipes` checks the text's mistakes, 140,000 random steps against floating point, blocks, and 240 triangles as the circuit does them and as recipes. It also
checks on 20,000 random recipes that a better order of the steps never changes what comes out.

### Styles for models and games

The looks in `STYLES` in [`engine/recipes.h`](engine/recipes.h) don't care where the light comes from. `style_recipe` puts a beginning in front that works out a surface's color and the light on it: from the sun and
bumps for a model, from the corners' colors for Doom, or from light maps for Quake. The style does the rest:

- `halftone` prints dots in rows, larger where it's darker.
- `watercolor` has a few washes on white paper, with more paint along their edges and in the paper's dents.
- `dither` has only two colors, and patterns of dots between them.
- `etched` is the same, but the pattern is calculated instead of looked up, and its dots lie on slanted lines.
- `hatch` is `hatched`, but goes by all the light there is.
- `worn` is paint that has come off, with rust around bare metal that reflects. It needs to know which way a surface faces, so it's only for models.
- `plain` is just the light, to compare with.

```bash
make view MODEL=build/models/ToyCar.glb LOOK=outlines RUN="recipe worn zoom 3 color 1"
make quake RECIPES=1 QUAKE_RUN="frames 2 every 170 smooth ink share style dither"
make doom RECIPES=1 DOOM_RUN="frames 2 skip 210 every 450 share style watercolor"
```

**The games' own code hasn't changed.** They still list triangles for the machine without recipes, and [`sim/restyle.h`](sim/restyle.h) turns that list into one with recipes before it's drawn. Status bars and messages stay as they are.
`lit` and `brighter` are percentages for the light and the textures. In style `plain`, Quake looks as it does without recipes: 1.6 of 255 off on average, and 0.07% of the pixels by more than 8.

**Neighbours can share the light.** What changes slowly from pixel to pixel is in a style's `every block` part: the light, watercolor's washes, and what `worn`'s bare metal reflects. 2x2 pixels do that once
between them, and the surface itself stays as sharp as ever. That's `share` for the games, and a budget of 1 or more for a model. Doom's light needs no lookup, so there only watercolor shares anything:
the others would get slower. In Quake that changes colors by 0.3 of 255 on average, and in watercolor by 1.3, where the edges of the washes get a bit jagged.

Milliseconds for a frame, 1008x672 at 150 MHz with eight cooks, every pixel by itself and then with sharing. All pixels are the same as the answer key's:

| | without | `plain` | `etched` | `hatch` | `halftone` | `dither` | `watercolor` | `worn` |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Quake | 5.2 | 10.4, 7.9 | 10.7, 9.6 | 12.8, 11.6 | 13.9, 12.6 | 15.7, 12.8 | 21.5, 14.6 | |
| Doom, the slower of two | 5.0 | 8.6 | 9.9 | 11.4 | 12.2 | 12.0 | 17.8, 15.3 | |
| Lantern | | | 4.2, 4.0 | 4.2, 4.1 | 4.3, 4.2 | 4.4, 4.2 | 4.8, 4.4 | 5.5, 5.1 |
| Toy car, close up | | | not measured, 18.8 | 21.8, 20.5 | 22.4, 21.2 | 25.0, 22.1 | 31.7, 26.0 | 41.8, 36.8 |

So with sharing, both games stay above 65 pictures a second in all of them.

### The kitchen

`rtl/kitchen.v` is the circuit: eight small processors, the cooks, and one texture reader for all of them.

- **A cook** starts one step every clock, for four numbers at once. A step takes 14 clocks, so a cook has up to 32 pixels and blocks in hand and goes from one to the next. One that
  waits for a texture holds nobody up. If the next steps don't need a result, the recipe says so (`hurry_recipe` works that out), and they follow after 5 clocks.
  `sort_recipe` puts the steps in the order where that happens most.
- **Blocks** get a place at a cook of their own as soon as their first pixel comes. The block's pixels line up at the same cook, and read what it worked out.
  They wait outside until the block's last step has begun, so that they don't take up places at the cook.
- **The texture reader** blends four texels every clock, from a 16 KB cache. It asks for what's missing before it's needed, and puts it away while others still read.
- **Colors come out in the order the pixels went in,** whichever cook is done first.

These are the times to color all of a frame's pixels, with a budget of 4 pixels, 1008x672, 150 MHz and memory like a Kria's. Every pixel is the same as the answer key's:

| | `everything` | `sloppier` | `hatched` |
| --- | --- | --- | --- |
| Toy car | 26.0 ms | 12.7 ms | 14.1 ms |
| Damaged helmet | 7.7 | 3.2 | |
| Corset | 6.1 | 2.5 | |
| Water bottle | 6.3 | 2.6 | |

- **Sharing work between pixels makes coloring 2.0 to 2.4 times as fast.** It was 1.8 to 1.9 times before pixels waited outside for their blocks.
- **What limits it:** on the bottle, `everything` reads four textures for each pixel, and the one reader does one a clock. It's busy 92% of the time. On the toy car it's memory: a fifth or more of its
  lookups miss the cache, and its small triangles use up the 64 places for triangles.
- **These times are for colors alone.** For whole frames see below.
- **Size,** as Yosys counts for a Kria's chip: about 48,000 LUTs, 41,000 registers, 70 multipliers and 88 of its 144 memory blocks. That's as much again as the rest of the machine, so whether both fit is open.
  The kitchen would make the fixed light, shine and bumps unnecessary.
- **Clock:** on a Lattice ECP5, a cook by itself reaches about 104 MHz and the texture reader 105. The machine's own texture unit reaches 101 there, and it's part of what Vivado says works at 173.7 on a Kria. The logic between them was only
  estimated, without placing it, and comes out about the same. It takes Vivado to know.

`make test-kitchen` checks 100 rounds of random recipes, triangles, blocks and pauses against the answer key. A model is timed like this:

```bash
make build/kitchen-3/bench && build/kitchen-3/bench build/models/ToyCar.glb build plain zoom 3 turn 60 tilt 25 color 1 budget 4 recipe sloppier
```

### Recipes on the machine

A pixel is in the kitchen for hundreds of clocks. If its pixel pipe waited, nothing else could be drawn at that place in the meantime. But the machine never looks at a color while it draws: it sorts
layers by depth, and only mixes them when the picture goes out. So the pipe leaves a **ticket** where the color goes, a number, and goes on. On the way out, tickets are turned into colors.

- **`pantry.v`** reads a triangle's corners, its material and its recipe before its first pixel needs them. Up to 64 triangles, 16 materials and 512 steps are there at once. It almost never holds
  anybody up: on the water bottle, a pipe waited for it in about 1 of 6,000 clocks.
- **Two kinds of pixels wait for their color after all:** those of a recipe with `kill`, because what's behind them depends on it, and those for which there's no ticket left.
- **Shadow maps skip recipes,** they only need depth. So something that a recipe cuts holes into with `kill` throws a shadow without holes. Holes from a texture still work.
- A machine without `RECIPES=1` is the same as before.

Whole frames, 1008x672 at 150 MHz with a budget of 4 pixels, and every pixel is the same as the answer key's:

| | Built-in, colors shared between pixels | Built-in, every pixel by itself | `everything` | `sloppier` | `hatched` |
| --- | --- | --- | --- | --- | --- |
| Toy car | 12.9 ms | 17.0 ms | 30.6 ms | 19.9 ms | 20.4 ms |
| Damaged helmet | 5.1 | 6.0 | 11.3 | 6.8 | |
| Corset | 4.5 | 5.4 | 9.4 | 6.1 | |
| Water bottle | 4.2 | 4.7 | 9.1 | 5.7 | |

- **What to compare:** `everything` works out every pixel by itself. `sloppier` shares the light and still reads the main texture for each pixel, so it looks sharper than the first column, where whole colors are shared.
- **A program takes 1.7 to 1.9 times as long as the same effects built in,** and only 1.1 to 1.2 times as long when it shares the light between pixels.
- **A frame takes longer than its colors.** The machine goes square by square. Where there's only paper, it goes at the speed of writing the picture, and
  the kitchen has nothing to do. With `sloppier` it's completely empty for about half of the time on the bottle, helmet and corset, so a faster kitchen wouldn't help those much.
- **It fits on a Kria, and runs at up to 168.5 MHz** with eight cooks, says Vivado's `timing.tcl` with `-tclargs recipes 1` when it aims for 150. So the times above are within reach. It uses 82% of the
  logic, 94% of the small memory blocks, 81% of the large ones and 25% of the multipliers, and 99% of the chip's logic groups have something in them. So there's little room for more.
- **The design for the whole board fits too,** at up to 166.9 MHz: see [step 2](#vivado-and-the-kv260). Everything around the machine takes only 2,300 of the 117,120 lookup tables and no memory blocks, which
  makes 84% of the logic. The slowest paths are single wires across the chip, not calculations.
- By itself, the machine's slowest path is a single wire across the chip, from where pixels enter the kitchen to a cook. Right behind it is the
  decision which cook gets the next block.
- With four cooks (`cooks 4`) the machine is smaller. Frames take 1.3 to 1.5 times as long with `everything`, but only 1.2 times with `sloppier`.

```bash
make glb RECIPES=1 MODEL=build/models/ToyCar.glb LOOK=plain RUN="recipe sloppier zoom 3 color 1 budget 4"
make recipes FRAMES=20                    # random triangles, some of them with random recipes, on a small machine with few tickets
make -B recipes FRAMES=20 COOKS_LOG=1     # and with two cooks: slow colors find other mistakes
```

`sloppy_has_recipes` in `software/sloppy.h` says whether a machine has them.

## How big, and how fast

As Yosys counts it for a Lattice ECP5, the whole machine with textures at 1008x672:

| | Registers | Logic cells (LUT4) | Multipliers | Memory blocks (18 Kbit) |
| --- | --- | --- | --- | --- |
| One pipe, before the slimming | 46,600 | 18,700 | 113 | 126 |
| One pipe, after the slimming | 43,100 | 15,100 | 126 | 199 |
| Two pipes, before the slimming | 68,000 | 26,100 | 196 | 168 |
| Two pipes, after the slimming | 66,500 | 23,400 | 216 | 243 |
| Two pipes, with glass, shine, bumps, shadows and colors | 88,300 | 33,300 | 318 | 325 |
| Two pipes, with faster small triangles | 89,400 | 38,700 | 315 | 343 |
| Two pipes, with squeezed textures | 90,600 | 39,500 | 315 | 343 |
| Two pipes, now, with less to sort and quicker shadow maps | 91,600 | 40,800 | 315 | 347 |

It got smaller although it does more, because the 64 pixel testers no longer each step three 33-bit numbers. One
set steps for all of them, and a tester keeps three signs. That took out 6,000 registers, and two signals that had to
reach 6,300 places in one clock. Triangle setup lost a similar one, with 2,400 places. The memory went into the shared store.

**On a Kria's chip it runs at up to 173.7 MHz** with two pipes and everything up to the faster small triangles, says Vivado's `timing.tcl` when it aims for
150. So the 150 MHz that all times above assume is within reach. That was without recipes; [with them](#recipes-on-the-machine) it's 168.5. Vivado stops trying at its goal, so the limit may be higher.
That is the machine by itself, without recipes.
Before glass, shine, bumps, shadows, colors and faster small triangles it was 172.8 MHz, so those cost no speed.

The ECP5 is too small for it: two pipes don't fit, and with one the open tools don't manage to connect all the wires.

## In Vortex

[`vortex/`](vortex/README.md) adds coarser shading to the Vortex open-source GPU, in both its Verilog
and its C++ simulator, and measures it with a real shader program.

## Limits

- **Not run on a chip yet.** It has only been simulated. Yosys estimates that at 360x240 it needs
  about 25,000 LUTs, 60 multipliers and 43 of the 64 UltraRAM blocks in an AMD Kria K26.
- **The "Board" columns assume 100 MHz.** Vivado says the whole KV260 design works at 150 MHz, and the
  machine by itself at 166. Both are from before the additions for Doom and Quake. On a Lattice ECP5,
  from two random starts, `tiled_machine` with textures reaches 104 and 109 MHz with those for Doom,
  against 100 and 110 before them. Without textures it reached 106 and 117 before them.
- **On its own, `sloppy_machine` fits only small pictures.** 720x480 needs 47 million bits, twice what
  the Kria chip has. `tiled_machine` needed 17 of the chip's 144 memory blocks at 1008x672, before it had two memories for each square, at the cost
  of about 20% more clocks.
- **Textures are simple.** They are square, and smoothed within one size, not between sizes. Before the additions for Doom and Quake, the whole system with textures needed about
  31,000 LUTs, 79 multipliers and 29 of the 144 memory blocks, by Yosys's estimate.
- **Connected in simulation only.** The board design builds in Vivado, but has not run on a
  board, and there is no Linux driver yet. The video has no HDMI encoder: it is plain colors and sync signals, which a board's
  video output has to take from there. Drawing and the screen each have a memory port here; on a board
  both share one memory, which this doesn't model.
- **The background is one color.** Anything richer has to be drawn as triangles behind the rest.
- **Colors are simple.** Each is a blend of the three corner colors, without the page's fine
  rock texture, which makes coarser shading look better than it would on detailed surfaces.
- **Corners arrive ready to draw.** Moving objects and the camera is software's job. The
  machine picks the version of each object, and software sends its triangles.
- **Corners must be within 2,048 pixels of the picture's top-left corner.** There is no clipping.
