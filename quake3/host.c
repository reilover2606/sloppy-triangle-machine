/* What Quake III's engine needs from a computer, with no screen, sound, keyboard or mouse. It takes the place of the files in ioquake3's sys/ and
 * sdl/, apart from sys_unix.c. The renderer is ioquake3's own, and draws with the small OpenGL in ../gl/card.c.
 *
 * It follows ioquake3's sdl_glimp.c and sys_main.c, so unlike most of this repository it is under their license: you can redistribute it and/or modify it under
 * the terms of the GNU General Public License as published by the Free Software Foundation, either version 2 of the License, or (at your option) any
 * later version. It comes without any warranty. */
#include "client.h"
#include "tr_local.h"
#include "snd_local.h"
#include "sys_local.h"
#include "../gl/card.h"
#include "host.h"
#include <sys/stat.h>
#include <unistd.h>

static int clock_ms = 1000, screen_width, screen_height;
static char binary_path[MAX_OSPATH], install_path[MAX_OSPATH];

/* ---- time goes by as the program around it says, so that every run is the same ---- */
int Sys_Milliseconds(void) { return clock_ms; }
void Sys_Sleep(int ms) { (void)ms; }
qboolean Sys_RandomBytes(byte *to, int n) { static unsigned s = 1; int i; for (i = 0; i < n; i++) { s = s * 1103515245u + 12345u; to[i] = (byte)(s >> 16); } return qtrue; }

/* ---- the program ---- */
void Sys_SetBinaryPath(const char *path) { Q_strncpyz(binary_path, path, sizeof binary_path); }
char *Sys_BinaryPath(void) { return binary_path; }
void Sys_SetDefaultInstallPath(const char *path) { Q_strncpyz(install_path, path, sizeof install_path); }
char *Sys_DefaultInstallPath(void) { return install_path; }
char *Sys_DefaultAppPath(void) { return binary_path; }
char *Sys_ConsoleInput(void) { return NULL; }
char *Sys_GetClipboardData(void) { return NULL; }
void Sys_InitPIDFile(const char *g) { (void)g; }
void Sys_RemovePIDFile(const char *g) { (void)g; }
qboolean Sys_OpenFolderInFileManager(const char *p, qboolean c) { (void)p; (void)c; return qfalse; }
void Sys_Quit(void) { printf("the game has ended\n"); fflush(stdout); _exit(1); }
void Sys_SigHandler(int s) { printf("FAILED: Quake III got signal %d\n", s); fflush(stdout); _exit(1); }
void Sys_Init(void) { Cvar_Set("arch", "sloppy"); Cvar_Set("username", "player"); }
void Sys_AnsiColorPrint(const char *m) { (void)m; }
void Sys_Print(const char *m) { static int loud = -1; if (loud < 0) loud = getenv("QUAKE3_TALKS") != NULL; if (loud) fputs(m, stdout); }
void Sys_Error(const char *f, ...) { va_list a; va_start(a, f); printf("FAILED: Quake III: "); vprintf(f, a); printf("\n"); va_end(a); fflush(stdout); _exit(1); }
int Sys_FileTime(char *path) { struct stat s; return stat(path, &s) == -1 ? -1 : (int)s.st_mtime; }
cpuFeatures_t Sys_GetProcessorFeatures(void) { return 0; }
/* The game's rules and its status bar come as programs for a machine of their own, and not from files of this computer's */
void Sys_UnloadDll(void *h) { (void)h; }
void *Sys_LoadDll(const char *n, qboolean s) { (void)n; (void)s; return NULL; }
void *Sys_LoadGameDll(const char *n, vmMainProc *e, intptr_t (*c)(intptr_t, ...)) { (void)n; (void)e; (void)c; return NULL; }

/* ---- keys and sound ---- */
void IN_Init(void *w) { (void)w; }
void IN_Frame(void) {}
void IN_Shutdown(void) {}
void IN_Restart(void) {}
void S_Init(void) {}
void S_Shutdown(void) {}
void S_StartSound(vec3_t o, int e, int c, sfxHandle_t s) { (void)o; (void)e; (void)c; (void)s; }
void S_StartLocalSound(sfxHandle_t s, int c) { (void)s; (void)c; }
void S_StartBackgroundTrack(const char *i, const char *l) { (void)i; (void)l; }
void S_StopBackgroundTrack(void) {}
void S_RawSamples(int a, int b, int c, int d, int e, const byte *f, float g, int h) { (void)a; (void)b; (void)c; (void)d; (void)e; (void)f; (void)g; (void)h; }
void S_StopAllSounds(void) {}
void S_ClearLoopingSounds(qboolean k) { (void)k; }
void S_AddLoopingSound(int e, const vec3_t o, const vec3_t v, sfxHandle_t s) { (void)e; (void)o; (void)v; (void)s; }
void S_AddRealLoopingSound(int e, const vec3_t o, const vec3_t v, sfxHandle_t s) { (void)e; (void)o; (void)v; (void)s; }
void S_StopLoopingSound(int e) { (void)e; }
void S_Respatialize(int e, const vec3_t o, vec3_t a[3], int w) { (void)e; (void)o; (void)a; (void)w; }
void S_UpdateEntityPosition(int e, const vec3_t o) { (void)e; (void)o; }
void S_Update(void) {}
void S_DisableSounds(void) {}
void S_BeginRegistration(void) {}
sfxHandle_t S_RegisterSound(const char *n, qboolean c) { (void)n; (void)c; return 0; }
void S_ClearSoundBuffer(void) {}
cvar_t *s_volume, *s_muted;
dma_t dma; int s_soundtime, s_rawend[MAX_RAW_STREAMS];                 /* for films of the game with sound, which nobody makes here */

