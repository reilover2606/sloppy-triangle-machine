// What the three games have in common here: options, drawing a frame with the model, comparing it with the old machine, and saving pictures.
//
// Counting from when the game starts, 30 frames a second, and after the first `skip`, it draws one frame in `every`, `frames` in all. movie: it saves them as movie_00000.ppm and on.
//   check            the old machine's exact answer key draws the frame too. At the exact setting every pixel has to be the same, and at any other that leaves nothing wrong
//   save             saves each frame's triangles and textures too, for sim/circuit.cpp
//   time             the circuit draws it too, at every setting it has (exact, and mask-C-chip), and says how long that took. Every pixel has to be like the model's. Only in the
//                    benches with -circuit of their name
//   unsqueezed       textures stay as they are, instead of an eighth of the size. squeezed N: only those at least N texels wide are squeezed
//   try NAME ...     settings to draw it with: exact, or guess or mask with numbers, see dial() below. One picture and one line for each
#pragma once
#include <unistd.h>
#include <cstdio>
#include <fstream>
#include <string>
#include "model.h"
#include "squeeze.h"
#ifdef CIRCUIT
#include "../sim/whole.h"
#endif

enum { WIDTH = 1024, HEIGHT = 768 };
extern "C" { int card_squeezed = 8; uint64_t card_squeeze(const uint32_t* texels, int glows) { return sloppy::Squeezer::block(texels, glows); } }     // see games/squeezed.h
[[noreturn]] inline void die(const std::string& why) { printf("FAILED: %s\n", why.c_str()); fflush(stdout); _exit(1); }

struct Game {
  const char* name;
  std::string out; std::vector<std::string> tries;
  int want = 3, skip = 30, every = 100, seen = 0, drawn = 0;
  bool save = false, movie = false, timed = false, check = false, sharp = false;
  uint32_t list, paint, paint_bytes;
  std::vector<uint8_t> memory;
  struct Total { Work work; double off = 0, worst = 0; };
  std::vector<Total> total;
#ifdef CIRCUIT
  std::unique_ptr<Whole> machine;
#endif

  Game(const char* name, uint32_t list_bytes, uint32_t paint_bytes) : name(name), list(0x100000), paint(list + list_bytes), paint_bytes(paint_bytes) {}
  uint8_t* at(uint32_t a) { return &memory[a]; }
  void flush(uint32_t a, uint32_t n) const { if (a + size_t(n) > memory.size()) die(std::string(name) + "'s side writes past the end of memory"); }

