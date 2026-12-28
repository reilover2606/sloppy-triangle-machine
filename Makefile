# The new machine: a model in software, and the first part of its circuit. See README.md
CXXFLAGS := -std=c++17 -O2 -Wall -Wextra
MODEL := chip/model.h chip/game.h chip/squeeze.h chip/sloppy.h $(wildcard old/*.h)
.PHONY: all
all: random doom quake quake3

# Random triangles, against the first machine's answer key
build/random: chip/random.cpp $(MODEL)
	mkdir -p build && $(CXX) $(CXXFLAGS) -o $@ chip/random.cpp
.PHONY: random
random: build/random
	seq 1 8 | xargs -P4 -n1 build/random

# Doom, drawn by the model. Doom's code and Freedoom's levels aren't part of this
# repository (see games/doom/card.c), so this gets them first. To use copies you already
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
build/doom/doom.a: games/doom/card.c games/doom/card.h games/squeezed.h chip/sloppy.h | $(DOOM_CODE)
	mkdir -p build/doom
	+$(MAKE) doom-objects
	$(CC) $(DOOM_FLAGS) -Wall -Wextra -isystem $(DOOM_CODE) -c games/doom/card.c -o build/doom/card.o
	ar rcs $@ build/doom/*.o
# (a make of its own, because the files may only just have arrived)
.PHONY: doom-objects
doom-objects: $(patsubst $(DOOM_CODE)/%.c,build/doom/%.o,$(DOOM_FILES))
build/doom/r_main.o: DOOM_FLAGS += -DR_RenderPlayerView=R_NotThisOne
build/doom/%.o: $(DOOM_CODE)/%.c
	$(CC) $(DOOM_FLAGS) -w -c $< -o $@
build/doom-bench: chip/doom.cpp $(MODEL) build/doom/doom.a
	$(CXX) $(CXXFLAGS) -o $@ chip/doom.cpp build/doom/doom.a -lm
.PHONY: doom
DOOM_RUN ?= frames 3 skip 700 every 100 check try exact mask-24
doom: build/doom-bench | $(WAD)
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
build/quake/quake.a: games/quake/card.c games/quake/host.c games/quake/card.h games/squeezed.h chip/sloppy.h | $(QUAKE_CODE)
	mkdir -p build/quake
	+$(MAKE) quake-objects
	$(CC) $(QUAKE_FLAGS) -Wall -Wextra -isystem $(QUAKE_CODE) -c games/quake/card.c -o build/quake/card.o
	$(CC) $(QUAKE_FLAGS) -Wall -Wextra -isystem $(QUAKE_CODE) -c games/quake/host.c -o build/quake/quake_host.o
	ar rcs $@ build/quake/*.o
.PHONY: quake-objects
quake-objects: $(patsubst $(QUAKE_CODE)/%.c,build/quake/%.o,$(QUAKE_FILES))
build/quake/r_main.o: QUAKE_FLAGS += -DR_RenderView=R_NotThisOne
build/quake/%.o: $(QUAKE_CODE)/%.c
	$(CC) $(QUAKE_FLAGS) -w -c $< -o $@
build/quake-bench: chip/quake.cpp $(MODEL) build/quake/quake.a
	$(CXX) $(CXXFLAGS) -o $@ chip/quake.cpp build/quake/quake.a -lm
.PHONY: quake
QUAKE_RUN ?= frames 3 skip 30 every 100 check try exact mask-24
quake: build/quake-bench | $(QUAKE_DATA)
	mkdir -p build/pictures-quake
	$< $(QUAKE_DATA) build/pictures-quake $(QUAKE_RUN) -- $$(cat chip/quake_walk.txt)
# Quake III, on the small OpenGL in games/gl/: ioquake3's code, and OpenArena's levels. To use your own, name them with QUAKE3_CODE=,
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
build/quake3/quake3.a: games/quake3/host.c games/quake3/host.h games/gl/card.c games/gl/card.h games/squeezed.h chip/sloppy.h | $(QUAKE3_CODE)
	mkdir -p build/quake3
	+$(MAKE) quake3-objects
	$(CC) -O2 -std=gnu99 -Wall -Wextra -c games/gl/card.c -o build/quake3/gl_card.o
	$(CC) $(QUAKE3_FLAGS) -Wall -Wextra $(addprefix -isystem $(QUAKE3_CODE)/,client renderergl1 sys) -c games/quake3/host.c -o build/quake3/host.o
	rm -f $@ && ar rcs $@ build/quake3/*.o
.PHONY: quake3-objects
quake3-objects: $(patsubst %,build/quake3/%.o,$(QUAKE3_NAMES))
# time is the program's around it, so that every run is the same
build/quake3/sys_unix.o: QUAKE3_FLAGS += -DSys_Milliseconds=Sys_NotThisOne -DSys_Sleep=Sys_NorThisOne -DSys_RandomBytes=Sys_NorThat -I$(QUAKE3_CODE)/thirdparty/SDL2-2.32.8/include
build/quake3/%.o: %.c
	$(CC) $(QUAKE3_FLAGS) -w -c $< -o $@
build/quake3-bench: chip/quake3.cpp chip/recipe_text.h $(MODEL) build/quake3/quake3.a
	$(CXX) $(CXXFLAGS) -o $@ chip/quake3.cpp build/quake3/quake3.a -lm -ldl
.PHONY: quake3
QUAKE3_RUN ?= frames 3 skip 200 every 100 check try exact mask-24
quake3: build/quake3-bench | $(QUAKE3_DATA)
	mkdir -p build/pictures-quake3
	$< $(QUAKE3_DATA) $(QUAKE3_GAME) build/pictures-quake3 $(QUAKE3_RUN) -- +demo demo088-test1
# All three with the old and the new sloppiness: numbers, then videos
.PHONY: compare
compare: build/doom-bench build/quake-bench build/quake3-bench | $(WAD) $(QUAKE_DATA) $(QUAKE3_DATA)
	python3 chip/compare.py numbers build/pictures-corrector exact mask-24-one-all mask-24 mask-64 mask-24-x4 guess-0-24 guess-4-24 old-sloppy
	python3 chip/compare.py film build/pictures-corrector old-sloppy mask-24

# The circuit, against the model: random triangles, then three frames of each game. Every pixel has to be the same
LINT := -Wall -Wno-UNUSEDSIGNAL -Wno-PINCONNECTEMPTY
build/circuit/bench: $(wildcard rtl/*.v) sim/circuit.cpp sim/pictures.h $(MODEL)
	mkdir -p build/circuit
	verilator --cc --exe --build -j 0 -O3 --x-assign unique --x-initial unique $(LINT) --top-module square_machine -CFLAGS "-std=c++17 -O2" \
	  --Mdir build/circuit -o bench $(wildcard rtl/*.v) $(CURDIR)/sim/circuit.cpp
# and the whole machine around it, from triangles in memory to a picture in memory
build/whole/bench: $(wildcard rtl/*.v) sim/whole.cpp sim/whole.h sim/memory.h sim/pictures.h $(MODEL)
	mkdir -p build/whole
	verilator --cc --exe --build -j 0 -O3 --x-assign unique --x-initial unique $(LINT) --top-module frame_machine -GWIDTH=200 -GHEIGHT=136 -CFLAGS "-std=c++17 -O2" \
	  --Mdir build/whole -o bench $(wildcard rtl/*.v) $(CURDIR)/sim/whole.cpp
.PHONY: circuit whole circuit-games size
whole: build/whole/bench
	seq 1 8 | xargs -P4 -I% $< % 20
circuit: build/circuit/bench
	seq 1 12 | xargs -P4 -I% $< random % 40
# Their pictures, as the circuit drew them: build/frames/*_circuit.ppm
circuit-games: build/circuit/bench build/doom-bench build/quake-bench build/quake3-bench | $(WAD) $(QUAKE_DATA) $(QUAKE3_DATA)
	mkdir -p build/frames
	build/doom-bench $(WAD) build/frames frames 3 skip 750 every 100 save -- -playdemo demo1 > /dev/null
	build/quake-bench $(QUAKE_DATA) build/frames frames 3 skip 80 every 100 save -- $$(cat chip/quake_walk.txt) > /dev/null
	build/quake3-bench $(QUAKE3_DATA) $(QUAKE3_GAME) build/frames frames 3 skip 250 every 100 save -- +demo demo088-test1 > /dev/null
	ls build/frames/*.tri | xargs -P4 -n1 $< frames
# The games with the whole machine in place of the model: what a frame takes, and every pixel checked
build/machine/Vframe_machine__ALL.a: $(wildcard rtl/*.v)
	mkdir -p build/machine
	verilator --cc --build -j 0 -O3 --x-assign unique --x-initial unique $(LINT) --top-module frame_machine -CFLAGS "-O2" --Mdir build/machine $(wildcard rtl/*.v)
VERILATOR_CODE = $(shell verilator --getenv VERILATOR_ROOT)/include
build/%-circuit-bench: chip/%.cpp $(MODEL) sim/whole.h sim/memory.h build/%-bench build/machine/Vframe_machine__ALL.a
	$(CXX) $(CXXFLAGS) -DCIRCUIT -Ibuild/machine -isystem $(VERILATOR_CODE) -isystem $(VERILATOR_CODE)/vltstd -o $@ chip/$*.cpp build/$*/$*.a build/machine/Vframe_machine__ALL.a build/machine/libverilated.a -lm -ldl -lpthread
.PHONY: benchmark
benchmark: build/doom-circuit-bench build/quake-circuit-bench build/quake3-circuit-bench | $(WAD) $(QUAKE_DATA) $(QUAKE3_DATA)
	python3 chip/benchmark.py time build/benchmark
	python3 chip/benchmark.py table build/benchmark
# How large it is on a Kria's chip, as Yosys counts
size:
	mkdir -p build
	yosys -q -p "read_verilog -DYOSYS rtl/*.v; synth_xilinx -family xcup -top frame_machine; tee -o build/size.txt stat"
	tail -32 build/size.txt
