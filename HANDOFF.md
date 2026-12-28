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
| `corrector` | **This one.** A new chip, started over. Work goes here |

The idea of the new chip is the owner's: don't visit every pixel. Visit a square of four, then send a corrector back for those that would look wrong. The budget says how wrong they may stay.

## Where it stands

- **The model** (`chip/model.h`) is complete for what Doom, Quake and Quake III use: textures, light, recipes, see-through layers.
- **The circuit** (`rtl/`, top `square_machine.v`) has its first part: shapes, depth, see-through layers and memory, for a piece of 64x64 pixels. Colors are only the corners', blended.
  It matches the model on every pixel tried: random triangles, and nine frames of the three games with their textures taken away.
- **Not built:** textures, light, recipes, the corrector's look at colors, and everything around the machine (cutting the picture into pieces, reading triangles, writing the picture).
- **Not known:** the real clock speed. `vivado/timing.tcl` was written without a Vivado to try it on. The whole machine was too much for the free tools in 25 minutes; one pixel line reached 108 MHz on a
  Lattice ECP5, where the slowest parts of the first machine reached 101 to 105 and 173.7 on a Kria.

## Next: textures and the color corrector

This was proposed to the owner, who said to start it after this handoff.

What the model does, and the circuit has to: `Triangle::shade` for one pixel's color, `Triangle::differs` for whether another pixel of the square may share it, and `Model::square` for the order. With
the settings `late`, `corner` and `slopes` on (`mask-24-chip`) the model is what the circuit should match.

1. The first covered pixel of a square gets a color.
2. For each other covered pixel, compare its texel with the first one's. Only the texel right next to it is looked at, the four that a blend would read anyway.
3. If it's too far off (`colors`, 0 to 256), the pixel is visited again by itself. Otherwise it takes the first one's color. Things marked `fine`, such as writing, only share texels that are the same.

Things to decide or watch:

- **Where corrected pixels go back in.** The simplest is a visit with only that pixel in its mask, at the start of the line: `square_picker` with `single` already makes those. They and the rest of their
  square have no pixels in common, so within one triangle their order doesn't matter. **Between triangles it does:** a corrected pixel must not arrive after a later triangle's square at the same
  place. For solid pixels depth settles that, except when two depths are equal. For see-through layers the order of arrival counts.
- **A corrected pixel gets its own exact depth,** not one by slope. The model does the same.
- **Where the other pixels are on the texture.** The model works out each one's place exactly, which takes a division. The circuit will want slopes, as for depth. Put that in the model first, and see what it does
  to the picture.
- **Slots.** A triangle's slot is freed when its last square passes stage 17 of `pixel_line`. Pixels that go back need it for longer.
- **Holes** (texels that aren't there) are known only after the texture is read. It's decided what's hidden at the very end, so they only need to leave the mask.
- **Order inside `square_writer`** relies on squares arriving in the order they were sent. So waiting for a texture has to hold up a line, or go through a queue in order.

Parts on `shaders` that should be reusable, with `git show shaders:rtl/NAME`: `texture_unit`, `texture_store`, `unsqueeze`, `perspective_divide`, `recip16`, `log_steps`, `light_unit`, `ask_share`; for recipes `kitchen`,
`recipe_desk`, `cook*`, `pantry`; around the machine `tiled_machine`, `sloppy_system`, `sorter`, `record_reader`, `square_reader`, `pixel_writer`, `screen_out`. Get the size early (`make size`): the first
machine with everything took 82% of the chip's lookup tables and 99% of its logic groups had something in them.

After that, in no fixed order: a steady frame rate, by letting the budget follow the time that's left; the looks of the first machine (ink, paper, soft edges, shadow maps); reading the finished
picture out faster, which is what holds up Doom and Quake now (1.2 ms).

## How to run things

    make random          # the model against the first machine's answer key, a few seconds
    make circuit         # the circuit against the model, random triangles
    make circuit-games   # the same with nine game frames
    make size            # what it takes on a Kria, by Yosys
    syn/speed.py pixel_line      # clock speed of one part on an ECP5, a few minutes
    make doom            # or quake, quake3: pictures from the model
    make compare         # all games, numbers and videos, about twenty minutes

Settings for the model are in `Game::dial` in `chip/game.h`. The option `save` writes a frame's triangles for `sim/circuit.cpp`. The games' code and levels are fetched the first time, into `build/`, which git ignores.

## What isn't obvious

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

A test counts for little until it has caught something, so mistakes were put into the circuit one at a time and the random pictures had to find them. Of 16 in the final circuit, 15 were caught. The other
one removes the upper limit on a shared pixel's depth, which only matters for rounding; the limit was kept to be safe. For the model, 10 of 10 were caught by `make random`, and 7 of 7 by the game frames.

Two needed pictures made for the purpose, which are in `sim/circuit.cpp`: the same triangles again and again, and pieces that begin with the square that the last one ended with. The scripts that planted them aren't in
the repository. Do the same for the next part.

## House rules

- Comments and texts in plain words, for someone who doesn't know the trade. Long lines are fine.
- The games are under the GPL: their code is fetched, never committed. `games/*/card.c` and `host.c` are the parts that connect to them.
- Push to `corrector`. No pull request unless the owner asks.
- Say what wasn't tested or measured. "Visits" are not milliseconds, and the README keeps them apart.
