/* Images and HashLink bytecode that the Dead Cells consumer needs besides the
 * executable in SupportedBuildIdentity.h, for Steam build 23762174. The
 * libhl UUID and the bytecode counts come from the owner's install (static
 * map and in-run probe in #1314). Update them together with module.json
 * supportedBuild. */
#ifndef MGT_DEADCELLS_RUNTIME_IMAGES_H
#define MGT_DEADCELLS_RUNTIME_IMAGES_H

/* HashLink 1.10 runtime (upstream bcbaaddc7433341b1e4813e2c6b8d913db2a02b1). */
#define DC_LIBHL_NAME "libhl.dylib"
#define DC_LIBHL_UUID_BYTES 0x22, 0xae, 0x23, 0xee, 0xa1, 0x59, 0x36, 0x04, 0xb8, 0xbf, 0x81, 0x65, 0x8a, 0x98, 0x20, 0x47
/* HashLink's SDL binding: the only caller of SDL_GL_SwapWindow. */
#define DC_SDL_HDLL_NAME "sdl.hdll"
#define DC_LIBSDL2_NAME "libSDL2-2.0.0.dylib"
/* sdl.hdll's and libSDL2's UUIDs have not been read from the owner's install
 * yet. Until both are recorded here, with DC_SDL_IMAGES_RECORDED set to 1,
 * the consumer refuses before it changes anything. A test supplies its own. */
#ifndef DC_SDL_IMAGES_RECORDED
#define DC_SDL_IMAGES_RECORDED 0
#define DC_SDL_HDLL_UUID_BYTES 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
#define DC_LIBSDL2_UUID_BYTES 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
#endif

/* The loaded hlboot.dat: bytecode version 4 and its table sizes. */
#define DC_HL_CODE_VERSION 4
#define DC_HL_CODE_TYPES 25079
#define DC_HL_CODE_GLOBALS 20405
#define DC_HL_CODE_NATIVES 503
#define DC_HL_CODE_FUNCTIONS 37448

#endif
