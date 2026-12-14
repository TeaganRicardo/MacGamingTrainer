/* Intel process shaped like the game at the points Direct touches: a main
 * thread named MainThread that calls HadesApp::Update every frame. It never
 * loads the mailbox library itself. */
#include <pthread.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <time.h>
#include <unistd.h>

/* The loaded library sets this, as the shipping hook replaces a vtable slot. */
void (*mailbox_frame)(void);
static uint64_t last, paused;
static volatile sig_atomic_t signals;

static void handle(int unused) { (void)unused; ++signals; }

__attribute__((used)) static void frame(void) {
    static int connected;
    uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC);
    if (!connected && now - last > 10000000) paused += now - last;
    last = now;
    if (mailbox_frame && !connected) {
        connected = 1;
        printf("connected %llu %d\n", (unsigned long long)paused, (int)signals);
    }
    if (mailbox_frame) mailbox_frame();
}

/* The shipping prologue, so the stop at +0x11 is the same instruction boundary. */
void update(void) __asm__("__ZN3sgg8HadesApp6UpdateEf");
__asm__(".globl __ZN3sgg8HadesApp6UpdateEf\n__ZN3sgg8HadesApp6UpdateEf:\n"
        "pushq %rbp\nmovq %rsp, %rbp\npushq %r15\npushq %r14\npushq %r13\npushq %r12\npushq %rbx\nsubq $0x58, %rsp\n"
        "callq _frame\n"
        "addq $0x58, %rsp\npopq %rbx\npopq %r12\npopq %r13\npopq %r14\npopq %r15\npopq %rbp\nretq\n");

static void *beat(void *unused) {
    for (;;) {
        /* Proves the process still runs when the main thread is not updating. */
        FILE *file = fopen("beat", "w");
        if (file) fclose(file);
        usleep(5000);
    }
    return unused;
}

int main(void) {
    pthread_t thread;
    setvbuf(stdout, NULL, _IOLBF, 0);
    signal(SIGUSR1, handle);
    pthread_setname_np("MainThread");
    pthread_create(&thread, NULL, beat, NULL);
    last = clock_gettime_nsec_np(CLOCK_MONOTONIC);
    puts("started");
    for (;;) {
        if (access("loading", F_OK)) update();
        usleep(500);
    }
}
