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
/* Read with dwarfdump --uuid from the owner's install on 2026-12-15. A test
 * may supply stand-in identities for its own images. */
#ifndef DC_SDL_HDLL_UUID_BYTES
#define DC_SDL_HDLL_UUID_BYTES 0x18, 0x40, 0x51, 0xc1, 0x2d, 0x37, 0x3c, 0x34, 0x95, 0xaa, 0xf9, 0x8e, 0xb2, 0xa2, 0xa4, 0xca
#define DC_LIBSDL2_UUID_BYTES 0x0a, 0xb4, 0x74, 0x1c, 0xdd, 0x8a, 0x36, 0x7e, 0x90, 0x18, 0xfa, 0xed, 0x75, 0x3d, 0x67, 0x8a
#endif

/* The loaded hlboot.dat: bytecode version 4 and its table sizes. */
#define DC_HL_CODE_VERSION 4
#define DC_HL_CODE_TYPES 25079
#define DC_HL_CODE_GLOBALS 20405
#define DC_HL_CODE_NATIVES 503
#define DC_HL_CODE_FUNCTIONS 37448

#endif
