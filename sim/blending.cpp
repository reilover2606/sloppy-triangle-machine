// How far two see-through layers a pixel are from as many as it takes, for effects as games have them: fire and sparks that add light, smoke that
// hides, and dark marks, in random order. Compares the rule the circuit had before, which keeps one of the two closest layers' colors, with
// one that keeps what a layer adds and how much it hides.
#include <cstdio>
#include <random>
#include "golden.h"

int main() {
  const int W = 16, H = 16, ROUNDS = 1500;
  printf("%-34s%8s %22s %22s %22s\n", "", "", "the old rule, 2 layers", "mixing, 2 layers", "mixing, 3 layers");
  printf("%-34s%8s %22s %22s %22s\n", "what", "layers", "average   worst 1%", "average   worst 1%", "average   worst 1%");
  struct Kind { const char* name; int add, smoke, dark; };
  for (const Kind kind : {Kind{"glass and smoke", 0, 1, 0}, Kind{"only added light", 1, 0, 0}, Kind{"fire in smoke", 1, 1, 0}, Kind{"everything", 2, 2, 1}})
    for (int most : {2, 4, 8, 16}) for (int squares = 0; squares < 2; squares++) {
      std::mt19937 rng(5);
      std::vector<double> off[3];
      for (int round = 0; round < ROUNDS; round++) {
        std::vector<Tri> list;
        for (int i = 0; i <= most; i++) {
          Tri t;
          const int x[3] = {-600, 1400, -600}, y[3] = {-600, -600, 1400};
          const int which = i ? int(rng() % unsigned(kind.add + kind.smoke + kind.dark)) : -1;
          const bool add = which >= 0 && which < kind.add, dark = which >= kind.add + kind.smoke;
          const int z = i ? 1000 + int(rng() % 60000) : 500, bright = 60 + int(rng() % 196);
          for (int k = 0; k < 3; k++) { t.x[k] = x[k]; t.y[k] = y[k]; t.z[k] = z; }
          for (int c = 0; c < 3; c++) for (int k = 0; k < 3; k++)
            t.c[k][c] = uint8_t(i ? add ? bright >> c : dark ? 0 : k ? t.c[0][c] : bright - int(rng() % 40) : k ? t.c[0][c] : rng() % 200);
          t.opacity = i ? add ? 20 + int(rng() % 120) : 20 + int(rng() % 180) : 0; t.adds = add;
          list.push_back(t);
        }
        std::shuffle(list.begin(), list.end(), rng);
        Pixel got[4];
        for (int way = 0; way < 4; way++) {                       // the first is what it should be
          Config c; c.wide = c.squares = squares; c.mixing = way != 1;
          Golden g(W, H, way == 0 ? 64 : way == 3 ? 3 : 2);
          for (const Tri& t : list) {
            Tri u = t;
            if (way == 1 && t.adds) { u.adds = false; }             // the nearest there is: glass of that color
            g.draw(u, c);
          }
          got[way] = g.finish()[W * 5 + 5];
        }
        for (int way = 0; way < 3; way++) {
          const Pixel &a = got[0], &b = got[way + 1];
          off[way].push_back((std::abs(a.r - b.r) + std::abs(a.g - b.g) + std::abs(a.b - b.b)) / 3.);
        }
      }
      printf("%-34s%8d", (std::string(kind.name) + (squares ? ", as light" : "")).c_str(), most);
      for (auto& o : off) {
        double sum = 0; for (double v : o) sum += v;
        std::sort(o.begin(), o.end());
        printf("    %8.1f %10.1f", sum / double(o.size()), o[o.size() * 99 / 100]);
      }
      printf("\n");
    }
}
