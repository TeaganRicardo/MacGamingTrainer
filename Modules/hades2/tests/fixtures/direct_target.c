/* Owned arm64 process shaped like Hades II for Direct attach verification (#1488):
 * the prepared game's signature, the exact shipping App::Update prologue,
 * continuous lock contention (malloc/dyld/pthread) and thread churn, and same-page busy-spinner
 * support for safe-point timeout verification. */
#include <dlfcn.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

void *g_lua_interface = (void *)0x1;

static uint64_t g_last_ns;
static uint64_t g_max_gap_ns;
static int g_hook_reported;
static _Atomic int g_stop_threads;
static _Atomic uint32_t g_frames;
static volatile uint32_t g_spinner_active;
static _Atomic int g_spinner_entered;
static pthread_mutex_t g_lock_hammer_mutex = PTHREAD_MUTEX_INITIALIZER;

extern void app_update(float dt) __asm__("__ZN3sgg3App6UpdateEf");
extern void mgt_fixture_page_spinner(volatile uint32_t *flag);
extern uint64_t mgt_fixture_symbol(void);
extern int mgt_call_update_checked(float dt);

void mgt_fixture_frame(float dt) {
    (void)dt;
    atomic_fetch_add_explicit(&g_frames, 1, memory_order_relaxed);
    uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC);
    if (g_last_ns != 0) {
        uint64_t gap = now - g_last_ns;
        if (gap > g_max_gap_ns) g_max_gap_ns = gap;
    }
    g_last_ns = now;

    if (!g_hook_reported && *(const volatile uint32_t *)(uintptr_t)app_update != UINT32_C(0x6db82beb)) {
        g_hook_reported = 1;
        printf("hooked %.3f\n", (double)g_max_gap_ns / 1e6);
        fflush(stdout);
    }
}

__asm__(
    ".text\n"
    ".p2align 14\n"
    ".globl __ZN3sgg3App6UpdateEf\n"
    "__ZN3sgg3App6UpdateEf:\n"
    "stp d11, d10, [sp, #-128]!\n"
    "stp d9, d8, [sp, #16]\n"
    "stp x28, x27, [sp, #32]\n"
    "stp x26, x25, [sp, #48]\n"
    "stp x29, x30, [sp, #64]\n"
    "add x29, sp, #64\n"
    "bl _mgt_fixture_frame\n"
    "ldp x29, x30, [sp, #64]\n"
    "ldp x26, x25, [sp, #48]\n"
    "ldp x28, x27, [sp, #32]\n"
    "ldp d9, d8, [sp, #16]\n"
    "ldp d11, d10, [sp], #128\n"
    "ret\n"
    "\n"
    ".globl _mgt_fixture_page_spinner\n"
    ".p2align 2\n"
    "_mgt_fixture_page_spinner:\n"
    "ldr w8, [x0]\n"
    "cbnz w8, _mgt_fixture_page_spinner\n"
    "ret\n"
    "\n"
    ".globl _mgt_fixture_symbol\n"
    ".p2align 2\n"
    "_mgt_fixture_symbol:\n"
    "mov x0, #0x1234\n"
    "movk x0, #0x5678, lsl #16\n"
    "movk x0, #0x9abc, lsl #32\n"
    "ret\n"
    "\n"
    ".globl _mgt_call_update_checked\n"
    ".p2align 2\n"
    "_mgt_call_update_checked:\n"
    "stp d11, d10, [sp, #-96]!\n"
    "stp d9, d8, [sp, #16]\n"
    "stp x28, x27, [sp, #32]\n"
    "stp x26, x25, [sp, #48]\n"
    "stp x29, x30, [sp, #64]\n"
    "mov x25, #0x111\n"
    "mov x26, #0x222\n"
    "mov x27, #0x333\n"
    "mov x28, #0x444\n"
    "fmov d8, #1.0\n"
    "fmov d9, #2.0\n"
    "fmov d10, #4.0\n"
    "fmov d11, #8.0\n"
    "bl __ZN3sgg3App6UpdateEf\n"
    "cmp x25, #0x111\n"
    "b.ne 1f\n"
    "cmp x26, #0x222\n"
    "b.ne 1f\n"
    "cmp x27, #0x333\n"
    "b.ne 1f\n"
    "cmp x28, #0x444\n"
    "b.ne 1f\n"
    "fmov x8, d8\n"
    "fmov d0, #1.0\n"
    "fmov x9, d0\n"
    "cmp x8, x9\n"
    "b.ne 1f\n"
    "fmov x8, d9\n"
    "fmov d0, #2.0\n"
    "fmov x9, d0\n"
    "cmp x8, x9\n"
    "b.ne 1f\n"
    "fmov x8, d10\n"
    "fmov d0, #4.0\n"
    "fmov x9, d0\n"
    "cmp x8, x9\n"
    "b.ne 1f\n"
    "fmov x8, d11\n"
    "fmov d0, #8.0\n"
    "fmov x9, d0\n"
    "cmp x8, x9\n"
    "b.ne 1f\n"
    "mov w0, #0\n"
    "b 2f\n"
    "1:\n"
    "mov w0, #1\n"
    "2:\n"
    "ldp x29, x30, [sp, #64]\n"
    "ldp x26, x25, [sp, #48]\n"
    "ldp x28, x27, [sp, #32]\n"
    "ldp d9, d8, [sp, #16]\n"
    "ldp d11, d10, [sp], #96\n"
    "ret\n"
);

