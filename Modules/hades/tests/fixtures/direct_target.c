/* Intel fixture. Only the process itself opens its test consumer on the
 * coordinator's byte. A debugger is never responsible for loading it. */
#include <dlfcn.h>
#include <stdio.h>
#include <sys/select.h>
#include <time.h>
#include <unistd.h>

int main(int argc, char **argv) {
    if (argc != 3) return 1;
    setvbuf(stdout, NULL, _IOLBF, 0);
    puts("started");
    uint64_t last = clock_gettime_nsec_np(CLOCK_MONOTONIC), gap = 0;
    for (;;) {
        struct timeval interval = { 0, 1000 };
        fd_set input;
        FD_ZERO(&input);
        FD_SET(STDIN_FILENO, &input);
        int ready = select(1, &input, NULL, NULL, &interval);
        uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC);
        if (now - last > gap) gap = now - last;
        last = now;
        if (ready > 0) break;
    }
    if (getchar() != 'B') return 2;
    printf("%llu\n", (unsigned long long)gap);
    void *image = dlopen(argv[1], RTLD_LOCAL | RTLD_NOW);
    int (*run)(const char *) = image ? dlsym(image, "runOwned") : NULL;
    if (!run) { fprintf(stderr, "%s\n", dlerror()); return 3; }
    return run(argv[2]);
}
