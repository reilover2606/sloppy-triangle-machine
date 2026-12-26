/* Sets up the chip's DisplayPort circuit to show video from the programmable side.
 * It uses AMD's own drivers, which Vitis adds. The board feeds both of its screen
 * sockets from this one output. */
#include "display.h"
#include "sleep.h"
#include "xavbuf.h"
#include "xdppsu.h"
#include "xvidc.h"

#define DISPLAY_BASE 0xFD4A0000u
static XDpPsu port;
static XAVBuf video;
static int colors;

/* For red, green and blue on the monitor: which part of the video to take. The
 * parts are 0, 1, 2 from the high bits down, if the circuit counts as Linux's
 * driver says. vivado/kv260_glue.v sends red, blue, green. */
static const u8 orders[DISPLAY_ORDERS][3] = {{0, 2, 1}, {0, 1, 2}, {1, 0, 2}, {2, 1, 0}, {1, 2, 0}, {2, 0, 1}};

void display_colors(int order) {
  int to, from;
  colors = order;
  /* the circuit multiplies each color by a 3x3 table, where 0x1000 is one */
  for (to = 0; to < 3; to++) for (from = 0; from < 3; from++)
    XAVBuf_WriteReg(DISPLAY_BASE, XAVBUF_V_BLEND_IN1CSC_COEFF0 + 4 * (3 * to + from), orders[order][to] == from ? 0x1000 : 0);
}

const char *display_start(void) {
  XDpPsu_Config *config = XDpPsu_LookupConfig(DISPLAY_BASE);
  u8 on = 1; int tries;
  if (!config) return "the design was built without the DisplayPort";
  XDpPsu_CfgInitialize(&port, config, config->BaseAddr);
  XAVBuf_CfgInitialize(&video, config->BaseAddr);
  if (XDpPsu_InitializeTx(&port) != XST_SUCCESS) return "the DisplayPort circuit doesn't start";
  XDpPsu_EnableMainLink(&port, 0);

  /* live video in, nothing on top of it, plain 8-bit colors out */
  XAVBuf_SetInputLiveVideoFormat(&video, RGB_8BPC);
  XAVBuf_SetOutputVideoFormat(&video, RGB_8BPC);
  XAVBuf_InputVideoSelect(&video, XAVBUF_VIDSTREAM1_LIVE, XAVBUF_VIDSTREAM2_DISABLEGFX);
  XAVBuf_ConfigureVideoPipeline(&video);
  XAVBuf_ConfigureOutputVideo(&video);
  XAVBuf_SetBlenderAlpha(&video, 0, 0);
  display_colors(colors);
  XAVBuf_SetAudioVideoClkSrc(&video, XAVBUF_PL_CLK, XAVBUF_PS_CLK);

  if (!XDpPsu_IsConnected(&port)) return "no monitor found";
  for (tries = 0; tries < 3; tries++) {                /* wake it up; the first try may go unheard */
    if (XDpPsu_AuxWrite(&port, XDPPSU_DPCD_SET_POWER_DP_PWR_VOLTAGE, 1, &on) == XST_SUCCESS) break;
    usleep(1000);
  }
  for (tries = 0;; tries++) {
    if (tries == 3) return "the monitor is there, but the connection to it fails";
    usleep(100000);
    if (XDpPsu_GetRxCapabilities(&port) != XST_SUCCESS) continue;
    XDpPsu_SetEnhancedFrameMode(&port, port.LinkConfig.SupportEnhancedFramingMode ? 1 : 0);
    XDpPsu_SetDownspread(&port, 0);
    if (XDpPsu_CfgMainLinkMax(&port) != XST_SUCCESS) continue;
    if (XDpPsu_EstablishLink(&port) == XST_SUCCESS) break;
  }

  /* tell the monitor what is coming: the timing in rtl/screen_out.v */
  XDpPsu_SetColorEncode(&port, XDPPSU_CENC_RGB);
  XDpPsu_CfgMsaSetBpc(&port, XVIDC_BPC_8);
  XDpPsu_CfgMsaEnSynchClkMode(&port, 0);
  XDpPsu_CfgMsaUseStandardVideoMode(&port, XVIDC_VM_1280x720_60_P);
  XDpPsu_WriteReg(DISPLAY_BASE, XDPPSU_SOFT_RESET, 1);
  usleep(10);
  XDpPsu_WriteReg(DISPLAY_BASE, XDPPSU_SOFT_RESET, 0);
  XDpPsu_SetMsaValues(&port);
  XAVBuf_SoftReset(&video);
  XDpPsu_EnableMainLink(&port, 1);
  return 0;
}
