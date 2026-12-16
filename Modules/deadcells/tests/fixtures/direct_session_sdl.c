/* Stand-in libSDL2-2.0.0.dylib. Dead Cells ends every main-thread frame in
 * SDL_GL_SwapWindow, the boundary where Direct stops the game. */
#include <stdatomic.h>

static _Atomic unsigned swaps;

__attribute__((visibility("default"), noinline)) void SDL_GL_SwapWindow(void *window) {
    (void)window;
    atomic_fetch_add(&swaps, 1);
}
