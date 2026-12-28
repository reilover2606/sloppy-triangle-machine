/* The rocks on a KV260 board, without an operating system. It draws the scene
 * exactly, with each way of being sloppy, and in a few styles if the chip was
 * built with recipes. It prints the real times next to the
 * simulated ones, and checks every pixel against the simulation. Then it keeps
 * drawing, and goes on to the next every few seconds. */
#include <stdio.h>
#include "../demo.h"
#include "display.h"
#include "xil_cache.h"
#include "xparameters.h"
#include "xiltimer.h"
#include "xuartps_hw.h"

#define MACHINE ((sloppy_t)0x80000000u)
#define MEMORY 0x10000000u                             /* far above this program, which sits at 0 */
#define ROOM (256u << 20)
enum { FRAMES = 20 };

void *demo_memory(uint32_t address) { return (void *)(uintptr_t)address; }
void demo_flush(uint32_t address, uint32_t bytes) { Xil_DCacheFlushRange((INTPTR)address, (INTPTR)bytes); }
void demo_refresh(uint32_t address, uint32_t bytes) { Xil_DCacheInvalidateRange((INTPTR)address, (INTPTR)bytes); }
uint64_t demo_ns(void) {
  XTime t;
  XTime_GetTime(&t);
  return t / COUNTS_PER_SECOND * 1000000000u + t % COUNTS_PER_SECOND * 1000000000u / COUNTS_PER_SECOND;
}

static demo scene;
static int stop(const char *why) {
  printf("STOPPED: %s\r\nstatus 0x%02x\r\n", why, (unsigned)sloppy_status(MACHINE));
  return 1;
}
static void show_display(void) {
  const char *wrong = display_start();
  if (wrong) printf("No picture: %s. Everything else still works. Press d to try again.\r\n", wrong);
  else printf("The monitor is connected.\r\n");
}

int main(void) {
  const char *wrong;
  demo_result r;
  int k, i, order = 0, right = 1;
  uint32_t missed;
  uint64_t switched;
  setvbuf(stdout, NULL, _IONBF, 0);
  printf("\r\nSloppy triangle machine\r\nLooking for it. If nothing follows, the chip doesn't have the design.\r\n");
  if (!sloppy_found(MACHINE)) return stop("something else answers at its address");
  printf("Found. Making the rocks and their textures...\r\n");
  if ((wrong = demo_prepare(&scene, MACHINE, MEMORY, ROOM))) return stop(wrong);
  if ((wrong = demo_draw(&scene, 0, &r))) return stop(wrong);
  sloppy_screen(MACHINE, 1, DEMO_SKY);
  show_display();

  missed = SLOPPY_READ(MACHINE, SLOPPY_MISSED);
  printf("\r\n%-22s %9s %9s %9s %14s  %s\r\n", "setting", "triangles", "ms", "a second", "simulated ms", "picture");
  if (scene.settings == DEMO_PLAIN) printf("(This chip was built without recipes, so it has no styles.)\r\n");
  for (k = 0; k < scene.settings; k++) {
    uint64_t ns = 0, clocks = 0; int same = 1;
    for (i = 0; i < FRAMES; i++) {
      if ((wrong = demo_draw(&scene, k, &r))) return stop(wrong);
      ns += r.ns; clocks += r.clocks; same &= r.checksum == demo_settings[k].checksum;
    }
    printf("%-22s %9u %9.1f %9.1f %14.1f  %s\r\n", demo_settings[k].name, (unsigned)r.triangles, ns / 1e6 / FRAMES, 1e9 * FRAMES / ns,
           demo_settings[k].ms, !scene.compare ? "not compared" : same ? "right" : "WRONG");
    right &= same;
    if (k == scene.settings - 1) printf("The machine runs at %.1f MHz. The simulated times are for 150, and eight cooks.\r\n", clocks * 1e3 / ns);
  }
  if (scene.compare) printf(right ? "Every pixel is the same as in the simulation.\r\n" : "Some pixels differ from the simulation.\r\n");
  printf("Screen frames that memory was too slow for: %u\r\n", (unsigned)(SLOPPY_READ(MACHINE, SLOPPY_MISSED) - missed));

  printf("\r\nNow switching between exact, sloppy and the styles. The sky should be orange-yellow and the rocks purple when it says exact.\r\n"
         "Keys: c for the next color order, d to set up the monitor again.\r\n");
  for (k = 0;; k = k == 0 ? DEMO_PLAIN - 1 : k + 1 < scene.settings ? k + 1 : 0) {
    printf("%s\r\n", demo_settings[k].name);
    for (switched = demo_ns(); demo_ns() - switched < 4000000000u;) {
      if ((wrong = demo_draw(&scene, k, &r))) return stop(wrong);
      if (XUartPs_IsReceiveData(STDIN_BASEADDRESS)) {
        const u8 key = XUartPs_RecvByte(STDIN_BASEADDRESS);
        if (key == 'c') { order = (order + 1) % DISPLAY_ORDERS; display_colors(order); printf("color order %d\r\n", order); }
        if (key == 'd') show_display();
      }
    }
  }
}
