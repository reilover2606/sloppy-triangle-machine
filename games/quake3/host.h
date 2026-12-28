/* Quake III, or games made with its engine such as OpenArena, on the sloppy triangle machine. See host.c and ../gl/card.c. */
#ifndef QUAKE3_HOST_H
#define QUAKE3_HOST_H
/* Starts the engine with the files in directory/game. commands is what would go on its command line, such as +demo test1. */
void quake3_start(const char *directory, const char *game, int width, int height, const char *commands);
void quake3_command(const char *command);          /* as if typed in its console */
void quake3_run(int ms);                           /* that much time goes by */
int quake3_time(void);                             /* the match's clock in ms, 0 while there is none */
#endif
