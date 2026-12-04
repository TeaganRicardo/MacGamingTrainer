/* Test-only target process for the reference command mailbox. It stands in
 * for a game: it loads the module library, installs the consumer on its main
 * thread when asked, and pumps it once per "frame". Commands on stdin:
 *   install <generation hi> <generation lo> <slot path>
 *   pause | resume   (stop or restart pumping)
 * A claimed hold emits "claimed" and waits for a newline.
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
typedef void (*SetHoldGateFunction)(void (*)(void));

static void waitForHoldRelease(void) {
    puts("claimed");
    (void)getchar();
}

int main(int argc, char **argv) {
    if (argc != 2) return 2;
    void *library = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    InstallFunction install = library ? (InstallFunction)dlsym(library, "MGTCommandMailboxInstall") : NULL;
    PumpFunction pump = library ? (PumpFunction)dlsym(library, "MGTReferenceMailboxPump") : NULL;
    SetHoldGateFunction setHoldGate =
        library ? (SetHoldGateFunction)dlsym(library, "MGTReferenceMailboxSetHoldGate") : NULL;
    if (install == NULL || pump == NULL || setHoldGate == NULL) return 3;
    /* poll() observes the fd, so stdio must not read ahead past the hold release. */
    setvbuf(stdin, NULL, _IONBF, 0);
    setvbuf(stdout, NULL, _IOLBF, 0);
    setHoldGate(waitForHoldRelease);
    printf("ready\n");
    char line[4096], diagnostic[512];
    uint64_t hi = 0, lo = 0;
    int pumping = 1;
    struct pollfd input = { .fd = 0, .events = POLLIN };
    for (;;) {
        if (poll(&input, 1, 1) > 0) {
            if (fgets(line, sizeof line, stdin) == NULL) return 0;
            int pathOffset = 0;
            if (sscanf(line, "install %" SCNu64 " %" SCNu64 "%n", &hi, &lo, &pathOffset) == 2
                    && line[pathOffset] == ' ') {
                char *path = line + pathOffset + 1;
                path[strcspn(path, "\n")] = '\0';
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