/* Beats only while the main thread also gets through App::Update. */
static void *beat_thread(void *unused) {
    (void)unused;
    uint32_t seen = 0;
    while (!atomic_load_explicit(&g_stop_threads, memory_order_relaxed)) {
        uint32_t frames = atomic_load_explicit(&g_frames, memory_order_relaxed);
        if (frames == seen) {
            usleep(1000);
            continue;
        }
        seen = frames;
        int fd = open("beat", O_WRONLY | O_CREAT | O_TRUNC, 0600);
        if (fd >= 0) close(fd);
        usleep(5000);
    }
    return NULL;
}

static void *lock_hammer_thread(void *unused) {
    (void)unused;
    while (!atomic_load_explicit(&g_stop_threads, memory_order_relaxed)) {
        void *mem = malloc(256);
        if (mem) {
            memset(mem, 0xA5, 256);
            free(mem);
        }
        pthread_mutex_lock(&g_lock_hammer_mutex);
        Dl_info info;
        (void)dladdr((const void *)mgt_fixture_frame, &info);
        pthread_mutex_unlock(&g_lock_hammer_mutex);
    }
    return NULL;
}

static void *short_thread(void *unused) {
    return unused;
}

static void *churn_thread(void *unused) {
    (void)unused;
    while (!atomic_load_explicit(&g_stop_threads, memory_order_relaxed)) {
        pthread_t thread;
        if (pthread_create(&thread, NULL, short_thread, NULL) == 0) pthread_join(thread, NULL);
    }
    return NULL;
}

static void *spinner_thread(void *unused) {
    (void)unused;
    atomic_store_explicit(&g_spinner_entered, 1, memory_order_release);
    mgt_fixture_page_spinner(&g_spinner_active);
    return NULL;
}

int main(void) {
    setvbuf(stdout, NULL, _IONBF, 0);
    if (((uintptr_t)mgt_fixture_page_spinner & ~(uintptr_t)0x3FFFU)
        != ((uintptr_t)app_update & ~(uintptr_t)0x3FFFU)) {
        fprintf(stderr, "page alignment assertion failed\n");
        return 2;
    }

    pthread_t beat, hammer, churn, spinner;
    int has_spinner = 0;
    pthread_create(&beat, NULL, beat_thread, NULL);
    pthread_create(&hammer, NULL, lock_hammer_thread, NULL);
    pthread_create(&churn, NULL, churn_thread, NULL);
    if (access("no-safe-point", F_OK) == 0) {
        g_spinner_active = 1;
        has_spinner = 1;
        pthread_create(&spinner, NULL, spinner_thread, NULL);
        while (!atomic_load_explicit(&g_spinner_entered, memory_order_acquire)) usleep(100);
        usleep(1000);
    }

    g_last_ns = clock_gettime_nsec_np(CLOCK_MONOTONIC);
    g_max_gap_ns = 0;
    puts("started");

    while (access("stop", F_OK) != 0) {
        if (mgt_call_update_checked(0.016f) != 0) {
            fprintf(stderr, "callee-saved register corruption after App::Update\n");
            abort();
        }
        usleep(500);
    }

    g_spinner_active = 0;
    atomic_store_explicit(&g_stop_threads, 1, memory_order_release);
    if (has_spinner) pthread_join(spinner, NULL);
    pthread_join(churn, NULL);
    pthread_join(hammer, NULL);
    pthread_join(beat, NULL);
    return 0;
}
