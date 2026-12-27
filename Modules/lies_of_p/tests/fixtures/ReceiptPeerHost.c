/* Loads only the disposable fixture library supplied by the test. */
#include <dlfcn.h>
#include <limits.h>
#include <stdio.h>
#include <unistd.h>
int main(int argc, char **argv) {
    if (argc != 3) return 2;
    void *lib = dlopen(argv[1], RTLD_NOW);
    if (!lib) { fprintf(stderr, "%s\n", dlerror()); return 3; }
    int (*start)(const char *, char *, size_t) = dlsym(lib, "MGTTestRdvStart");
    void (*pump)(void) = dlsym(lib, "MGTTestRdvPump");
    if (!start || !pump) return 4;
    char path[PATH_MAX], diagnostic[512] = {0};
    int length = snprintf(path, sizeof(path), "%s/mgt-r-lopqa-%d.sock", argv[2], getpid());
    if (length <= 0 || (size_t)length >= sizeof(path)) return 6;
    if (start(path, diagnostic, sizeof diagnostic)) {
        fprintf(stderr, "start: %s\n", diagnostic);
        return 5;
    }
    puts("READY");
    fflush(stdout);
    for (;;) { pump(); usleep(500); }
}
