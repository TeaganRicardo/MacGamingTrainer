/* Intel process shaped like Dead Cells at the points Direct touches: the main
 * thread, the process's first, ends each frame in libSDL2's
 * SDL_GL_SwapWindow. It never loads the mailbox library itself. */
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <time.h>
#include <unistd.h>

void SDL_GL_SwapWindow(void *window);

/* The loaded library sets this, as the shipping hook rebinds the swap import. */
void (*mailbox_frame)(void);
static uint64_t last, paused;

static void frame(void) {
    static int connected;
    uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC);
    if (!connected && now - last > 10000000) paused += now - last;
    last = now;
    if (mailbox_frame && !connected) {
        connected = 1;
        printf("connected %llu\n", (unsigned long long)paused);
    }
    SDL_GL_SwapWindow((void *)0x5eed);
    if (mailbox_frame) mailbox_frame();
}

static void *beat(void *unused) {
    for (;;) {
        /* Proves the process still runs when the main thread is not drawing. */
        FILE *file = fopen("beat", "w");
        if (file) fclose(file);
        usleep(5000);
    }
    return unused;
}

int main(void) {
    pthread_t thread;
    setvbuf(stdout, NULL, _IOLBF, 0);
    pthread_create(&thread, NULL, beat, NULL);
    last = clock_gettime_nsec_np(CLOCK_MONOTONIC);
    puts("started");
    for (;;) {
        /* A loading screen that never presents a frame. */
        if (access("loading", F_OK)) frame();
        usleep(500);
    }
}
