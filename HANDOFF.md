# Handoff

For whoever picks this up next, with no memory of how it got here. `README.md` says what the machine is and has all measurements. This says where the work stands, what comes next, and
what isn't obvious from the code.

## What this is, and what's wanted

A graphics card that's allowed to be a little wrong, in Verilog, built step by step. There is no board for now, so the work stays in simulation. The owner:

- wants to build out the design and **see how things look**: pictures and videos, not only numbers
- wants sloppiness for speed and for its looks
- has a game engine of their own in C++, with its own loader for GLB files. The machine might serve it one day; loading GLBs is the engine's job
- about size: "We can remove stuff if it's too big"
- isn't a hardware engineer: explain things in plain words

## Branches

| Branch | What it has |
|---|---|
| `main` | The first machine, with fixed effects |
| `shaders` | The first machine with recipes (small programs for pixels). Its circuit is complete, fits a Kria K26 and has passed Vivado at 150 MHz. Two later additions, blending of see-through layers and sharing their colors, haven't been through Vivado |
| `corrector` | **This one,** the owner's. A new chip, started over, with everything up to blended textures |
| `claude/epic-davinci-8i0re4` | Where that was worked on. The same as `corrector` when this was written |

The idea of the new chip is the owner's: don't visit every pixel. Visit a square of four, then send a corrector back for those that would look wrong. The budget says how wrong they may stay.

## Where it stands

- **The model** (`chip/model.h`) is complete for what Doom, Quake and Quake III use: textures, light, recipes, see-through layers.
- **The circuit** (`rtl/`, top `frame_machine.v`) draws all three games completely, from triangles in memory to a picture in memory. It matches the model on every pixel tried: random triangles, also
  with a memory that stalls at random, and 90 frames of the games, at three settings each. Pictures are 1024x768, and textures can be blended (`blend`).
- **Left out on purpose:** recipes and bumps. Quake III's recipe became a fixed thing, a veil (`sloppy_veil` in `chip/sloppy.h`). `check` still uses the recipe, because the first machine doesn't know veils; everything
  else uses veils (`gl_card_veils`).
- **Not built:** registers for a processor and the way to a screen. `control` and `screen_out` on `shaders` should fit around `frame_machine` with small changes.
- **Clock speed:** 256.2 MHz on a Kria K26 by Vivado, when aimed at 250. The owner ran it, on 3ec7242. `MHZ` in `sim/whole.h` is 256 since then. It takes half of the lookup tables and 70% of the memory blocks.

## How textures and the corrector work

`pixel_line.v` has a drawing at the top. In the order that a square passes them:

- `triangle_setup` works out how depth, and u and v times depth, change to the right and down. `slope_unit` does that, one for depth and one for textures.
- `block_book` lets a block in, unless one before it has pixels in common and may still send some back. It also keeps what those need to start again, and holds the triangle's slot until
  the block's last pixel has its color.
- `perspective_divide` gives the first pixel's exact place, `texel_steps` the change to the others' with one more division, 1 / depth, for all.
- `cell_reader` reads four texels that touch, in one clock, also across blocks. Each line has two: one for textures, and a smaller one for light and veils, whose answers `light_blend` puts in a queue that the
  texels wait for. `texture_store` is the larger store behind all four, and gives a whole block every clock.
- `square_colors` makes the colors, one for each pixel from the four texels at hand, and decides who goes back. `texel_blend` and `pixel_color` are one pixel's part of that, four in each line. A pixel that goes back is a square with only that pixel, and gets its own exact depth and place.

Everything goes through in order, also things without a texture, so `square_writer` only had to learn that a square can have four colors. A pixel that is sent back is never sent back again.

## This branch

`wobbly` is `corrector` with sloppy triangles: `corner_snap.v`, `snapped` in `chip/model.h`, and settings that end in `wobblyN`. Vivado gave 258.5 MHz, aimed at 250 (the owner ran it). `MHZ` is still 256, so that times compare with
`corrector`'s.

## Next

1. **What holds it up now** isn't measured since textures are squeezed, which took 18% off Quake III's frames. In one of its frames memory was then busy for a third of the time, and the picture going out is half of that. In Doom the picture
   alone takes 0.8 ms of 1.2.
2. **Clock speed.** The owner is done with it for now. If more is wanted: Vivado reached its goal of 250, so the limit may be higher still. The list at the top of the paths in `build/vivado/timing.txt` says what's slowest. Commit 6042737 shortened two of them and hasn't been timed. After those come
   `far_blocks` (`four2`), the way out from the depth memory to `pixel_finish`, and `cell_reader`'s choice of texels.
3. **Registers and a screen,** once there is a board.

