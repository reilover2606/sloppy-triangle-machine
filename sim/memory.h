// A simple model of DDR memory behind an AXI4 port, in the machine's clocks.
//
// One data bus is shared by reads and writes. It carries a 16-byte beat every
// "beat" clocks. Memory is split into 16 banks, each with one 8 KB row open at a
// time; touching another row costs "row" clocks in that bank. Every request also
// takes "latency" clocks to get there and back. Bursts are served in the order
// they arrive, reads and writes taking turns.
#pragma once
#include <cstdint>
#include <cstring>
#include <deque>
#include <random>
#include <vector>

struct Speed { const char* name; int latency, row, beat; };

template <class M> struct Memory {
  std::vector<uint8_t> own;
  std::vector<uint8_t>& bytes;        // another port to the same memory shares these
  Speed speed;
  bool chaos = false;                 // say no at random, to test the handshakes
  uint64_t read_beats = 0, write_beats = 0;
  uint32_t from = 0, to = 0; uint64_t beats_between = 0;            // how much is read there
  std::string problem;                // a broken rule

  Memory(size_t size, Speed s) : own(size), bytes(own), speed(s) {}
  template <class N> Memory(Memory<N>& other, Speed s) : bytes(other.bytes), speed(s) {}
  uint8_t* at(uint32_t a) { return &bytes[a]; }
  // writes the machine has sent but not had confirmed
  bool writing() const { return !write_addrs.empty() || !write_data.empty() || !answers.empty(); }

  // Call once a clock before the rising edge, with the machine's outputs settled.
  // It decides what the machine sees at that edge.
  void before(M* m) {
    if (m->reset) { m->arready = m->awready = m->wready = m->rvalid = m->bvalid = 0; m->eval(); return; }   // its outputs mean nothing yet
    m->arready = reads.size() < 8 && maybe();
    m->awready = write_addrs.size() < 8 && maybe();
    m->wready  = write_data.size() < 32 && maybe();
    m->rvalid = !returning.empty() && returning.front().when <= now && maybe();
    if (m->rvalid) memcpy(&m->rdata[0], at(returning.front().addr), 16);
    else for (int i = 0; i < 4; i++) m->rdata[i] = 0xdeadbeef;
    m->bvalid = !answers.empty() && answers.front() <= now && maybe();
    m->eval();
    if (m->arvalid && m->arready) { check(m->araddr, m->arlen); reads.push_back({m->araddr, m->arlen + 1u, now}); }
    if (m->awvalid && m->awready) { check(m->awaddr, m->awlen); write_addrs.push_back({m->awaddr, m->awlen + 1u, now}); }
    if (m->wvalid && m->wready) {
      Beat b; memcpy(b.data, &m->wdata[0], 16); b.last = m->wlast; write_data.push_back(b);
      if (b.last) whole_bursts++;
    }
    if (m->rvalid && m->rready) returning.pop_front();
    if (m->bvalid && m->bready) answers.pop_front();
    serve();
    now++;
  }

 private:
  struct Burst { uint32_t addr, beats; uint64_t arrived; };
  struct Beat { uint8_t data[16]; bool last; };
  struct Return { uint32_t addr; uint64_t when; };
  std::deque<Burst> reads, write_addrs;
  std::deque<Beat> write_data;
  std::deque<Return> returning;
  std::deque<uint64_t> answers;
  int whole_bursts = 0;
  uint64_t now = 0, bus_free = 0, bank_free[16] = {};
  int64_t open_row[16] = {-1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1};
  bool wrote_last = false;
  std::mt19937 rng{12345};

  bool maybe() { return !chaos || rng() % 3 != 0; }
  void check(uint32_t a, uint32_t len) {
    const uint32_t end = a + (len + 1) * 16;
    if (a % 16) problem = "address isn't a multiple of 16";
    if (a / 4096 != (end - 1) / 4096) problem = "burst crosses a 4 KB line";
    if (end > bytes.size()) problem = "address is outside memory";
  }
  void serve() {
    // plan a little ahead, so the bus can be kept busy
    if (!problem.empty() || bus_free > now + 32) return;
    const bool w = !write_addrs.empty() && whole_bursts > 0, r = !reads.empty();
    if (!w && !r) return;
    const bool write = w && (!r || !wrote_last);
    wrote_last = write;
    Burst b = write ? write_addrs.front() : reads.front();
    (write ? write_addrs : reads).pop_front();
    const int bank = b.addr / 8192 % 16; const int64_t row = b.addr / 8192 / 16;
    uint64_t start = std::max({now, bus_free, bank_free[bank] + (open_row[bank] == row ? 0 : speed.row)});
    open_row[bank] = row;
    bus_free = start + uint64_t(b.beats) * speed.beat;
    bank_free[bank] = bus_free;
    if (write) {
      for (uint32_t i = 0; i < b.beats; i++) {
        memcpy(at(b.addr + 16 * i), write_data.front().data, 16);
        if (write_data.front().last != (i + 1 == b.beats)) problem = "wlast is in the wrong place";
        write_data.pop_front();
      }
      whole_bursts--; write_beats += b.beats;
      answers.push_back(bus_free + speed.latency);
    } else {
      for (uint32_t i = 0; i < b.beats; i++)
        returning.push_back({b.addr + 16 * i, start + uint64_t(i + 1) * speed.beat + speed.latency});
      read_beats += b.beats;
      if (b.addr >= from && b.addr < to) beats_between += b.beats;
    }
  }
};
