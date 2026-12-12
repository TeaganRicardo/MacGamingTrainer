import subprocess
import tempfile
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
NATIVE = ROOT / "Native/ProcessTimeWarp"
sys.path.insert(0, str(ROOT / 'Backend'))
from core.process_time_warp import ProcessTimeWarpController

stubs = {
    "QuartzCore/CABase.h": r"""
#pragma once
typedef double CFTimeInterval;
CFTimeInterval CACurrentMediaTime(void);
""",
    "mach/mach_time.h": r"""
#pragma once
#include <stdint.h>
typedef int kern_return_t;
typedef struct { uint32_t numer, denom; } mach_timebase_info_data_t;
enum { KERN_SUCCESS = 0 };
kern_return_t mach_timebase_info(mach_timebase_info_data_t *info);
uint64_t mach_absolute_time(void);
uint64_t mach_continuous_time(void);
""",
    "mach-o/dyld.h": r"""
#pragma once
#include <stdint.h>
struct mach_header { uint32_t magic; };
typedef void (*mgt_image_callback)(const struct mach_header *, intptr_t);
uint32_t _dyld_image_count(void);
const struct mach_header *_dyld_get_image_header(uint32_t index);
const char *_dyld_get_image_name(uint32_t index);
intptr_t _dyld_get_image_vmaddr_slide(uint32_t index);
void _dyld_register_func_for_add_image(mgt_image_callback callback);
""",
}

harness = r"""
#include <pthread.h>
#include <sched.h>
#include <stdatomic.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include "ProcessTimeWarp.c"

#define THREAD_COUNT 24
static _Atomic unsigned timebase_calls;
static _Atomic unsigned register_calls;
static _Atomic unsigned selected_rebinds;
static _Atomic uint64_t ticks = 1000;
static struct mach_header headers[2];
static int original_marker;

kern_return_t mach_timebase_info(mach_timebase_info_data_t *info) {
    atomic_fetch_add_explicit(&timebase_calls, 1, memory_order_relaxed);
    struct timespec pause = {0, 30000000};
    nanosleep(&pause, NULL);
    info->numer = 1;
    info->denom = 1;
    return KERN_SUCCESS;
}

uint64_t mach_absolute_time(void) {
    return atomic_fetch_add_explicit(&ticks, 1, memory_order_relaxed);
}
uint64_t mach_continuous_time(void) { return mach_absolute_time(); }
CFTimeInterval CACurrentMediaTime(void) { return 1.0; }
uint32_t _dyld_image_count(void) { return 2; }
const struct mach_header *_dyld_get_image_header(uint32_t index) {
    return index < 2 ? &headers[index] : NULL;
}
const char *_dyld_get_image_name(uint32_t index) {
    return index == 0 ? "/fixture/TargetA" : index == 1 ? "/fixture/TargetB" : NULL;
}
intptr_t _dyld_get_image_vmaddr_slide(uint32_t index) {
    (void)index;
    return 0;
}
void _dyld_register_func_for_add_image(mgt_image_callback callback) {
    atomic_fetch_add_explicit(&register_calls, 1, memory_order_relaxed);
    // Darwin invokes a newly registered add-image callback for loaded images
    // synchronously. This also detects callback paths that take install_lock.
    callback(&headers[0], 0);
    callback(&headers[1], 0);
}
int rebind_symbols_image(void *header, intptr_t slide, struct rebinding bindings[], size_t count) {
    (void)slide;
    (void)header;
    atomic_fetch_add_explicit(&selected_rebinds, 1, memory_order_relaxed);
    for (size_t i = 0; i < count; ++i) {
        if (bindings[i].replaced != NULL) *bindings[i].replaced = &original_marker;
        if (bindings[i].result != NULL) bindings[i].result->rebound++;
    }
    return 0;
}

typedef struct {
    _Atomic unsigned *ready;
    _Atomic bool *go;
    const char *images;
    int result;
} install_job;

static void *run_install(void *opaque) {
    install_job *job = opaque;
    atomic_fetch_add_explicit(job->ready, 1, memory_order_release);
    while (!atomic_load_explicit(job->go, memory_order_acquire)) sched_yield();
    job->result = MGTTimeWarpInstall(job->images, strlen(job->images), 2.0);
    return NULL;
}

int main(void) {
    pthread_t threads[THREAD_COUNT];
    install_job jobs[THREAD_COUNT];
    _Atomic unsigned ready = 0;
    _Atomic bool go = false;
    unsigned successes = 0;
    unsigned mismatches = 0;

    for (unsigned i = 0; i < THREAD_COUNT; ++i) {
        jobs[i] = (install_job){&ready, &go, (i & 1) ? "TargetA" : "TargetB", -99};
        if (pthread_create(&threads[i], NULL, run_install, &jobs[i]) != 0) return 10;
    }
    while (atomic_load_explicit(&ready, memory_order_acquire) != THREAD_COUNT) sched_yield();
    atomic_store_explicit(&go, true, memory_order_release);
    for (unsigned i = 0; i < THREAD_COUNT; ++i) {
        if (pthread_join(threads[i], NULL) != 0) return 11;
        if (jobs[i].result == 0) ++successes;
        else if (jobs[i].result == -4) ++mismatches;
        else {
            fprintf(stderr, "unexpected install result: %d\n", jobs[i].result);
            return 12;
        }
    }
    {
        const char *installed_images = NULL;
        for (unsigned i = 0; i < THREAD_COUNT; ++i) {
            if (jobs[i].result == 0) {
                if (installed_images == NULL) installed_images = jobs[i].images;
                else if (strcmp(installed_images, jobs[i].images) != 0) {
                    fprintf(stderr, "different image filters both reported install success\n");
                    return 13;
                }
            }
        }
        if (successes == 0 || successes + mismatches != THREAD_COUNT) {
            fprintf(stderr, "install serialization: success=%u mismatch=%u\n", successes, mismatches);
            return 14;
        }
    }
    if (atomic_load_explicit(&timebase_calls, memory_order_relaxed) != 1) {
        fprintf(stderr, "timebase initialized %u times\n", atomic_load_explicit(&timebase_calls, memory_order_relaxed));
        return 15;
    }
    if (atomic_load_explicit(&register_calls, memory_order_relaxed) != 1) {
        fprintf(stderr, "dyld callback registered %u times\n", atomic_load_explicit(&register_calls, memory_order_relaxed));
        return 16;
    }
    if (MGTTimeWarpHookMask() == 0 || atomic_load_explicit(&selected_rebinds, memory_order_relaxed) != 1) {
        fprintf(stderr, "callback did not read the published matching image snapshot\n");
        return 17;
    }
    return 0;
}
"""