/* ---- the picture ---- */
#define GLE(ret, name, ...) name##proc *qgl##name;
QGL_1_1_PROCS; QGL_1_1_FIXED_FUNCTION_PROCS; QGL_DESKTOP_1_1_PROCS; QGL_DESKTOP_1_1_FIXED_FUNCTION_PROCS; QGL_ES_1_1_PROCS; QGL_ES_1_1_FIXED_FUNCTION_PROCS; QGL_3_0_PROCS;
#undef GLE
int qglMajorVersion, qglMinorVersion, qglesMajorVersion, qglesMinorVersion;
void (APIENTRYP qglActiveTextureARB)(GLenum texture);
void (APIENTRYP qglClientActiveTextureARB)(GLenum texture);
void (APIENTRYP qglMultiTexCoord2fARB)(GLenum target, GLfloat s, GLfloat t);
void (APIENTRYP qglLockArraysEXT)(GLint first, GLsizei count);
void (APIENTRYP qglUnlockArraysEXT)(void);

void GLimp_Init(qboolean fixed) {
  (void)fixed;
#define GLE(ret, name, ...) qgl##name = (name##proc *)gl_card_function("gl" #name);
  QGL_1_1_PROCS; QGL_1_1_FIXED_FUNCTION_PROCS; QGL_DESKTOP_1_1_PROCS; QGL_DESKTOP_1_1_FIXED_FUNCTION_PROCS;
#undef GLE
  qglActiveTextureARB = gl_card_function("glActiveTextureARB"); qglClientActiveTextureARB = gl_card_function("glClientActiveTextureARB");
  qglMultiTexCoord2fARB = gl_card_function("glMultiTexCoord2fARB"); qglLockArraysEXT = gl_card_function("glLockArraysEXT"); qglUnlockArraysEXT = gl_card_function("glUnlockArraysEXT");
  qglMajorVersion = 1; qglMinorVersion = 1;
  glConfig.driverType = GLDRV_ICD; glConfig.hardwareType = GLHW_GENERIC; glConfig.textureCompression = TC_NONE; glConfig.textureEnvAddAvailable = qtrue;
  glConfig.vidWidth = screen_width; glConfig.vidHeight = screen_height; glConfig.windowAspect = (float)screen_width / (float)screen_height; glConfig.displayFrequency = 60;
  glConfig.colorBits = 24; glConfig.depthBits = 16; glConfig.stencilBits = 0; glConfig.numTextureUnits = 2; glConfig.maxTextureSize = 1024;
  /* The machine makes the picture twice as bright by itself, which is what Quake III wants a monitor's settings for */
  glConfig.deviceSupportsGamma = qtrue; glConfig.isFullscreen = qtrue; glConfig.stereoEnabled = qfalse; glConfig.smpActive = qfalse;
  Q_strncpyz(glConfig.vendor_string, "sloppy", sizeof glConfig.vendor_string); Q_strncpyz(glConfig.renderer_string, "sloppy", sizeof glConfig.renderer_string);
  Q_strncpyz(glConfig.version_string, "1.1", sizeof glConfig.version_string);
}
void GLimp_Shutdown(void) {}
void GLimp_EndFrame(void) { gl_card_swap(); }
void GLimp_LogComment(char *c) { (void)c; }
void GLimp_Minimize(void) {}
void GLimp_SetGamma(unsigned char r[256], unsigned char g[256], unsigned char b[256]) { (void)r; (void)g; (void)b; }

/* ---- running it ---- */
void quake3_start(const char *directory, const char *game, int width, int height, const char *commands) {
  static char line[MAX_STRING_CHARS];
  screen_width = width; screen_height = height;
  Sys_SetBinaryPath(directory); Sys_SetDefaultInstallPath(directory);
  /* No network, no mirrors (there's one depth for the whole picture), flat pictures instead of heads on the status bar, and nothing written into the game's files */
  Com_sprintf(line, sizeof line, "+set fs_basepath \"%s\" +set fs_homepath /tmp/quake3-home +set com_standalone 1 +set com_basegame %s +set com_gamename OpenArena +set net_enabled 0 +set com_introplayed 1 +set com_maxfps 0 "
              "+set com_hunkMegs 256 +set r_noportals 1 +set r_flares 0 +set r_overBrightBits 1 +set r_fullscreen 1 +set cg_draw3dIcons 0 +set cg_drawFPS 0 +set cl_autoRecordDemo 0 +set vm_cgame 1 +set vm_game 1 +set vm_ui 1 %s", directory, game, commands);
  Com_Init(line);
  NET_Init();
}
void quake3_command(const char *command) { Cbuf_AddText(command); Cbuf_AddText("\n"); }
void quake3_run(int ms) { clock_ms += ms; Com_Frame(); }
int quake3_time(void) { return clc.state == CA_ACTIVE ? cl.serverTime : 0; }