  // exact; mask-C, with colors up to C of 255 off; guess-E-C, and up to E pixels of a square wrong. With x4 or x8 at the end the squares are that large.
  // Before that, late, corner, slopes, places or own: see Dial. chip: all five, as the circuit has it. chip-shared: the first four, as it was before textures were blended
  // At the very end, blend: textures are blended, and same: see Dial
  // After all that, wobblyN: corners may be up to N pixels off, 1, 2, 4, 8, 16 or 32. See snapped in model.h
  // Before that, one: see-through pixels are sorted in one by one, and all: hidden blocks get visits too
  // old-sloppy: the old machine's answer key, 4 pixels and 4x4 colors and light, as in the benchmark on the branch `shaders`
  static Dial dial(const std::string& s) {
    Dial d; if (s == "old-sloppy") return d;
    std::vector<std::string> part(1);
    for (char c : s) if (c == '-') part.emplace_back(); else part.back() += c;
    if (part.size() > 1 && !part.back().compare(0, 6, "wobbly")) {
      for (int w = 2; w < 8; w++) if (part.back() == "wobbly" + std::to_string(1 << (w - 2))) d.wobbly = w;
      if (!d.wobbly) die("there is no setting " + s);
      part.pop_back();
    }
    if (part.size() > 1 && part.back() == "same") { d.same = true; part.pop_back(); }
    if (part.size() > 1 && part.back() == "blend") { d.blend = true; part.pop_back(); }
    if (part.back() == "x4" || part.back() == "x8") { d.side = part.back()[1] - '0'; part.pop_back(); }
    const bool shared = part.size() > 2 && part.back() == "shared"; if (shared) part.pop_back();
    if (part.back() == "chip") { d.late = d.corner = d.slopes = d.places = true; d.own = !shared; part.pop_back(); }
    for (;;) if (part.size() > 1 && part.back() == "late") { d.late = true; part.pop_back(); } else if (part.size() > 1 && part.back() == "corner") { d.corner = true; part.pop_back(); }
      else if (part.size() > 1 && part.back() == "slopes") { d.slopes = true; part.pop_back(); } else if (part.size() > 1 && part.back() == "places") { d.places = true; part.pop_back(); }
      else if (part.size() > 1 && part.back() == "own") { d.own = true; part.pop_back(); } else break;
    if (part.back() == "all") { d.look = false; part.pop_back(); }
    if (!part.empty() && part.back() == "one") { d.four = false; part.pop_back(); }
    if (part.empty()) die("there is no setting " + s);
    if (part[0] == "exact" && part.size() == 1) return d;
    if (part[0] == "mask" && part.size() == 2) { d.colors = atoi(part[1].c_str()); return d; }
    if (part[0] == "guess" && part.size() == 3) { d.mask = false; d.edges = atoi(part[1].c_str()); d.colors = atoi(part[2].c_str()); return d; }
    die("there is no setting " + s);
  }
  int options(int argc, char** argv, int i) {
    for (; i < argc && std::string(argv[i]) != "--"; i++) {
      const std::string a = argv[i];
      auto number = [&] { return i + 1 < argc ? std::max(0, atoi(argv[++i])) : 0; };
      if (a == "frames") want = std::max(1, number()); else if (a == "skip") skip = number(); else if (a == "every") every = std::max(1, number());
      else if (a == "movie") movie = true; else if (a == "save") save = true; else if (a == "check") check = true; else if (a == "time") timed = true; else if (a == "sharp") sharp = true; else if (a == "unsqueezed") card_squeezed = 0; else if (a == "squeezed") card_squeezed = number();
      else if (a == "try") { while (i + 1 < argc && std::string(argv[i + 1]) != "--") { tries.push_back(argv[++i]); dial(tries.back()); } }
      else die("don't know what " + a + " means");
    }
    if (tries.empty()) tries.push_back("exact");
    total.resize(tries.size());
    memory.assign(size_t(paint) + paint_bytes, 0);
#ifdef CIRCUIT
    if (timed) { memory.resize(memory.size() + Whole::SPARE); machine.reset(new Whole(memory, paint + paint_bytes)); }
#else
    if (timed) die("this bench has no circuit in it");
#endif
    return i;
  }
  void picture(const std::string& file, const std::vector<Pixel>& p) const {
    std::ofstream f(out + "/" + file, std::ios::binary); f << "P6\n" << int(WIDTH) << " " << int(HEIGHT) << "\n255\n";
    std::vector<char> b; b.reserve(p.size() * 3);
    for (auto& q : p) { b.push_back(char(q.r)); b.push_back(char(q.g)); b.push_back(char(q.b)); }
    f.write(b.data(), long(b.size()));
    if (!f) die("can't write to " + out);
  }
  static double apart(const std::vector<Pixel>& a, const std::vector<Pixel>& b) {
    double off = 0;
    for (size_t i = 0; i < a.size(); i++) off += std::abs(a[i].r - b[i].r) + std::abs(a[i].g - b[i].g) + std::abs(a[i].b - b[i].b);
    return off / double(a.size() * 3) / 2.55;
  }
  // the game has finished a frame, with n triangles in the list
  void frame(int n) {
    const int now = seen++ - skip;
    if (now < 0 || now % every) return;
    std::vector<Tri> tris;
    for (int i = 0; i < n; i++) tris.push_back(triangle_at(at(list + uint32_t(i) * 64)));
    if (save) {
      const std::string file = out + "/" + name + "_" + std::to_string(drawn);
      std::ofstream f(file + ".tri", std::ios::binary); f.write((const char*)at(list), n * 64L);
      std::ofstream t(file + ".tex", std::ios::binary);                  // memory, but only pages with something in them: where each is, then its 4096 bytes
      for (uint32_t a = paint & ~4095u; a + size_t(4096) <= memory.size(); a += 4096) if (std::any_of(at(a), at(a) + 4096, [](uint8_t b) { return b != 0; })) { t.write((const char*)&a, 4); t.write((const char*)at(a), 4096); }
      if (!f || !t) die("can't write to " + out);
    }
    std::vector<Pixel> exact;
    if (check || tries.size() > 1 || tries[0] != "exact") {              // to compare with
      Model m(WIDTH, HEIGHT, memory.data());
      for (const Tri& t : tris) m.draw(t, Dial());
      exact = m.finish();
    }
    if (check) {
      Golden g(WIDTH, HEIGHT, 2); g.memory = memory.data(); Config c; c.textures = 1;
      for (const Tri& t : tris) g.draw(t, c);
      const auto want_it = g.finish();
      for (size_t i = 0; i < want_it.size(); i++) if (!(want_it[i] == exact[i])) {
        const Pixel &a = want_it[i], &b = exact[i];
        die("frame " + std::to_string(seen) + ", pixel " + std::to_string(i % WIDTH) + "," + std::to_string(i / WIDTH) + ": the old machine has " + std::to_string(a.r) + " " + std::to_string(a.g) + " " + std::to_string(a.b) +
            ", this one " + std::to_string(b.r) + " " + std::to_string(b.g) + " " + std::to_string(b.b));
      }
    }
    std::vector<Pixel> smooth;                                           // the same with blended textures
    if (tries.size() > 1 || tries[0] != "exact") for (const std::string& s : tries) if (smooth.empty() && dial(s).blend) {
      Dial b; b.blend = true; Model m(WIDTH, HEIGHT, memory.data());
      for (const Tri& t : tris) m.draw(t, b);
      smooth = m.finish();
    }
    for (size_t k = 0; k < tries.size(); k++) {
      const Dial d = dial(tries[k]);
      Model m(WIDTH, HEIGHT, memory.data());
      std::vector<Pixel> p;
      if (tries[k] == "old-sloppy") {
        Golden g(WIDTH, HEIGHT, 2); g.memory = memory.data(); Config c; c.textures = 1; c.budget = 64; c.coarse = c.coarse_light = true;
        for (const Tri& t : tris) g.draw(t, c);
        p = g.finish(); m.work.old_visits = m.work.clocks = g.n.ztests;
      } else { for (const Tri& t : tris) m.draw(t, d); p = m.finish(); }
#ifdef CIRCUIT
      if (timed && tries[k] != "old-sloppy" && d.mask && d.side == 2 && !d.same && (!d.colors || (d.late && d.corner && d.slopes && d.places && d.own && d.colors < 256))) {
        Counted c;
        machine->reset();                                                // it remembers textures, and the game may have changed them
        const std::string wrong = Whole::compare(p, machine->draw(list, uint32_t(n), WIDTH, HEIGHT, d.colors, d.blend, &c, d.wobbly), WIDTH);
        if (!wrong.empty()) die("frame " + std::to_string(seen) + ", " + tries[k] + ": " + wrong);
        printf("time %s %d %.3f ms, %u triangles, %u in pieces, %u visits, %u sent back, %u blocks of texels read, %.3f ms sorting, %llu beats read, %llu written\n", tries[k].c_str(), seen, c.ms, c.triangles, c.copies, c.visits, c.backs, c.reads,
               c.sorting / (MHZ * 1000.), (unsigned long long)c.read_beats, (unsigned long long)c.write_beats);
        fflush(stdout);
      }
#endif
      const double off = exact.empty() ? 0 : apart(d.blend ? smooth : exact, p);
      if (check && tries[k] != "old-sloppy" && !d.wobbly && !d.edges && !d.colors && !(p == (d.blend ? smooth : exact))) die(tries[k] + " should leave nothing wrong, but it isn't like exact in frame " + std::to_string(seen));
      char file[96];
      if (movie) snprintf(file, sizeof file, "movie_%05d.ppm", drawn); else snprintf(file, sizeof file, "%s_%03d_%s.ppm", name, drawn, tries[k].c_str());
      picture(file, p);
      Total& t = total[k]; Work& w = t.work; const Work& v = m.work;
      w.triangles += v.triangles; w.old_visits += v.old_visits; w.squares += v.squares; w.shapes += v.shapes; w.colors += v.colors; w.clocks += v.clocks; w.glass += v.glass; w.hidden += v.hidden; w.merges += v.merges; w.blocks += v.blocks; w.skipped += v.skipped;
      t.off += off; t.worst = std::max(t.worst, off);
    }
    if (++drawn < want) return;
    printf("%s, %d frames%s. Averages, in thousands:\n", name, drawn, check ? ", and exact is the same as the old machine, every pixel" : "");
    printf("%-16s %9s %9s %9s %9s %9s %9s %9s %9s %9s %9s %9s %8s %8s\n", "", "triangles", "old", "clocks", "squares", "hidden", "shapes", "colors", "glass", "merges", "blocks", "skipped", "saved", "off");
    for (size_t k = 0; k < tries.size(); k++) {
      const Work& w = total[k].work; auto per = [&](uint64_t v) { return double(v) / drawn / 1000; };
      printf("%-16s %9.1f %9.0f %9.0f %9.0f %9.0f %9.0f %9.0f %9.0f %9.0f %9.1f %9.1f %7.2fx %7.2f%%\n", tries[k].c_str(), per(w.triangles), per(w.old_visits), per(w.clocks), per(w.squares), per(w.hidden), per(w.shapes), per(w.colors), per(w.glass), per(w.merges), per(w.blocks), per(w.skipped),
             double(w.old_visits) / double(w.clocks), total[k].off / drawn);
    }
    fflush(stdout); _exit(0);
  }
};
