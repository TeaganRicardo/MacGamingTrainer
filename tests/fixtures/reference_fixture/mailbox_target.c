/* Test-only target process for the reference command mailbox. It stands in
 * for a game: it loads the module library, installs the consumer on its main
 * thread when asked, and pumps it once per "frame". Commands on stdin:
 *   install <slot path> <generation hi> <generation lo>
 *   pause | resume   (stop or restart pumping)
 * It exits when stdin closes. */
#include <dlfcn.h>
#include <inttypes.h>
#include <mach-o/dyld.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

typedef int (*InstallFunction)(uintptr_t, const char *, uint64_t, uint64_t, char *, size_t);
typedef void (*PumpFunction)(void);

int main(int argc, char **argv) {
    if (argc != 2) return 2;
    void *library = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    InstallFunction install = library ? (InstallFunction)dlsym(library, "MGTCommandMailboxInstall") : NULL;
    PumpFunction pump = library ? (PumpFunction)dlsym(library, "MGTReferenceMailboxPump") : NULL;
    if (install == NULL || pump == NULL) return 3;
    setvbuf(stdout, NULL, _IOLBF, 0);
    printf("ready\n");
    char line[4096], path[4096], diagnostic[512];
    uint64_t hi = 0, lo = 0;
    int pumping = 1;
    struct pollfd input = { .fd = 0, .events = POLLIN };
    for (;;) {
        if (poll(&input, 1, 1) > 0) {
            if (fgets(line, sizeof line, stdin) == NULL) return 0;
            if (sscanf(line, "install %4095s %" SCNu64 " %" SCNu64, path, &hi, &lo) == 3) {
                int status = install((uintptr_t)_dyld_get_image_header(0), path, hi, lo,
                                     diagnostic, sizeof diagnostic);
                printf("installed %d %s\n", status, diagnostic);
            } else if (strcmp(line, "pause\n") == 0) {
                pumping = 0;
                printf("paused\n");
            } else if (strcmp(line, "resume\n") == 0) {
                pumping = 1;
                printf("resumed\n");
            }
        }
        if (pumping) pump();
    }
}
