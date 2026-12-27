/* What Quake needs from a computer, with no screen, sound, keyboard or mouse. It takes
 * the place of quakegeneric.c. Like card.c, it is under Quake's license, the GNU General
 * Public License, version 2 or later. */
#include "quakedef.h"
#include "quakegeneric.h"
#include "card.h"

/* Quake keeps distances between its data and its memory in 32 bits, so this must not be
 * far away from the rest of the program, as memory from malloc would be. */
static byte pool[256 << 20];

void QG_Init(void) {}
void QG_Quit(void) {}
int QG_GetKey(int *down, int *key) { (void)down; (void)key; return 0; }
void QG_GetMouseMove(int *x, int *y) { *x = *y = 0; }
void QG_GetJoyAxes(float *axes) { int i; for (i = 0; i < QUAKEGENERIC_JOY_MAX_AXES; i++) axes[i] = 0; }
void QG_DrawFrame(void *pixels) { (void)pixels; card_frame(card_list()); }

void quake_start(const char *directory, const char *commands) {
  static quakeparms_t parms;
  static char *none[] = {(char *)"quake", 0};
  parms.membase = pool; parms.memsize = sizeof pool; parms.basedir = (char *)directory;
  COM_InitArgv(1, none);
  parms.argc = com_argc; parms.argv = com_argv;
  Host_Init(&parms);
  quake_command(commands);
}
void quake_command(const char *command) { Cbuf_AddText((char *)command); Cbuf_AddText("\n"); }
void quake_run(double seconds) { Host_Frame((float)seconds); }
double quake_time(void) { return cls.state == ca_connected && cls.signon == SIGNONS ? cl.time : 0; }
