# sloppy-triangle-machine

A graphics card in Verilog that is allowed to be wrong by a few pixels. It draws
triangles exactly, or saves work by staying within an error budget measured in
pixels.

```
corners -> triangle_setup -> queue -> tile_walker -> pixel_pipe -> memory -> scan_out -> picture
                                     (8x8 testers)
```

With outside memory, the same machine draws the picture one 64x64 square at a time:

```
triangles in memory -> sorter -> a list per square, in memory
    -> square_reader -> sloppy_machine (one square) -> pixel_writer -> picture in memory
```

| File in `rtl/` | What it does |
| --- | --- |
| `tiled_machine.v` | The machine with outside memory, behind one 128-bit AXI4 port |
| `list_reader.v`, `sorter.v`, `square_reader.v`, `pixel_writer.v` | Its stages |
| `texture_unit.v` | Reads textures through a 32 KB cache, multiplies them into the colors |
| `read_share.v` | Lets textures and triangles share the memory port |
| `record_reader.v`, `burst_writer.v` | The reading and writing halves of the memory port |
| `sloppy_machine.v` | The whole machine: settings, memory, frame control, counters |
| `lod_select.v` | Triangle budget: picks an object's simplest version within the budget, without dividing |
| `triangle_front.v`, `triangle_setup.v` | Bounding box and back-face removal, then edge values and dividers |
| `serial_recip.v`, `serial_sqrt.v` | One-bit-per-clock divider and square root |
| `tile_walker.v`, `tester_grid.v`, `pixel_tester.v` | 64 pixel testers that step through a triangle 8x8 pixels at a time |
| `pixel_pipe.v` | Depth test, color, coarser shading, soft edges |
| `edge_share.v`, `edge_ramp.v`, `mix3.v` | The pixel pipe's arithmetic, in short steps |
| `layer_insert.v` | Keeps a pixel's see-through layers sorted, and merges two when there are too many |
| `scan_out.v`, `blend_layer.v` | Blends the layers and sends the picture out, a pixel per clock |
| `sync_fifo.v`, `pixel_ram.v`, `delay.v` | Queue, memory and delay line |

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
make lint
make timing  # clock speed on a Lattice ECP5; needs Yosys and nextpnr, and is slow
```

`make test FRAMES=5000 SEED=7` runs longer. `make scene LAYERS=4` changes how many
see-through layers each pixel keeps (2 unless you say otherwise).

Every frame also goes through `sim/golden.h`, a whole-number answer key that works
each pixel out directly from the formulas. Every pixel and every counter must match.

## Results

The field of rocks at 360x240. "Work" uses the simulator page's prices: 50 a triangle,
1 a pixel check, 60 a color, 2 a byte. Clocks are counted by the circuit while drawing,
with a color taking 1 clock or 60.

| Setting | Budget | Work | Work on the page | Picture error | Clocks, 1-clock colors | Clocks, 60-clock colors |
| --- | --- | --- | --- | --- | --- | --- |
| Exact | none | 100% | 100% | 0.20% | 100% | 100% |
| Fewer triangles | 1 px | 88% | 91% | 0.21% | 81% | 95% |
| | 2 px | 75% | 80% | 0.28% | 57% | 89% |
| | 4 px | 57% | 63% | 0.80% | 24% | 79% |
| Coarser shading | 1 px | 86% | 80% | 0.29% | 100% | 66% |
| | 2 px | 86% | 80% | 0.29% | 100% | 66% |
| | 4 px | 81% | 71% | 0.38% | 100% | 52% |
| Both | 1 px | 74% | 71% | 0.31% | 81% | 60% |
| | 2 px | 60% | 59% | 0.38% | 57% | 53% |
| | 4 px | 35% | 33% | 1.08% | 24% | 23% |
| Soft edges | 1 px | 327% | 396% | 0.19% | 210% | 342% |
| | 2 px | 667% | 750% | 0.42% | 212% | 721% |
| | 4 px | 1588% | 1666% | 0.98% | 229% | 1768% |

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
| 360x240 | 51 | 65,280 | 24% | 25% | 1.08% | 29% |
| 360x240 | 51 | 1,044,480 | 16% | 28% | 0.91% | 8% |
| 720x480 | 51 | 261,120 | 24% | 25% | 0.52% | 29% |
| 720x480 | 205 | 1,049,600 | 23% | 29% | 1.06% | 17% |
| 1008x672 | 51 | 65,280 | 22% | 22% | 0.29% | 81% |
| 1008x672 | 205 | 1,049,600 | 23% | 26% | 0.84% | 21% |
| 1008x672 | 810 | 4,147,200 | 20% | 28% | 1.55% | 12% |

The two savings cover for each other: big triangles leave little to drop but plenty of colors to
share, and tiny triangles the reverse. The weak case is big triangles with cheap colors, 81%.

### With real memory

The same settings on the machine with outside memory (`make memory`), against the exact picture at
the same memory speed. "Board" is about what a Kria's memory port gives at 100 MHz: 16 bytes a clock,
25 clocks away. The last column has an eighth of that, as when memory is shared with much else.

| Picture | Triangles in full | Color takes | Always fast | Board | A quarter | An eighth |
| --- | --- | --- | --- | --- | --- | --- |
| 360x240, 51 rocks | 65,280 | 60 clocks | 25% | 25% | 24% | 24% |
| 1008x672, 51 rocks | 65,280 | 60 clocks | 23% | 23% | 24% | 27% |
| 720x480, 205 rocks | 1,049,600 | 60 clocks | 23% | 23% | 19% | 17% |
| 1008x672, 810 rocks | 4,147,200 | 60 clocks | 19% | 18% | 14% | 12% |
| 360x240, 51 rocks | 65,280 | 1 clock | 30% | 30% | 27% | 27% |
| 1008x672, 51 rocks | 65,280 | 1 clock | 81% | 81% | 78% | 78% |
| 720x480, 205 rocks | 1,049,600 | 1 clock | 17% | 17% | 14% | 13% |
| 1008x672, 810 rocks | 4,147,200 | 1 clock | 11% | 11% | 9% | 8% |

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
| 360x240, 51 rocks | 1 clock | 4 | 27% | 26% | 21% | 20% |
| 1008x672, 51 rocks | 1 clock | 4 | 52% | 49% | 39% | 37% |
| 720x480, 205 rocks | 1 clock | 4 | 17% | 17% | 13% | 12% |
| 1008x672, 810 rocks | 1 clock | 4 | 11% | 12% | 9% | 8% |
| 360x240, 51 rocks | 60 clocks | 4 | 25% | 24% | 23% | 22% |
| 1008x672, 51 rocks | 60 clocks | 4 | 24% | 24% | 26% | 29% |
| 720x480, 205 rocks | 60 clocks | 4 | 21% | 21% | 17% | 15% |
| 1008x672, 810 rocks | 60 clocks | 4 | 17% | 17% | 12% | 10% |

- Texture traffic falls to 10% to 15% of what the exact picture reads.
- The 1008x672 picture of 51 rocks with 1-clock colors, the weakest case, goes from 81% without
  textures to 72% with one and 49% with four.
- Against the 1 px triangles of careful software, with four textures, both savings take 20% to 49% of
  the clocks. With 60-clock colors it is 22% to 29%.
- The cost shows more. The average error goes from about 0.4% to 0.6% for the exact picture to 0.8% to
  1.9%, and up close the 4x4 blocks of color visibly blur the surface.

### Two layers are enough

Only soft edges use the see-through layers. When a pixel has one too many, the two closest in
depth merge: coverages add up, and the color comes from whichever covers more. Throwing away the
farthest, as this machine used to, lets background show through.

| Soft-edge picture error | 1 px | 2 px | 4 px |
| --- | --- | --- | --- |
| 8 layers, farthest thrown away | 0.18% | 0.49% | 1.38% |
| 2 layers, farthest thrown away | 1.51% | 3.83% | 7.72% |
| 2 layers, closest two merged | 0.19% | 0.42% | 0.98% |

## In Vortex

[`vortex/`](vortex/README.md) adds coarser shading to the Vortex open-source GPU, in both its Verilog
and its C++ simulator, and measures it with a real shader program.

## Limits

- **Not run on a chip yet.** It has only been simulated. Yosys estimates that at 360x240 it needs
  about 25,000 LUTs, 60 multipliers and 43 of the 64 UltraRAM blocks in an AMD Kria K26. Define
  `ULTRARAM` when building for AMD chips.
- **Clock speed is known only for a different chip.** On a Lattice ECP5, placed and routed at 64x48,
  `sloppy_machine` reaches about 103 MHz. The design before it was split into short steps reached
  35 MHz. `tiled_machine` at 1008x672 reaches only 76 MHz, held back by the table of lists in
  `sorter.v`. With textures it hasn't been timed. The "Board" columns assume 100 MHz.
  A Kria board needs its own run in Vivado.
- **On its own, `sloppy_machine` fits only small pictures.** 720x480 needs 47 million bits, twice what
  the Kria chip has. `tiled_machine` needs 17 of the chip's 144 memory blocks at 1008x672, at the cost
  of about 20% more clocks.
- **Textures are simple.** Each is 1024x1024, uncompressed, and read one texel at a time without
  smoothing. All rocks share the same four. They are stretched flat across each triangle, without
  correcting for distance, which only suits small triangles. With textures the machine needs about
  29,000 LUTs, 72 multipliers and 27 of the 144 memory blocks, by Yosys's estimate.
- **Not connected to a processor or a screen yet.** Triangles and pictures are in memory where a
  processor can reach them, but starting a frame still takes a few signals of its own.
- **Colors are simple.** Each is a blend of the three corner colors, without the page's fine
  rock texture, which makes coarser shading look better than it would on detailed surfaces.
- **Corners arrive ready to draw.** Moving objects and the camera is software's job. The
  machine picks the version of each object, and software sends its triangles.
- **Corners must be within 2,048 pixels of the picture's top-left corner.** There is no clipping.