After that, in no fixed order: a steady frame rate, by letting the budget follow the time that's left; the looks of the first machine (ink, paper, soft edges, shadow maps).

## How to run things

    make random          # the model against the first machine's answer key, a few seconds
    make circuit         # the circuit against the model, random triangles
    make circuit-games   # the same with nine game frames. Leaves what the circuit drew in build/frames/*_circuit.ppm
    make whole           # the whole machine, with a memory that stalls at random
    make benchmark       # 30 moments of each game on the circuit, about fifteen minutes. For videos see chip/benchmark.py
    make size            # what it takes on a Kria, by Yosys
    syn/speed.py pixel_line      # clock speed of one part on an ECP5, a few minutes
    make doom            # or quake, quake3: pictures from the model
    make compare         # all games, numbers and videos, about twenty minutes

`python3 syn/speed.py` if it won't start. Settings for the model are in `Game::dial` in `chip/game.h`. The option `save` writes a frame's triangles for `sim/circuit.cpp`. The games' code and levels are fetched the first time, into `build/`, which git ignores.

## What isn't obvious

- **Squeezed is the default** in the games' benches, and `unsqueezed` turns it off. `exact` is then exact for the squeezed textures. What stays whole, and why, is in the README.
- **Two exact pictures.** `exact` is the first machine's, with the nearest texel. `exact-blend` is the same with blended textures, which the first machine doesn't have, so only the model says what's right there.
- **Verilator and Yosys let a wire be used before it's declared;** Vivado takes it for a new one of a single bit. `iverilog -g2005 -Wall -s frame_machine -o /dev/null rtl/*.v` warns of that ("implicit definition"). Try it before Vivado.
- **Don't write `all[which*24 +: 24]`.** Yosys can make a multiplier of it. `one_of` in `square_colors.v` is a plain choice.
- **Exact means exact.** With no budget the model gives the first machine's picture bit by bit (`old/golden.h`), and `check` enforces it. It has caught real faults that "0.00% off" hid. Keep it.
- **Change the model first,** measure what it does to visits and picture, then build it.
- **Larger depth is nearer.** 0 means nothing's there.
- **Settings that aren't in the circuit** (`guess`, squares of 4x4 or 8x8, one-by-one sorting) stay in the model as a record of what was tried.
- **`far_blocks` may be late but never early.** Solid things only get nearer, so an old value only skips less.
- **`last_z` in `square_writer`** is there because four pixels of one square, coming one after another, don't see each other's depths yet. Without it exact mode hardly skips anything. It must be forgotten when a new
  piece starts.
- **`see_ahead` and `solid_ahead`** answer "does this square have to wait" a clock early. Doing it in one clock was the slowest path. Stage 8 of `alike` isn't used: that write is over by the time the square could go.
- **The first machine's sizes** in the README were counted with `sloppy_machine` at 64x64, two pipes, two pictures, no textures, no texture store.
- **Small textures sit late in memory.** A texture's address is that of its largest possible size, 1024x1024, so a 64x64 one begins about 5.6 MB after it.
- **LibreQuake's demos only have a still camera,** so Quake uses the walk in `chip/quake_walk.txt`.

## Planted mistakes

For blended textures, 12: all were caught.

For light, veils, the wider way for texels and the whole machine, 24: 23 were caught, one of them (the store asking memory for more than it has room for) only by `make whole`, whose memory is less willing. The other
notes a piece's number at a row's last pixel and not at every one, which gives the same number.

For textures and the corrector, 23 more: 22 were caught. The other lets a block in as soon as the pixels before it are judged, not when they have started again. That can't matter, because those always start first.
Some needed pictures of their own: a crowd of tiny triangles that fills all slots, very dark texels, and a budget of 255.

A test counts for little until it has caught something, so mistakes were put into the circuit one at a time and the random pictures had to find them. Of 16 in the final circuit, 15 were caught. The other
one removes the upper limit on a shared pixel's depth, which only matters for rounding; the limit was kept to be safe. For the model, 10 of 10 were caught by `make random`, and 7 of 7 by the game frames.

Two needed pictures made for the purpose, which are in `sim/circuit.cpp`: the same triangles again and again, and pieces that begin with the square that the last one ended with. The scripts that planted them aren't in
the repository. Do the same for the next part.

## House rules

- Comments and texts in plain words, for someone who doesn't know the trade. Long lines are fine.
- The games are under the GPL: their code is fetched, never committed. `games/*/card.c` and `host.c` are the parts that connect to them.
- The owner's own branch is `corrector`. No pull request unless the owner asks.
- Say what wasn't tested or measured. "Visits" are not milliseconds, and the README keeps them apart.
