// Owned attach target. Report target-side gaps, not the reader's scheduling.
#include <stdio.h>
#include <time.h>
#include <unistd.h>

int main(void) {
    FILE *ticks = fopen("ticks", "w");
    if (!ticks) return 1;
    const pid_t owner = getppid();
    while (owner != 1 && getppid() == owner) {
        if (fprintf(ticks, "%llu\n", (unsigned long long)clock_gettime_nsec_np(CLOCK_MONOTONIC)) < 0 ||
            fflush(ticks) != 0) return 1;
        usleep(10000);
    }
    return fclose(ticks) != 0;
}
