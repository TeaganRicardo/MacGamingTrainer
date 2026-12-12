// LLDB may temporarily reparent a running tracee. Use EOF on the
// supervisor's pipe, not getppid(), to retire this owned heartbeat.
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <time.h>
#include <unistd.h>

#ifdef MGT_OWNED_MAILBOX
#include <dlfcn.h>
#endif

int main(void) {
#ifdef MGT_OWNED_MAILBOX
    // The child itself opens its own signed extension before the first tick.
    void *helper = dlopen("./owned.dylib", RTLD_NOW | RTLD_LOCAL);
    if (!helper) return 1;
    int (*start)(void) = dlsym(helper, "ownedStart");
    void (*pump)(void) = dlsym(helper, "ownedPump");
    if (!start || !pump || start()) return 1;
#endif
    FILE *ticks = fopen("ticks", "w");
    if (!ticks || fcntl(STDIN_FILENO, F_SETFL, O_NONBLOCK) < 0) return 1;
    char byte;
    while (read(STDIN_FILENO, &byte, 1) < 0) {
        if (errno != EAGAIN && errno != EINTR) return 1;
#ifdef MGT_OWNED_MAILBOX
        pump();
#endif
        if (fprintf(ticks, "%llu\n", (unsigned long long)clock_gettime_nsec_np(CLOCK_MONOTONIC)) < 0 ||
            fflush(ticks) != 0) return 1;
        usleep(10000);
    }
    return fclose(ticks) != 0;
}