retry_harness = r"""
#include <stdatomic.h>
#include <stdio.h>
#include <string.h>
#include "ProcessTimeWarp.c"

static _Atomic unsigned timebase_calls;
static _Atomic unsigned register_calls;
static _Atomic unsigned selected_rebinds;
static _Atomic uint64_t ticks = 1000;
static struct mach_header headers[2];
static const char *image_paths[2] = {"/fixture/TargetA", "/fixture/TargetB"};
static int original_marker;
static const struct mach_header *without_clocks;
static mgt_image_callback registered_callback;

kern_return_t mach_timebase_info(mach_timebase_info_data_t *info) {
    atomic_fetch_add_explicit(&timebase_calls, 1, memory_order_relaxed);
    info->numer = 1;
    info->denom = 1;
    return KERN_SUCCESS;
}

uint64_t mach_absolute_time(void) {
    return atomic_fetch_add_explicit(&ticks, 1, memory_order_relaxed);
}
uint64_t mach_continuous_time(void) { return mach_absolute_time(); }
CFTimeInterval CACurrentMediaTime(void) { return 1.0; }
uint32_t _dyld_image_count(void) { return 2; }
const struct mach_header *_dyld_get_image_header(uint32_t index) {
    return index < 2 ? &headers[index] : NULL;
}
const char *_dyld_get_image_name(uint32_t index) {
    return index < 2 ? image_paths[index] : NULL;
}
intptr_t _dyld_get_image_vmaddr_slide(uint32_t index) {
    (void)index;
    return 0;
}
void _dyld_register_func_for_add_image(mgt_image_callback callback) {
    atomic_fetch_add_explicit(&register_calls, 1, memory_order_relaxed);
    registered_callback = callback;
    callback(&headers[0], 0);
    callback(&headers[1], 0);
}
int rebind_symbols_image(void *header, intptr_t slide, struct rebinding bindings[], size_t count) {
    if (header == without_clocks) return 0;
    (void)slide;
    atomic_fetch_add_explicit(&selected_rebinds, 1, memory_order_relaxed);
    for (size_t i = 0; i < count; ++i) {
        if (bindings[i].replaced != NULL) *bindings[i].replaced = &original_marker;
        if (bindings[i].result != NULL) bindings[i].result->rebound++;
    }
    return 0;
}

int main(void) {
    int first = MGTTimeWarpInstall("Missing", strlen("Missing"), 2.0);
    if (first != -3) {
        fprintf(stderr, "expected zero-hook install to fail with -3, got %d\n", first);
        return 20;
    }
    if (MGTTimeWarpSetSpeed(2.0) != -6) {
        fprintf(stderr, "failed install remained marked installed\n");
        return 21;
    }

    image_paths[1] = "/fixture/Missing";
    registered_callback(&headers[1], 0);
    if (MGTTimeWarpHookMask() != 0 ||
            atomic_load_explicit(&selected_rebinds, memory_order_relaxed) != 0) {
        fprintf(stderr, "failed install left its filter published\n");
        return 22;
    }
    image_paths[1] = "/fixture/TargetB";

    int retry = MGTTimeWarpInstall("TargetA", strlen("TargetA"), 2.0);
    int same = MGTTimeWarpInstall("TargetA", strlen("TargetA"), 3.0);
    int mismatch = MGTTimeWarpInstall("TargetB", strlen("TargetB"), 3.0);

    if (retry != 0 || same != 0 || mismatch != -4) {
        fprintf(stderr, "retry=%d same=%d mismatch=%d\n", retry, same, mismatch);
        return 23;
    }
    if (atomic_load_explicit(&register_calls, memory_order_relaxed) != 1) {
        fprintf(stderr, "dyld callback registered %u times\n",
                atomic_load_explicit(&register_calls, memory_order_relaxed));
        return 24;
    }
    if (atomic_load_explicit(&selected_rebinds, memory_order_relaxed) != 1 ||
            MGTTimeWarpHookMask() == 0) {
        fprintf(stderr, "retry did not re-scan the corrected loaded image\n");
        return 25;
    }
    if (MGTTimeWarpGetSpeed() != 3.0) {
        fprintf(stderr, "same-config reinstall did not update speed\n");
        return 26;
    }
    if (MGTTimeWarpInstallState("TargetA", 7) != MGT_INSTALL_INSTALLED
            || MGTTimeWarpInstallState("TargetB", 7) != -4) return 28;
    if (atomic_load_explicit(&timebase_calls, memory_order_relaxed) != 2) {
        fprintf(stderr, "unexpected timebase initialization count: %u\n",
                atomic_load_explicit(&timebase_calls, memory_order_relaxed));
        return 27;
    }
    return 0;
}
"""

