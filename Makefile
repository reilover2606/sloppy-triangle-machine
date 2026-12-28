# make test    random triangles in every mode, circuit against answer key
# make tiled   the same with outside memory: random triangles, and memory that stalls
# make scene   the simulator page's rocks: work table, and pictures in build/pictures
# make scale   bigger scenes: more pixels, more rocks, finer rocks (takes minutes)
# make memory  the bigger scenes with outside memory, at four memory speeds (takes minutes)
# make textures      random triangles again, with textures
# make texture-scale the bigger scenes with textures (takes minutes)
# make system        everything, run through software/sloppy.h, with a screen on its own clock
# make screen        the rocks at 1008x672 on a 1280x720 screen: speed, and pictures of the screen
# make demo          the program for a KV260 board (software/), run in simulation
# make doom          Doom, drawn by the circuit; gets the game and its levels first
# make lint    warnings from Verilator
# make timing  clock speed on a Lattice ECP5, with Yosys and nextpnr (takes a while)
RTL    := $(wildcard rtl/*.v)
SIM    := sim/bench.cpp sim/scene.h sim/golden.h sim/textures.h
LAYERS ?= 2
# pixels per clock, 1 or 2
PIPES  ?= 2
# small benches: blocks in the shared texture store, as a power of two. Few, so that it's always full
STORE  ?= 5
# with recipes: 1 << COOKS_LOG small processors
COOKS_LOG ?= 3
# make glb, doom and quake: 1 for a machine with them
RECIPES ?= 0
WITH_RECIPES = $(if $(filter 1,$(RECIPES)),-GRECIPES=1 -GCOOKS_LOG=$(COOKS_LOG) -CFLAGS -DRECIPES=1)
KIND   := $(LAYERS)$(if $(filter 1,$(PIPES)),-one)
FRAMES ?= 600
SEED   ?= 1
# make timing: with textures or not, and the random start for placing
TEXTURE ?= 0
START   ?= 1
TOP    ?= timing_tiled
# every multiply and shift keeps only the bits it needs, so unused ones are expected
LINT   := -Wall -Wno-UNUSEDSIGNAL -Wno-PINCONNECTEMPTY
BUILD   = verilator --cc --exe --build -j 0 -O3 --x-assign unique --x-initial unique $(LINT) --top-module sloppy_machine \
	-GWIDTH=$(1) -GHEIGHT=$(2) -GK=$(LAYERS) -GPIPES=$(PIPES) -CFLAGS "-O2 -std=c++17 -DWIDTH=$(1) -DHEIGHT=$(2) -DLAYERS=$(LAYERS) -DPIPES=$(PIPES)" \
	--Mdir $(3) -o bench $(RTL) $(CURDIR)/sim/bench.cpp

BUILD_TILED = verilator --cc --exe --build -j 0 -O3 --x-assign unique --x-initial unique $(LINT) --top-module tiled_machine \
	-GWIDTH=$(1) -GHEIGHT=$(2) -GK=$(LAYERS) -GPIPES=$(PIPES) -GCHUNKS=$(3) -GTEXTURE=$(5) $(if $(filter 4096,$(3)),-GSTORE_LOG=$(STORE)) $(6) \
	-CFLAGS "$(if $(6),-DRECIPES=1) -O2 -std=c++17 -DWIDTH=$(1) -DHEIGHT=$(2) -DLAYERS=$(LAYERS) -DPIPES=$(PIPES) -DCHUNKS=$(3) -DTEXTURE=$(5)" \
	--Mdir $(4) -o bench $(RTL) $(CURDIR)/sim/tiled.cpp
TILED  := sim/tiled.cpp sim/memory.h sim/scene.h sim/golden.h sim/textures.h

.PHONY: all test tiled textures texture-scale scene scale memory lint timing clean
all: test tiled textures system scene
build/small-$(KIND)/bench: $(RTL) $(SIM)
	mkdir -p $(dir $@) && $(call BUILD,64,48,$(dir $@))
build/full-$(KIND)/bench: $(RTL) $(SIM)
	mkdir -p $(dir $@) && $(call BUILD,360,240,$(dir $@))
build/tiled-$(KIND)/bench: $(RTL) $(TILED)
	mkdir -p $(dir $@) && $(call BUILD_TILED,200,136,4096,$(dir $@),0)
tiled: build/tiled-$(KIND)/bench
	$< random $(FRAMES) $(SEED)
build/textures-$(KIND)/bench: $(RTL) $(TILED)
	mkdir -p $(dir $@) && $(call BUILD_TILED,200,136,4096,$(dir $@),1)
textures: build/textures-$(KIND)/bench
	$< random $(FRAMES) $(SEED)
# and with recipes: few tickets, so that they run out. Two pipes need at least two cooks
build/recipes-$(KIND)/bench: $(RTL) $(TILED) sim/recipe.h sim/random_recipe.h engine/recipe.h
	mkdir -p $(dir $@) && $(call BUILD_TILED,200,136,4096,$(dir $@),1,-GRECIPES=1 -GCOOKS_LOG=$(COOKS_LOG) -GTICKETS_LOG=$(TICKETS))
TICKETS ?= 10
.PHONY: recipes
recipes: build/recipes-$(KIND)/bench
	$< random $(FRAMES) $(SEED)
# whole system: size, textures, chunks, then the screen's timing across and down
BUILD_SYSTEM = verilator --cc --exe --build -j 0 -O3 --x-assign unique --x-initial unique $(LINT) --top-module sloppy_system \
	-GWIDTH=$(1) -GHEIGHT=$(2) -GTEXTURE=$(3) -GCHUNKS=$(4) $(if $(filter 4096,$(4)),-GSTORE_LOG=$(STORE)) -GK=$(LAYERS) -GPIPES=$(PIPES) \
	$(foreach t,$(5),-G$(t)) -CFLAGS "-O2 -std=c++17 -DWIDTH=$(1) -DHEIGHT=$(2) -DTEXTURE=$(3) -DCHUNKS=$(4) -DLAYERS=$(LAYERS) -DPIPES=$(PIPES) \
	$(foreach t,$(5),-D$(t))" --Mdir $(6) -o bench $(RTL) $(CURDIR)/sim/system.cpp
SMALL_SCREEN := H_SHOW=256 H_FRONT=8 H_SYNC=8 H_BACK=16 V_SHOW=160 V_FRONT=2 V_SYNC=3 V_BACK=7
REAL_SCREEN  := H_SHOW=1280 H_FRONT=110 H_SYNC=40 H_BACK=220 V_SHOW=720 V_FRONT=5 V_SYNC=5 V_BACK=20
SYSTEM := sim/system.cpp $(wildcard software/*.[ch]) $(TILED) sim/settings.h
build/system-0/bench: $(RTL) $(SYSTEM)
	mkdir -p $(dir $@) && $(call BUILD_SYSTEM,200,136,0,4096,$(SMALL_SCREEN),$(dir $@))
build/system-1/bench: $(RTL) $(SYSTEM)
	mkdir -p $(dir $@) && $(call BUILD_SYSTEM,200,136,1,4096,$(SMALL_SCREEN),$(dir $@))
SCREEN := build/screen$(if $(filter 1,$(RECIPES)),-recipes-$(COOKS_LOG))
$(SCREEN)/bench: $(RTL) $(SYSTEM) sim/demo_style.h engine/recipe.h engine/recipes.h
	mkdir -p $(dir $@) && $(call BUILD_SYSTEM,1008,672,1,65536,$(REAL_SCREEN),$(dir $@)) $(WITH_RECIPES)
SYSTEM_FRAMES ?= 100
.PHONY: system system-0 system-1 screen demo demo-parts demo-recipes
system: system-0 system-1
system-0 system-1: system-%: build/system-%/bench
	$< random $(SYSTEM_FRAMES) $(SEED)
MHZ := 100
screen: $(SCREEN)/bench
	mkdir -p build/pictures-screen && node sim/scene.js build/screen.bin --uv --size=2.8
	$< scene build/screen.bin build/pictures-screen $(MHZ)
demo: $(SCREEN)/bench
	mkdir -p build/pictures-demo && $< demo build/pictures-demo $(DEMO_RUN)
# the same in parts, four at a time
demo-parts: $(SCREEN)/bench
	mkdir -p build/pictures-demo
	seq 0 $(if $(filter 1,$(RECIPES)),7,3) | xargs -P4 -I% sh -c '$< demo build/pictures-demo 150 $(or $(DEMO_RUN),check) % > build/pictures-demo/part%.txt 2>&1 || { cat build/pictures-demo/part%.txt; exit 1; }'
	cat build/pictures-demo/part*.txt | grep -v "^setting"
# the recipes in the board's program, which is in C and can't make them itself
demo-recipes:
	mkdir -p build && $(CXX) -std=c++17 -O2 -ffp-contract=off sim/demo_recipes.cpp -o build/demo_recipes
	build/demo_recipes > build/demo_recipes.h && mv build/demo_recipes.h software/demo_recipes.h
# Doom, drawn by the circuit. Doom's code and Freedoom's levels aren't part of this
# repository (see doom/card.c), so this gets them first. To use copies you already
# have, name them with DOOM_CODE= and WAD=.
DOOM_COMMIT := e257a09527062bfb986b6e5e0780839b6cbd5b71
DOOM_CODE ?= build/doomgeneric/doomgeneric
WAD ?= build/freedoom-0.13.0/freedoom1.wad
FREEDOOM := 3f9b264f3e3ce503b4fb7f6bdcb1f419d93c7b546f4df3e874dd878db9688f59
build/doomgeneric/doomgeneric:
	mkdir -p build/doomgeneric
	cd build/doomgeneric && git init -q && git fetch -q --depth 1 https://github.com/ozkl/doomgeneric $(DOOM_COMMIT) && git checkout -q FETCH_HEAD
build/freedoom-0.13.0/freedoom1.wad:
	mkdir -p build
	curl -fsSL -o build/freedoom.zip https://github.com/freedoom/freedoom/releases/download/v0.13.0/freedoom-0.13.0.zip
	echo "$(FREEDOOM)  build/freedoom.zip" | sha256sum -c
	unzip -qo build/freedoom.zip -d build
# Doom without its ways to reach a screen or speaker, and with its own view renamed
DOOM_FILES = $(filter-out %/i_sdlsound.c %/i_sdlmusic.c %/i_allegrosound.c %/i_allegromusic.c,$(filter-out $(DOOM_CODE)/doomgeneric_%,$(wildcard $(DOOM_CODE)/*.c)))
DOOM_FLAGS := -O2 -DCMAP256 -DDOOMGENERIC_RESX=320 -DDOOMGENERIC_RESY=200 -DNORMALUNIX -DLINUX -D_DEFAULT_SOURCE
build/doom/doom.a: doom/card.c doom/card.h software/sloppy.h | $(DOOM_CODE)
	mkdir -p build/doom
	+$(MAKE) doom-objects
	$(CC) $(DOOM_FLAGS) -Wall -Wextra -isystem $(DOOM_CODE) -c doom/card.c -o build/doom/card.o
	ar rcs $@ build/doom/*.o
# (a make of its own, because the files may only just have arrived)
.PHONY: doom-objects
doom-objects: $(patsubst $(DOOM_CODE)/%.c,build/doom/%.o,$(DOOM_FILES))
build/doom/r_main.o: DOOM_FLAGS += -DR_RenderPlayerView=R_NotThisOne
build/doom/%.o: $(DOOM_CODE)/%.c
	$(CC) $(DOOM_FLAGS) -w -c $< -o $@
DOOM_AT := build/doom$(if $(filter 1,$(RECIPES)),-recipes)
$(DOOM_AT)/bench: $(RTL) $(SYSTEM) sim/doom.cpp sim/game.h sim/restyle.h engine/recipe.h engine/recipes.h build/doom/doom.a
	mkdir -p $(DOOM_AT)-circuit $(DOOM_AT)
	# -W: link again when only doom.a is new, which Verilator doesn't look at
	$(subst /sim/system.cpp,/sim/doom.cpp $(CURDIR)/build/doom/doom.a -MAKEFLAGS "-W $(CURDIR)/sim/doom.cpp" $(WITH_RECIPES),$(call BUILD_SYSTEM,1008,672,1,65536,$(REAL_SCREEN),$(DOOM_AT)-circuit))
	cp $(DOOM_AT)-circuit/bench $@
.PHONY: doom
DOOM_RUN ?= screen frames 3 skip 200 every 400
doom: $(DOOM_AT)/bench | $(WAD)
	mkdir -p build/pictures-doom
	$< $(WAD) build/pictures-doom $(DOOM_RUN) -- -playdemo demo1
# Quake, the same way: its code, and LibreQuake's levels. To use your own, name them with
# QUAKE_CODE= and QUAKE_DATA=, the directory that has id1 in it.
QUAKE_COMMIT := 13052102577c629650cf07a46151a4b6e1b19c3c
QUAKE_CODE ?= build/quakegeneric/source
QUAKE_DATA ?= build/librequake-0.09/lite
LIBREQUAKE := 428e736b2f01d953e09a08c60bee975bdc4a0ac2219e97fa095c8af41754da83
build/quakegeneric/source:
	mkdir -p build/quakegeneric
	cd build/quakegeneric && git init -q && git fetch -q --depth 1 https://github.com/erysdren/quakegeneric $(QUAKE_COMMIT) && git checkout -q FETCH_HEAD
build/librequake-0.09/lite:
	mkdir -p build
	curl -fsSL -o build/librequake.zip https://github.com/lavenderdotpet/LibreQuake/releases/download/v0.09-beta/lite.zip
	echo "$(LIBREQUAKE)  build/librequake.zip" | sha256sum -c
	unzip -qo build/librequake.zip -d build/librequake-0.09
QUAKE_FILES = $(filter-out $(QUAKE_CODE)/quakegeneric%,$(wildcard $(QUAKE_CODE)/*.c))
QUAKE_FLAGS := -O2 -std=gnu99
build/quake/quake.a: quake/card.c quake/host.c quake/card.h software/sloppy.h | $(QUAKE_CODE)
	mkdir -p build/quake
	+$(MAKE) quake-objects
	$(CC) $(QUAKE_FLAGS) -Wall -Wextra -isystem $(QUAKE_CODE) -c quake/card.c -o build/quake/card.o
	$(CC) $(QUAKE_FLAGS) -Wall -Wextra -isystem $(QUAKE_CODE) -c quake/host.c -o build/quake/quake_host.o
	ar rcs $@ build/quake/*.o
.PHONY: quake-objects
quake-objects: $(patsubst $(QUAKE_CODE)/%.c,build/quake/%.o,$(QUAKE_FILES))
build/quake/r_main.o: QUAKE_FLAGS += -DR_RenderView=R_NotThisOne
build/quake/%.o: $(QUAKE_CODE)/%.c
	$(CC) $(QUAKE_FLAGS) -w -c $< -o $@
QUAKE_AT := build/quake$(if $(filter 1,$(RECIPES)),-recipes)
$(QUAKE_AT)/bench: $(RTL) $(SYSTEM) sim/quake.cpp sim/game.h sim/restyle.h engine/recipe.h engine/recipes.h build/quake/quake.a
	mkdir -p $(QUAKE_AT)-circuit $(QUAKE_AT)
	$(subst /sim/system.cpp,/sim/quake.cpp $(CURDIR)/build/quake/quake.a -MAKEFLAGS "-W $(CURDIR)/sim/quake.cpp" $(WITH_RECIPES),$(call BUILD_SYSTEM,1008,672,1,65536,$(REAL_SCREEN),$(QUAKE_AT)-circuit))
	cp $(QUAKE_AT)-circuit/bench $@
.PHONY: quake
QUAKE_RUN ?= frames 3 skip 30 every 300
quake: $(QUAKE_AT)/bench | $(QUAKE_DATA)
	mkdir -p build/pictures-quake
	$< $(QUAKE_DATA) build/pictures-quake $(QUAKE_RUN) -- playdemo demo1
# Quake III, on the small OpenGL in gl/: ioquake3's code, and OpenArena's levels. To use your own, name them with QUAKE3_CODE=,
# QUAKE3_DATA=, the directory that has the game's in it, and QUAKE3_GAME=, which is that one's name.
QUAKE3_COMMIT := d145e39361b1463814d27476c319438b9e65877e
QUAKE3_CODE ?= build/ioq3/code
QUAKE3_DATA ?= build/openarena/openarena-0.8.8
QUAKE3_GAME ?= baseoa
OPENARENA := 5a8faf7f5b51f351b0a1618c06b6b98a5f1a6758f1d39818de2c87df2a0bac4a
build/ioq3/code:
	mkdir -p build/ioq3
	cd build/ioq3 && git init -q && git fetch -q --depth 1 https://github.com/ioquake/ioq3 $(QUAKE3_COMMIT) && git checkout -q FETCH_HEAD
build/openarena/openarena-0.8.8:
	mkdir -p build/openarena
	curl -fsSL -o build/openarena.zip https://downloads.sourceforge.net/project/oarena/openarena-0.8.8.zip
	echo "$(OPENARENA)  build/openarena.zip" | sha256sum -c
	unzip -qo build/openarena.zip 'openarena-0.8.8/baseoa/*' openarena-0.8.8/COPYING openarena-0.8.8/CREDITS -d build/openarena
QUAKE3_PARTS := thirdparty/jpeg-9f thirdparty/zlib-1.3.1 asm sys renderergl1 renderercommon client server botlib qcommon
vpath %.c $(addprefix $(QUAKE3_CODE)/,$(QUAKE3_PARTS))
QUAKE3_FLAGS = -O2 -fno-strict-aliasing -DUSE_INTERNAL_SDL_HEADERS -DUSE_INTERNAL_JPEG -DBOTLIB -DNDEBUG -DARCH_STRING='"sloppy"' \
	$(addprefix -I$(QUAKE3_CODE)/,thirdparty/SDL2-2.32.8/include thirdparty/jpeg-9f thirdparty/zlib-1.3.1)
QUAKE3_FILES = $(foreach d,thirdparty/jpeg-9f/j renderergl1/ renderercommon/ client/cl_ server/ botlib/ qcommon/,$(wildcard $(QUAKE3_CODE)/$(d)*.c)) \
	$(addprefix $(QUAKE3_CODE)/,client/libmumblelink.c sys/con_log.c sys/sys_unix.c asm/snapvector.c asm/ftola.c $(patsubst %,thirdparty/zlib-1.3.1/%.c,adler32 crc32 inffast inflate inftrees zutil))
QUAKE3_NAMES = $(filter-out vm_none sv_rankings tr_subs cl_http_windows,$(basename $(notdir $(QUAKE3_FILES))))
build/quake3/quake3.a: quake3/host.c quake3/host.h gl/card.c gl/card.h software/sloppy.h | $(QUAKE3_CODE)
	mkdir -p build/quake3
	+$(MAKE) quake3-objects
	$(CC) -O2 -std=gnu99 -Wall -Wextra -c gl/card.c -o build/quake3/gl_card.o
	$(CC) $(QUAKE3_FLAGS) -Wall -Wextra $(addprefix -isystem $(QUAKE3_CODE)/,client renderergl1 sys) -c quake3/host.c -o build/quake3/host.o
	rm -f $@ && ar rcs $@ build/quake3/*.o
.PHONY: quake3-objects
quake3-objects: $(patsubst %,build/quake3/%.o,$(QUAKE3_NAMES))
# time is the program's around it, so that every run is the same
build/quake3/sys_unix.o: QUAKE3_FLAGS += -DSys_Milliseconds=Sys_NotThisOne -DSys_Sleep=Sys_NorThisOne -DSys_RandomBytes=Sys_NorThat -I$(QUAKE3_CODE)/thirdparty/SDL2-2.32.8/include
build/quake3/%.o: %.c
	$(CC) $(QUAKE3_FLAGS) -w -c $< -o $@
QUAKE3_AT := build/quake3$(if $(filter 1,$(RECIPES)),-recipes)
$(QUAKE3_AT)-bench/bench: $(RTL) $(SYSTEM) sim/quake3.cpp sim/game.h sim/restyle.h engine/recipe.h engine/recipes.h build/quake3/quake3.a
	mkdir -p $(QUAKE3_AT)-circuit $(QUAKE3_AT)-bench
	$(subst /sim/system.cpp,/sim/quake3.cpp $(CURDIR)/build/quake3/quake3.a -MAKEFLAGS "-W $(CURDIR)/sim/quake3.cpp" $(WITH_RECIPES),$(call BUILD_SYSTEM,1008,672,1,65536,$(REAL_SCREEN),$(QUAKE3_AT)-circuit))
	cp $(QUAKE3_AT)-circuit/bench $@
# it needs recipes for smoke, glass and writing
.PHONY: quake3
QUAKE3_RUN ?= frames 3 skip 300 every 300
quake3: $(QUAKE3_AT)-bench/bench | $(QUAKE3_DATA)
	mkdir -p build/pictures-quake3
	$< $(QUAKE3_DATA) $(QUAKE3_GAME) build/pictures-quake3 $(QUAKE3_RUN) -- +demo demo088-test1
# All three, exact and sloppy: how fast, how different, and side by side as videos. Needs Python with Pillow, and ffmpeg; takes about half an hour
.PHONY: benchmark
benchmark:
	$(MAKE) RECIPES=1 build/doom-recipes/bench build/quake-recipes/bench build/quake3-recipes-bench/bench $(WAD) $(QUAKE_DATA) $(QUAKE3_DATA)
	mkdir -p build/pictures-benchmark
	python3 sim/benchmark.py time build/pictures-benchmark $(JOBS)
	python3 sim/benchmark.py film build/pictures-benchmark $(JOBS)
	python3 sim/benchmark.py table build/pictures-benchmark
# Any GLB file: make view shows it at once, drawn by the answer key; make glb has the circuit draw it.
#   make view MODEL=thing.glb LOOK=chalk RUN="frames 60 spin 3"
MODEL ?= build/models/Fox.glb
LOOK  ?= outlines
RUN   ?=
MODELS := https://raw.githubusercontent.com/KhronosGroup/glTF-Sample-Assets/main/Models
ENGINE := $(addprefix engine/,scene.h fire.h scene.cpp looks.h grade.h recipe.h recipes.h squeeze.h glb.h glb.cpp viewer.h) software/sloppy.h software/pattern.h
ENGINE_FLAGS := -O2 -std=c++17 -Wall -Wextra
build/models/%.glb:
	mkdir -p build/models && curl -fsSL -o $@ $(MODELS)/$*/glTF-Binary/$*.glb
build/glb/cgltf.h:
	mkdir -p build/glb && curl -fsSL -o $@ https://raw.githubusercontent.com/jkuhlmann/cgltf/v1.15/cgltf.h
build/glb/stb_image.h:
	mkdir -p build/glb && curl -fsSL -o $@ https://raw.githubusercontent.com/nothings/stb/21866938dc8288aec83f31bb02e655a0d3847cd7/stb_image.h
build/glb/scene.o: engine/scene.cpp engine/scene.h engine/recipe.h engine/recipes.h engine/squeeze.h software/sloppy.h
	mkdir -p build/glb && $(CXX) $(ENGINE_FLAGS) -c $< -o $@
build/glb/glb.o: engine/glb.cpp engine/glb.h engine/scene.h software/sloppy.h | build/glb/cgltf.h build/glb/stb_image.h
	$(CXX) $(ENGINE_FLAGS) -isystem build/glb -c $< -o $@
build/glb/preview: engine/preview.cpp $(ENGINE) sim/golden.h sim/recipe.h sim/as_recipes.h sim/settings.h build/glb/scene.o build/glb/glb.o
	$(CXX) $(ENGINE_FLAGS) $< build/glb/scene.o build/glb/glb.o -o $@
build/glb/test: engine/test.cpp $(ENGINE) sim/golden.h sim/settings.h build/glb/scene.o
	$(CXX) $(ENGINE_FLAGS) $< build/glb/scene.o -o $@
# RECIPES=1: the machine has cooks, and a triangle's color can be a program
GLB := build/glb$(if $(filter 1,$(RECIPES)),-recipes-$(COOKS_LOG))
$(GLB)/bench: $(RTL) $(SYSTEM) sim/glb.cpp sim/recipe.h sim/as_recipes.h $(ENGINE) build/glb/scene.o build/glb/glb.o
	mkdir -p $(GLB)-circuit $(GLB)
	$(subst /sim/system.cpp,/sim/glb.cpp $(CURDIR)/build/glb/scene.o $(CURDIR)/build/glb/glb.o -MAKEFLAGS "-W $(CURDIR)/sim/glb.cpp" $(WITH_RECIPES),$(call BUILD_SYSTEM,1008,672,1,65536,$(REAL_SCREEN),$(GLB)-circuit))
	cp $(GLB)-circuit/bench $@
build/glb/test-recipes: sim/recipe.cpp software/pattern.h sim/recipe.h sim/random_recipe.h sim/as_recipes.h sim/golden.h sim/settings.h engine/recipe.h engine/recipes.h software/sloppy.h
	mkdir -p build/glb && $(CXX) $(ENGINE_FLAGS) $< -o $@
# the circuit for recipes by itself, with 1 << COOKS_LOG cooks

KITCHEN := build/kitchen-$(COOKS_LOG)
$(KITCHEN)/bench: $(RTL) sim/kitchen.cpp sim/kitchen_top.v sim/random_recipe.h sim/memory.h sim/as_recipes.h sim/recipe.h sim/golden.h $(ENGINE) build/glb/scene.o build/glb/glb.o
	mkdir -p $(KITCHEN)
	verilator --cc --exe --build -j 0 -O3 --x-assign unique --x-initial unique $(LINT) --top-module kitchen_top -GCOOKS_LOG=$(COOKS_LOG) $(KITCHEN_SIZES) \
	  -CFLAGS "-O2 -std=c++17 -I$(CURDIR)/build/glb" --Mdir $(KITCHEN) -o bench $(RTL) sim/kitchen_top.v $(CURDIR)/sim/kitchen.cpp $(CURDIR)/build/glb/scene.o $(CURDIR)/build/glb/glb.o
test-kitchen: $(KITCHEN)/bench
	$< random 100 $(SEED)
# blending: how far two layers are from unlimited ones, and fire and smoke around a model. For the circuit: make glb RECIPES=1 RUN="fire 1"
build/blending: sim/blending.cpp sim/golden.h sim/recipe.h
	mkdir -p build && $(CXX) $(ENGINE_FLAGS) $< -o $@
build/glb/effects: engine/effects.cpp $(ENGINE) sim/golden.h sim/settings.h build/glb/scene.o build/glb/glb.o
	$(CXX) $(ENGINE_FLAGS) $< build/glb/scene.o build/glb/glb.o -o $@
.PHONY: blending effects
blending: build/blending
	$<
effects: build/glb/effects $(MODEL)
	mkdir -p build/pictures-effects
	$< $(MODEL) build/pictures-effects $(RUN)
.PHONY: view glb test-engine test-recipes test-kitchen
view: build/glb/preview $(MODEL)
	mkdir -p build/pictures-view
	$< $(MODEL) build/pictures-view $(LOOK) $(RUN)
glb: $(GLB)/bench $(MODEL)
	mkdir -p build/pictures-glb
	$< $(MODEL) build/pictures-glb $(LOOK) $(RUN)
test-engine: build/glb/test
	$<
test-recipes: build/glb/test-recipes
	$<
build/scene.bin: sim/scene.js
	mkdir -p build && node sim/scene.js $@
test: build/small-$(KIND)/bench
	$< random $(FRAMES) $(SEED)
scene: build/full-$(KIND)/bench build/scene.bin
	mkdir -p build/pictures && $< scene build/scene.bin build/pictures
# each case is size, crowd, levels: see sim/scene.js. The third size is 2.8, not 3,
# because the machine draws at most 1024 pixels across.
SCALES := 1-1-4 1-1-6 2-1-5 2-2-5 2.8-1-4 2.8-2-5 2.8-4-5
build/size-1/bench: $(RTL) $(SIM)
	mkdir -p $(dir $@) && $(call BUILD,360,240,$(dir $@))
build/size-2/bench: $(RTL) $(SIM)
	mkdir -p $(dir $@) && $(call BUILD,720,480,$(dir $@))
build/size-2.8/bench: $(RTL) $(SIM)
	mkdir -p $(dir $@) && $(call BUILD,1008,672,$(dir $@))
.PHONY: $(SCALES:%=scale-%)
scale: $(SCALES:%=scale-%)
$(SCALES:%=scale-%): scale-%: build/size-1/bench build/size-2/bench build/size-2.8/bench
	mkdir -p build/pictures-$*
	node sim/scene.js build/scale-$*.bin $(join --size= --crowd= --levels=,$(subst -, ,$*))
	build/size-$(firstword $(subst -, ,$*))/bench scale build/scale-$*.bin build/pictures-$* $(lastword $(subst -, ,$*))
# the same cases with outside memory
MEMORY := 1-1-4 2.8-1-4 2-2-5 2.8-4-5
build/memory-1/bench: $(RTL) $(TILED)
	mkdir -p $(dir $@) && $(call BUILD_TILED,360,240,262144,$(dir $@),0)
build/memory-2/bench: $(RTL) $(TILED)
	mkdir -p $(dir $@) && $(call BUILD_TILED,720,480,262144,$(dir $@),0)
build/memory-2.8/bench: $(RTL) $(TILED)
	mkdir -p $(dir $@) && $(call BUILD_TILED,1008,672,262144,$(dir $@),0)
.PHONY: $(MEMORY:%=memory-%)
memory: $(MEMORY:%=memory-%)
$(MEMORY:%=memory-%): memory-%: build/memory-1/bench build/memory-2/bench build/memory-2.8/bench
	mkdir -p build/pictures-$*
	node sim/scene.js build/memory-$*.bin $(join --size= --crowd= --levels=,$(subst -, ,$*))
	build/memory-$(firstword $(subst -, ,$*))/bench scale build/memory-$*.bin build/pictures-$* $(lastword $(subst -, ,$*))
build/texture-1/bench: $(RTL) $(TILED)
	mkdir -p $(dir $@) && $(call BUILD_TILED,360,240,262144,$(dir $@),1)
build/texture-2/bench: $(RTL) $(TILED)
	mkdir -p $(dir $@) && $(call BUILD_TILED,720,480,262144,$(dir $@),1)
build/texture-2.8/bench: $(RTL) $(TILED)
	mkdir -p $(dir $@) && $(call BUILD_TILED,1008,672,262144,$(dir $@),1)
.PHONY: $(MEMORY:%=texture-%)
texture-scale: $(MEMORY:%=texture-%)
$(MEMORY:%=texture-%): texture-%: build/texture-1/bench build/texture-2/bench build/texture-2.8/bench
	mkdir -p build/pictures-texture-$*
	node sim/scene.js build/texture-$*.bin --uv $(join --size= --crowd= --levels=,$(subst -, ,$*))
	build/texture-$(firstword $(subst -, ,$*))/bench scale build/texture-$*.bin build/pictures-texture-$* $(lastword $(subst -, ,$*))
lint:
	verilator --lint-only $(LINT) --top-module sloppy_system -GTEXTURE=0 $(RTL)
	verilator --lint-only $(LINT) --top-module sloppy_system $(RTL)
	verilator --lint-only $(LINT) --top-module sloppy_system -GPIPES=1 $(RTL)
	verilator --lint-only $(LINT) --top-module sloppy_system -GRECIPES=1 $(RTL)
	verilator --lint-only $(LINT) --top-module sloppy_system -GRECIPES=1 -GPIPES=1 $(RTL)
timing:
	mkdir -p build
	yosys -q -p "read_verilog $(RTL) syn/$(TOP).v; chparam -set TEXTURE $(TEXTURE) $(TOP); synth_ecp5 -abc9 -top $(TOP) -json build/$(TOP)-$(TEXTURE).json"
	nextpnr-ecp5 --85k --package CABGA756 --speed 8 --json build/$(TOP)-$(TEXTURE).json --lpf-allow-unconstrained \
	  --freq 200 --timing-allow-fail --seed $(START) --placer-heap-timingweight 40 > build/$(TOP)-$(TEXTURE)-$(START).log 2>&1
	grep 'Max frequency' build/$(TOP)-$(TEXTURE)-$(START).log | tail -1
clean:
	rm -rf build
