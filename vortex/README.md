# Coarser shading in Vortex

`coarse-shading.patch` teaches [Vortex](https://github.com/vortexgpgpu/vortex)'s C++
simulator, SimX, to calculate one color per 2x2 block of pixels. It applies to Vortex commit
`17f0a2d160cd8ff811a83ee816272fe622dc2703`.

## How it works

Vortex already launches pixels in groups of four, and with 4x anti-aliasing each of the four
carries four coverage bits. Coarse shading uses those bits differently: each of the four stands
for a 2x2 block, and its bits say which real pixels of that block the triangle covers. The
launch message keeps its size.

Blocks are merged after coverage and early depth testing, so both stay exact for every pixel.
The shader program calculates one color, then writes it to each covered pixel.

| Changed | What for |
| --- | --- |
| `VX_types.toml` | New setting, `VX_DCR_RASTER_SHADE_RATE`: 0 is normal, 1 is 2x2 |
| `sim/simx/raster/` | Merges each 4x4 block's four quads into one |
| `sw/kernel/include/vx_graphics.h` | `vx_frag_coarse_x` and `vx_frag_coarse_y` for shaders |
| `tests/graphics/gfx_coarse/` | The rocks, drawn both ways and compared |

## Results

One core, 4 warps, 4 threads, 360x240. The shader calculates the simulator page's rock texture
for real, so a color's cost comes from running it rather than from a guess. Percentages compare
cycles with the exact picture (24.1 million).

| Triangle budget | One color per pixel | One color per 2x2 |
| --- | --- | --- |
| None | 100%, error 0.24% | 74%, error 0.36% |
| 1 px | 98%, error 0.25% | 71%, error 0.38% |
| 2 px | 94%, error 0.31% | 65%, error 0.44% |
| 4 px | 78%, error 0.78% | 46%, error 0.92% |

With two cores and 8 threads, 2x2 takes 59% of the cycles at a 4 px budget, the same as with one
core.

2x2 doesn't reach a quarter of the cost because many triangles are smaller than a block, and
every pixel still needs its own depth and its own write.

## Run it

Set Vortex up as its README describes, apply the patch, then run `configure` again in the build
folder. `rocks.bin` comes from this repository:

```bash
node sim/scene.js rocks.bin --textured
```

```bash
git apply /path/to/coarse-shading.patch
```

```bash
CONFIGS="-DVX_CFG_EXT_RASTER_ENABLE -DVX_CFG_EXT_OM_ENABLE" ./ci/blackbox.sh --driver=simx --app=gfx_coarse --args="-s /path/to/rocks.bin -b 4 -o /path/to/picture"
```

`-b` is the triangle budget in pixels. The test first gives every triangle one flat color and
requires both rates to match in every pixel's triangle and depth, then draws the textured rocks
and prints cycles and picture error.

## Limits

- **SimX only.** Vortex's Verilog doesn't have the setting yet, so don't expect the test to pass with
  `--driver=rtlsim`.
- **2x2 only.** A group of four 4x4 blocks needs 64 coverage bits, and the launch message
  holds 16.
- **Triangle setup isn't counted.** The test picks each rock's version and prepares its triangles on
  the host, so these numbers understate what the triangle budget saves.
- **Not with anti-aliasing.** The setting is ignored when 4x anti-aliasing is on.
