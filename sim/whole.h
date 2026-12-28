// Draws whole pictures with rtl/frame_machine.v: from triangles in memory to a picture in memory, with a memory that takes its time. See memory.h
#pragma once
#include "memory.h"
#include "../chip/model.h"
#include "Vframe_machine.h"
#include "verilated.h"

struct Counted { double ms = 0; uint32_t triangles = 0, copies = 0, visits = 0, backs = 0, reads = 0, sorting = 0; uint64_t clocks = 0, read_beats = 0, write_beats = 0; };

// The clock is what Vivado says it reaches on a Kria K26, 256.2 MHz, rounded down. Memory is as in the first machine's benchmark: 250 ns until an answer, 50 ns more for another row
enum { MHZ = 256 };
static const Speed DDR{"", (MHZ * 250 + 999) / 1000, (MHZ * 50 + 999) / 1000, 1};

class Whole {
 public:
  // memory has the triangles and textures, and from spare on, a multiple of 4096, SPARE bytes for the machine's own things
  static constexpr uint32_t SORT = 65536 * 64, SPARE = SORT + (4u << 20);
  Whole(std::vector<uint8_t>& memory, uint32_t spare, bool chaos = false) : ram(memory, DDR), spare(spare) { ram.chaos = chaos; reset(); }
  void reset() { m.clk = 0; m.reset = 1; m.draw_valid = m.end_frame = 0; for (int i = 0; i < 20; i++) tick(); m.reset = 0; for (int i = 0; !m.ready_for_frame; i++) { tick(); if (i > 100000) fail("it doesn't get ready"); } for (int i = 0; i < 5000; i++) tick(); }
  // colors: the budget, 0 for exact. The time is from handing over the list until the last pixel is in memory
  std::vector<Pixel> draw(uint32_t list, uint32_t count, int W, int H, int colors, bool blend, Counted* n = nullptr, int wobbly = 0) {
    m.single = !colors; m.blend = blend; m.wobbly = uint8_t(wobbly); m.colors = uint8_t(colors ? colors : 24); m.sort_base = spare; m.picture_base = spare + SORT;
    const uint64_t from = clocks, read = ram.read_beats, wrote = ram.write_beats;
    m.draw_valid = 1; m.draw_addr = list; m.draw_count = count; m.eval();
    while (!m.draw_ready) tick();
    tick(); m.draw_valid = 0; m.end_frame = 1; tick(); m.end_frame = 0;
    while (!m.frame_done) { tick(); if (clocks - from > 200000000) fail("it hangs"); }
    if (m.out_of_room) fail("there was no room for sorting");
    if (n) *n = Counted{double(clocks - from) / (MHZ * 1000.), m.n_triangles, m.n_copies, m.n_visits, m.n_backs, m.n_reads, m.n_sort_clocks, clocks - from, ram.read_beats - read, ram.write_beats - wrote};
    tick();
    std::vector<Pixel> out(size_t(W * H));
    const int wide = (W + 63) / 64 * 64;
    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) {
      const uint8_t* p = ram.at(spare + SORT + uint32_t(y * wide + x) * 4);
      out[size_t(y * W + x)] = {p[2], p[1], p[0], uint16_t(p[3])};
    }
    return out;
  }
  // where two pictures differ, or nothing
  static std::string compare(const std::vector<Pixel>& want, const std::vector<Pixel>& got, int W) {
    size_t bad = 0, first = 0;
    auto same = [](const Pixel& a, const Pixel& b) { return a.r == b.r && a.g == b.g && a.b == b.b && std::min<int>(a.back, 255) == b.back; };
    for (size_t i = 0; i < want.size(); i++) if (!same(want[i], got[i]) && !bad++) first = i;
    if (!bad) return "";
    const Pixel &a = want[first], &b = got[first]; char s[200];
    snprintf(s, sizeof s, "%zu pixels differ. The first is %zu,%zu: the model has %d %d %d %d, the circuit %d %d %d %d", bad, first % size_t(W), first / size_t(W), a.r, a.g, a.b, a.back, b.r, b.g, b.b, b.back);
    return s;
  }
 private:
  Vframe_machine m; Memory<Vframe_machine> ram; uint32_t spare; uint64_t clocks = 0;
  void tick() { ram.before(&m); m.clk = 1; m.eval(); m.clk = 0; m.eval(); clocks++; if (!ram.problem.empty()) fail(ram.problem); }
  [[noreturn]] static void fail(const std::string& why) { printf("FAILED: %s\n", why.c_str()); fflush(stdout); exit(1); }
};
