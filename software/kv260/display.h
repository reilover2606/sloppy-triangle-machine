#ifndef DISPLAY_H
#define DISPLAY_H
/* Sends the machine's 1280x720 video to the monitor. Returns 0, or what went wrong. */
const char *display_start(void);
/* Which of the video's colors goes where: 0 to 5, see display.c. */
enum { DISPLAY_ORDERS = 6 };
void display_colors(int order);
#endif
