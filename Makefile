# make test    random triangles in every mode, circuit against answer key
# make scene   the simulator page's rocks: work table, and pictures in build/pictures
# make lint    warnings from Verilator
RTL    := $(wildcard rtl/*.v)
SIM    := sim/bench.cpp sim/golden.h
LAYERS ?= 8
FRAMES ?= 600
SEED   ?= 1
# every multiply and shift keeps only the bits it needs, so unused ones are expected
LINT   := -Wall -Wno-UNUSEDSIGNAL
BUILD   = verilator --cc --exe --build -j 0 -O3 --x-assign unique --x-initial unique $(LINT) --top-module sloppy_machine \
	-GWIDTH=$(1) -GHEIGHT=$(2) -GK=$(LAYERS) -CFLAGS "-O2 -std=c++17 -DWIDTH=$(1) -DHEIGHT=$(2) -DLAYERS=$(LAYERS)" \
	--Mdir $(3) -o bench $(RTL) $(CURDIR)/sim/bench.cpp

.PHONY: all test scene lint clean
all: test scene
build/small-$(LAYERS)/bench: $(RTL) $(SIM)
	mkdir -p $(dir $@) && $(call BUILD,64,48,$(dir $@))
build/full-$(LAYERS)/bench: $(RTL) $(SIM)
	mkdir -p $(dir $@) && $(call BUILD,360,240,$(dir $@))
build/scene.bin: sim/scene.js
	mkdir -p build && node sim/scene.js $@
test: build/small-$(LAYERS)/bench
	$< random $(FRAMES) $(SEED)
scene: build/full-$(LAYERS)/bench build/scene.bin
	mkdir -p build/pictures && $< scene build/scene.bin build/pictures
lint:
	verilator --lint-only $(LINT) --top-module sloppy_machine $(RTL)
clean:
	rm -rf build