with tempfile.TemporaryDirectory(prefix="mgt-time-warp-install-") as td:
    temp = Path(td)
    for relative, content in stubs.items():
        header = temp / "stubs" / relative
        header.parent.mkdir(parents=True, exist_ok=True)
        header.write_text(content)
    harness_path = temp / "install_harness.c"
    binary = temp / "install_harness"
    harness_path.write_text(harness.replace('int main(void) {',
        'int main(void) {\n    if (MGTTimeWarpABI() != ' + str(ProcessTimeWarpController.ABI_VERSION) + 'u) return 31;'))
    subprocess.run([
        "cc", "-std=c11", "-D_DEFAULT_SOURCE", "-pthread", "-Wall", "-Wextra", "-Werror",
        "-I", str(temp / "stubs"), "-I", str(NATIVE), "-I", str(NATIVE / "vendor/fishhook"),
        str(harness_path), "-lm", "-o", str(binary),
    ], check=True)
    subprocess.run([str(binary)], check=True, timeout=10)

    retry_path = temp / "install_retry_harness.c"
    retry_binary = temp / "install_retry_harness"
    retry_path.write_text(retry_harness)
    subprocess.run([
        "cc", "-std=c11", "-D_DEFAULT_SOURCE", "-pthread", "-Wall", "-Wextra", "-Werror",
        "-I", str(temp / "stubs"), "-I", str(NATIVE), "-I", str(NATIVE / "vendor/fishhook"),
        str(retry_path), "-lm", "-o", str(retry_binary),
    ], check=True)
    subprocess.run([str(retry_binary)], check=True, timeout=10)

    # Another image shares the executable's name and has working clocks.
    # It must neither mask an unsupported executable nor be rebound later.
    path_harness = retry_harness[:retry_harness.index('int main(void)')] + r'''
int main(int argc, char **argv) {
    if (argc == 2 && strcmp(argv[1], "legacy") == 0) {
        const char *names = "TargetB\nTargetA";
        if (MGTTimeWarpInstall(names, strlen(names), 1.5) != 0 || selected_rebinds != 2
                || MGTTimeWarpInstallState(names, strlen(names)) != MGT_INSTALL_INSTALLED
                || MGTTimeWarpInstallState(image_paths[0], strlen(image_paths[0])) != -4) return 53;
        return 0;
    }

    image_paths[0] = "/overlay/TargetA";
    image_paths[1] = "/game/TargetA";
    const char *target = image_paths[1];
    without_clocks = &headers[1];
    if (MGTTimeWarpInstall(target, strlen(target), 2.5) != -3 || MGTTimeWarpHookMask() != 0
            || MGTTimeWarpGetSpeed() != 1.0 || selected_rebinds != 0) return 50;

    without_clocks = NULL;
    if (MGTTimeWarpInstall(target, strlen(target), 2.5) != 0 || selected_rebinds != 1
            || MGTTimeWarpGetSpeed() != 2.5 || MGTTimeWarpHookMask() == 0) return 51;
    registered_callback(&headers[0], 0);
    if (selected_rebinds != 1 || MGTTimeWarpInstallState(target, strlen(target)) != MGT_INSTALL_INSTALLED
            || MGTTimeWarpInstallState("TargetA", 7) != -4
            || MGTTimeWarpInstall("TargetA", 7, 1.0) != -4 || MGTTimeWarpGetSpeed() != 2.5) return 52;
    return 0;
}
'''
    path_source = temp / 'path_filter.c'
    path_binary = temp / 'path_filter'
    path_source.write_text(path_harness)
    subprocess.run([
        'cc', '-std=c11', '-D_DEFAULT_SOURCE', '-pthread', '-Wall', '-Wextra', '-Werror',
        '-I', str(temp / 'stubs'), '-I', str(NATIVE), '-I', str(NATIVE / 'vendor/fishhook'),
        str(path_source), '-lm', '-o', str(path_binary),
    ], check=True)
    subprocess.run([str(path_binary)], check=True, timeout=10)
    subprocess.run([str(path_binary), "legacy"], check=True, timeout=10)

    # A resolved original pointer is not evidence that fishhook wrote a slot.
    # This driver reports image traversal success but supplies no binding receipt.
    receipt_harness = retry_harness[:retry_harness.index('int main(void)')] + r'''
int main(void) {
    int result = MGTTimeWarpInstall("TargetA", strlen("TargetA"), 2.0);
    if (result != -3 || MGTTimeWarpHookMask() != 0 || MGTTimeWarpGetSpeed() != 1.0) {
        fprintf(stderr, "original pointer became a false binding receipt: result=%d mask=%u\n",
                result, MGTTimeWarpHookMask());
        return 30;
    }
    return 0;
}
'''
    receipt_path = temp / 'binding_receipt_harness.c'
    receipt_binary = temp / 'binding_receipt_harness'
    receipt_path.write_text(receipt_harness.replace('if (bindings[i].result != NULL) bindings[i].result->rebound++;', ''))
    subprocess.run([
        'cc', '-std=c11', '-D_DEFAULT_SOURCE', '-pthread', '-Wall', '-Wextra', '-Werror',
        '-I', str(temp / 'stubs'), '-I', str(NATIVE), '-I', str(NATIVE / 'vendor/fishhook'),
        str(receipt_path), '-lm', '-o', str(receipt_binary),
    ], check=True)
    subprocess.run([str(receipt_binary)], check=True, timeout=10)

    partial_harness = retry_harness[:retry_harness.index('int main(void)')]
    partial_harness = partial_harness.replace(
        'if (bindings[i].result != NULL) bindings[i].result->rebound++;',
        'if (i == 0) bindings[i].result->rebound++; else bindings[i].result->failed++;')
    partial_harness += r'''
int main(void) {
    if (MGTTimeWarpInstallState("TargetA", 7) != MGT_INSTALL_UNINSTALLED) return 40;
    int result = MGTTimeWarpInstall("TargetA", 7, 2.0);
    if (result != -7 || MGTTimeWarpHookMask() != MGT_HOOK_MACH_ABSOLUTE
            || MGTTimeWarpGetSpeed() != 1.0
            || MGTTimeWarpInstallState("TargetA", 7) != MGT_INSTALL_PARTIAL) {
        fprintf(stderr, "partial binding was misclassified: result=%d mask=%u speed=%g\n",
                result, MGTTimeWarpHookMask(), MGTTimeWarpGetSpeed());
        return 41;
    }
    if (MGTTimeWarpInstall("TargetA", 7, 3.0) != -7 || MGTTimeWarpSetSpeed(3.0) != -7
            || MGTTimeWarpGetSpeed() != 1.0) return 42;
    return 0;
}
'''
    partial_path = temp / 'partial_binding_harness.c'
    partial_binary = temp / 'partial_binding_harness'
    partial_path.write_text(partial_harness)
    subprocess.run([
        'cc', '-std=c11', '-D_DEFAULT_SOURCE', '-pthread', '-Wall', '-Wextra', '-Werror',
        '-I', str(temp / 'stubs'), '-I', str(NATIVE), '-I', str(NATIVE / 'vendor/fishhook'),
        str(partial_path), '-lm', '-o', str(partial_binary),
    ], check=True)
    subprocess.run([str(partial_binary)], check=True, timeout=10)

print("process_time_warp_install_contract_ok")
