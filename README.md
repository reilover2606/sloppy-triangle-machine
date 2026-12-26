# sloppy-triangle-machine

A graphics card in Verilog that is allowed to be wrong by a few pixels. It draws
triangles exactly, or saves work by staying within an error budget measured in
pixels.

```
corners -> triangle_setup -> queue -> tile_walker -> pixel_pipe -> memory -> scan_out -> picture
                                     (8x8 testers)
```

| File in `rtl/` | What it does |
| --- | --- |
| `sloppy_machine.v` | The whole machine: settings, memory, frame control, counters |
| `lod_select.v` | Triangle budget: picks an object's simplest version within the budget, without dividing |
| `triangle_setup.v` | Edge values, bounding box, back-face removal, dividers |
| `serial_recip.v`, `serial_sqrt.v` | One-bit-per-clock divider and square root |
| `tile_walker.v`, `tester_grid.v`, `pixel_tester.v` | 64 pixel testers that step through a triangle 8x8 pixels at a time |
| `pixel_pipe.v` | Depth test, color, coarser shading, soft edges |
| `layer_insert.v` | Keeps a pixel's see-through layers sorted, nearest first |
| `scan_out.v` | Blends the layers and sends the picture out |
| `sync_fifo.v`, `pixel_ram.v` | Queue and memory |

## Run it

Needs Verilator, a C++17 compiler and Node.js. Tested with Verilator 5.020.

```bash
make test    # random triangles in every mode
make scene   # the simulator page's rocks, with pictures in build/pictures
make lint
```

`make test FRAMES=5000 SEED=7` runs longer. `make scene LAYERS=4` changes how many
see-through layers each pixel keeps (at least 2).

Every frame also goes through `sim/golden.h`, a whole-number answer key that works
each pixel out directly from the formulas. Every pixel and every counter must match.

## Results

The field of rocks at 360x240. "Work" uses the simulator page's prices: 50 a triangle,
1 a pixel check, 60 a color, 2 a byte. Clocks are counted by the circuit while drawing,
with a color taking 1 clock or 60.

| Setting | Budget | Work | Work on the page | Picture error | Clocks, 1-clock colors | Clocks, 60-clock colors |
| --- | --- | --- | --- | --- | --- | --- |
| Exact | none | 100% | 100% | 0.20% | 100% | 100% |
| Fewer triangles | 1 px | 88% | 91% | 0.21% | 80% | 94% |
| | 2 px | 75% | 80% | 0.28% | 55% | 88% |
| | 4 px | 57% | 63% | 0.80% | 21% | 80% |
| Coarser shading | 1 px | 86% | 80% | 0.29% | 100% | 64% |
| | 2 px | 86% | 80% | 0.29% | 100% | 64% |
| | 4 px | 81% | 71% | 0.38% | 100% | 50% |
| Both | 1 px | 74% | 71% | 0.31% | 80% | 58% |
| | 2 px | 60% | 59% | 0.38% | 55% | 50% |
| | 4 px | 35% | 33% | 1.08% | 21% | 21% |
| Soft edges | 1 px | 327% | 396% | 0.18% | 184% | 325% |
| | 2 px | 667% | 750% | 0.49% | 185% | 721% |
| | 4 px | 1588% | 1666% | 1.38% | 187% | 1816% |

With 1-clock colors, triangle setup is the slowest stage, so coarser shading saves no time.

### Why the work differs from the page

- Pixels are checked 64 at a time, so small triangles cost more checks.
- Only visible pixels calculate colors. The page always shades in 2x2 groups, as real
  graphics cards do.

## In Vortex

[`vortex/`](vortex/README.md) adds coarser shading to the Vortex open-source GPU, in both its Verilog
and its C++ simulator, and measures it with a real shader program.

## Limits

- **Not built for a chip yet.** It has only been simulated. Some stages do several
  multiplications in one clock, so expect to add pipeline stages before it runs fast.
- **Layer memory is large.** Eight layers for every pixel is about 33 million bits at
  360x240, more than most FPGAs hold. It would have to move to outside memory.
- **Layers run out.** When a pixel has more than eight, the farthest is lost. That happened
  to 21% of soft-edge layers at 1 px and 69% at 4 px, where background shows through the far
  rocks.
- **Colors are simple.** Each is a blend of the three corner colors, without the page's fine
  rock texture, which makes coarser shading look better than it would on detailed surfaces.
- **Corners arrive ready to draw.** Moving objects and the camera is software's job. The
  machine picks the version of each object, and software sends its triangles.
- **Corners must be within 2,048 pixels of the picture's top-left corner.** There is no clipping.
