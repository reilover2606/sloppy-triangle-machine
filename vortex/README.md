# Coarser shading in Vortex

`coarse-shading.patch` lets [Vortex](https://github.com/vortexgpgpu/vortex) calculate one
color per 2x2 block of pixels, both in its Verilog and in SimX, its C++ simulator. It applies to
Vortex commit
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
| `hw/rtl/raster/` | The Verilog: stores the setting, and `VX_raster_packer.sv` merges each 4x4 block's four quads into one |
| `sim/simx/raster/` | The same merge in SimX |
| `sw/kernel/include/vx_graphics.h` | `vx_frag_coarse_x` and `vx_frag_coarse_y` for shaders |
| `tests/graphics/gfx_coarse/` | The rocks, drawn both ways and compared |

## Results

One core, 4 warps, 4 threads, 360x240. The shader calculates the simulator page's rock texture
for real, so a color's cost comes from running it rather than from a guess. Percentages compare
SimX cycles with the exact picture (23.7 million).

| Triangle budget | One color per pixel | One color per 2x2 |
| --- | --- | --- |
| None | 100%, error 0.24% | 76%, error 0.36% |
| 1 px | 98%, error 0.25% | 73%, error 0.38% |
| 2 px | 94%, error 0.31% | 67%, error 0.44% |
| 4 px | 78%, error 0.78% | 47%, error 0.92% |

The Verilog, simulated by Vortex's `rtlsim`, draws byte-for-byte the same pictures and takes
almost exactly as many cycles:

| Run | SimX cycles | Verilog cycles |
| --- | --- | --- |
| No budget, per pixel | 23,733,677 | 23,735,501 |
| No budget, 2x2 | 17,963,994 | 17,969,311 |
| 4 px, per pixel | 18,415,562 | 18,415,191 |
| 4 px, 2x2 | 11,219,606 | 11,223,714 |

With two cores and 8 threads, 2x2 takes 60% of the per-pixel cycles at a 4 px budget in SimX,
about the same as with one core (61%).

The gains hold at 720x480, four times the pixels (SimX, `scene.js --textured --size=2`):

| Cores x threads | No budget, per pixel | 4 px, per pixel | No budget, 2x2 | 4 px, 2x2 |
| --- | --- | --- | --- | --- |
| 1 x 4 | 72.3 million cycles | 94% | 60% | 52%, error 0.33% |
| 4 x 8 | 10.7 million cycles | 96% | 61% | 55%, error 0.33% |

Vortex draws at most 65,536 visible triangles in one go, so scenes much larger than this have to be
split up first.

Small pictures gain much less, because their triangles are smaller than a block. At 90x60 with a
1 px budget, 2x2 saves about 2 to 5% on one core, and with two cores and 8 threads it is 11%
slower than one color per pixel. Merely moving the shader in memory shifts cycles by 1 to 2%, so
ignore differences that small.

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

Use `--driver=rtlsim` to run the Verilog instead. A full-size run takes several minutes, and adding
`-d 4` to the test's arguments shrinks the picture to a quarter of its width and height. A
"nothing is executing" warning during a long draw is harmless.

`-b` is the triangle budget in pixels. The test first gives every triangle one flat color and
requires both rates to match in every pixel's triangle and depth. Then it draws the textured rocks
and prints cycles and picture error.

## Limits

- **Simulated only.** The Verilog hasn't been put on an FPGA or checked for clock speed.
- **2x2 only.** A group of four 4x4 blocks needs 64 coverage bits, and the launch message
  holds 16.
- **Triangle setup isn't counted.** The test picks each rock's version and prepares its triangles on
  the host, so these numbers understate what the triangle budget saves.
- **Not with anti-aliasing.** The setting is ignored when 4x anti-aliasing is on.
