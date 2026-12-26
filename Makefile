# make test    random triangles in every mode, circuit against answer key
# make scene   the simulator page's rocks: work table, and pictures in build/pictures
# make lint    warnings from Verilator
# make timing  clock speed on a Lattice ECP5, with Yosys and nextpnr (takes a while)
RTL    := $(wildcard rtl/*.v)
SIM    := sim/bench.cpp sim/golden.h
LAYERS ?= 2
FRAMES ?= 600
SEED   ?= 1
# every multiply and shift keeps only the bits it needs, so unused ones are expected
LINT   := -Wall -Wno-UNUSEDSIGNAL
BUILD   = verilator --cc --exe --build -j 0 -O3 --x-assign unique --x-initial unique $(LINT) --top-module sloppy_machine \
	-GWIDTH=$(1) -GHEIGHT=$(2) -GK=$(LAYERS) -CFLAGS "-O2 -std=c++17 -DWIDTH=$(1) -DHEIGHT=$(2) -DLAYERS=$(LAYERS)" \
	--Mdir $(3) -o bench $(RTL) $(CURDIR)/sim/bench.cpp

.PHONY: all test scene lint timing clean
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
timing:
	mkdir -p build
	yosys -q -p "read_verilog $(RTL) syn/timing_top.v; synth_ecp5 -abc9 -top timing_top -json build/timing.json"
	nextpnr-ecp5 --85k --package CABGA756 --speed 8 --json build/timing.json --lpf-allow-unconstrained \
	  --freq 200 --timing-allow-fail > build/timing.log 2>&1
	grep 'Max frequency' build/timing.log | tail -1
clean:
	rm -rf build
