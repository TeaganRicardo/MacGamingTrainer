#include <QuartzCore/CABase.h>
#include <mach/mach_time.h>
#include <mach-o/dyld.h>
#include <math.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>
#include <time.h>

#include "fishhook.h"
#include "TimeWarpMath.h"
#include "TimeWarpReadback.h"

#define MGT_EXPORT __attribute__((visibility("default")))
#define MGT_IMAGE_FILTER_CAPACITY 1024u

enum {
    MGT_HOOK_MACH_ABSOLUTE = 1u << 0,
    MGT_HOOK_MACH_CONTINUOUS = 1u << 1,
    MGT_HOOK_CLOCK_GETTIME = 1u << 2,
    MGT_HOOK_CA_MEDIA_TIME = 1u << 3,
};

enum {
    MGT_INSTALL_UNINSTALLED = 0,
    MGT_INSTALL_INSTALLED = 1,
    MGT_INSTALL_PARTIAL = 2,
    MGT_INSTALL_IN_PROGRESS = 3,
};

static _Atomic uint64_t sequence = 0;
static _Atomic uint64_t anchor_real_ticks = 0;
static _Atomic double anchor_offset_ticks = 0.0;
static _Atomic double trainer_speed = 1.0;
static _Atomic uint32_t hook_mask = 0;
static atomic_flag speed_lock = ATOMIC_FLAG_INIT;
static _Atomic bool installed = false;
static _Atomic bool binding_failure = false;
static _Atomic bool callback_registered = false;
static _Atomic bool image_filter_published = false;
static _Atomic unsigned image_filter_readers = 0;
static atomic_flag install_lock = ATOMIC_FLAG_INIT;

static mach_timebase_info_data_t timebase = {0, 0};
static struct {
    char names[MGT_IMAGE_FILTER_CAPACITY];
    size_t length;
} image_filter;

static void *original_mach_absolute = NULL;
static void *original_mach_continuous = NULL;
static void *original_clock_gettime = NULL;
static void *original_ca_media_time = NULL;

static void lock_speed(void) {
    while (atomic_flag_test_and_set_explicit(&speed_lock, memory_order_acquire)) {}
}

static void unlock_speed(void) {
    atomic_flag_clear_explicit(&speed_lock, memory_order_release);
}

static void lock_install(void) {
    while (atomic_flag_test_and_set_explicit(&install_lock, memory_order_acquire)) {}
}

static void unlock_install(void) {
    atomic_flag_clear_explicit(&install_lock, memory_order_release);
}

static bool valid_speed(double speed) {
    return mgt_time_warp_valid_coefficient(speed);
}

static double offset_ticks_at(uint64_t real_now) {
    /* README.md proves the release/acquire fence relationship for this snapshot. */
    for (;;) {
        uint64_t before = atomic_load_explicit(&sequence, memory_order_acquire);
        if (before & 1u) continue;
        uint64_t anchor = atomic_load_explicit(&anchor_real_ticks, memory_order_relaxed);
        double offset = atomic_load_explicit(&anchor_offset_ticks, memory_order_relaxed);
        double speed = atomic_load_explicit(&trainer_speed, memory_order_relaxed);
        atomic_thread_fence(memory_order_acquire);
        uint64_t after = atomic_load_explicit(&sequence, memory_order_acquire);
        if (before == after) {
            return offset + mgt_time_warp_elapsed_ticks(real_now, anchor) * (speed - 1.0);
        }
    }
}

static uint64_t apply_tick_offset(uint64_t real_value, double offset) {
    long double value = (long double)real_value + (long double)offset;
    if (value <= 0.0L) return 0;
    if (value >= (long double)UINT64_MAX) return UINT64_MAX;
    return (uint64_t)llroundl(value);
}

static double ticks_to_seconds(double ticks) {
    return ticks * (double)timebase.numer / (double)timebase.denom / 1000000000.0;
}

static int set_speed_continuous(double speed) {
    if (!valid_speed(speed)) return -1;
    lock_speed();
    if (speed != 1.0 && atomic_load_explicit(&binding_failure, memory_order_acquire)) {
        unlock_speed();
        return -7;
    }
    atomic_fetch_add_explicit(&sequence, 1, memory_order_acq_rel);
    atomic_thread_fence(memory_order_release);
    uint64_t now = mach_absolute_time();
    uint64_t anchor = atomic_load_explicit(&anchor_real_ticks, memory_order_relaxed);
    double offset = atomic_load_explicit(&anchor_offset_ticks, memory_order_relaxed);
    double previous = atomic_load_explicit(&trainer_speed, memory_order_relaxed);
    if (anchor != 0) {
        offset += (double)(now - anchor) * (previous - 1.0);
    }
    atomic_store_explicit(&anchor_real_ticks, now, memory_order_relaxed);
    atomic_store_explicit(&anchor_offset_ticks, offset, memory_order_relaxed);
    atomic_store_explicit(&trainer_speed, speed, memory_order_relaxed);
    atomic_fetch_add_explicit(&sequence, 1, memory_order_release);
    unlock_speed();
    return 0;
}

static uint64_t warped_mach_absolute_time(void) {
    uint64_t real = mach_absolute_time();
    return apply_tick_offset(real, offset_ticks_at(real));
}

static uint64_t warped_mach_continuous_time(void) {
    uint64_t reference = mach_absolute_time();
    uint64_t real = mach_continuous_time();
    return apply_tick_offset(real, offset_ticks_at(reference));
}

static bool should_warp_clock(clockid_t clock_id) {
    if (clock_id == CLOCK_MONOTONIC) return true;
#ifdef CLOCK_MONOTONIC_RAW
    if (clock_id == CLOCK_MONOTONIC_RAW) return true;
#endif
#ifdef CLOCK_MONOTONIC_RAW_APPROX
    if (clock_id == CLOCK_MONOTONIC_RAW_APPROX) return true;
#endif
#ifdef CLOCK_UPTIME_RAW
    if (clock_id == CLOCK_UPTIME_RAW) return true;
#endif
#ifdef CLOCK_UPTIME_RAW_APPROX
    if (clock_id == CLOCK_UPTIME_RAW_APPROX) return true;
#endif
    return false;
}

static int warped_clock_gettime(clockid_t clock_id, struct timespec *value) {
    int result = clock_gettime(clock_id, value);
    if (result != 0 || value == NULL || !should_warp_clock(clock_id)) return result;

    uint64_t reference = mach_absolute_time();
    double offset_seconds = ticks_to_seconds(offset_ticks_at(reference));
    long double seconds = (long double)value->tv_sec + (long double)value->tv_nsec / 1000000000.0L + offset_seconds;
    if (seconds < 0.0L) seconds = 0.0L;
    time_t whole = (time_t)floorl(seconds);
    long double fraction = seconds - (long double)whole;
    value->tv_sec = whole;
    value->tv_nsec = (long)llroundl(fraction * 1000000000.0L);
    if (value->tv_nsec >= 1000000000L) {
        value->tv_sec += 1;
        value->tv_nsec -= 1000000000L;
    }
    return result;
}

static CFTimeInterval warped_ca_current_media_time(void) {
    uint64_t reference = mach_absolute_time();
    return CACurrentMediaTime() + ticks_to_seconds(offset_ticks_at(reference));
}

static const char *image_basename(const char *path) {
    const char *slash = strrchr(path, '/');
    return slash ? slash + 1 : path;
}

static bool selected_image_name(const char *path) {
    if (path == NULL) return false;
    const char *basename = image_basename(path);
    const char *cursor = image_filter.names;
    const char *limit = image_filter.names + image_filter.length;
    while (cursor < limit) {
        const char *newline = memchr(cursor, '\n', (size_t)(limit - cursor));
        const char *end = newline ? newline : limit;
        size_t length = (size_t)(end - cursor);
        /* Absolute entries select a single dyld path. Existing callers
         * passing a list of bare names retain basename matching. */
        const char *name = *cursor == '/' ? path : basename;
        if (length == strlen(name) && memcmp(cursor, name, length) == 0) return true;
        cursor = newline ? newline + 1 : limit;
    }
    return false;
}

static const char *path_for_header(const struct mach_header *header) {
    uint32_t count = _dyld_image_count();
    for (uint32_t index = 0; index < count; index++) {
        if (_dyld_get_image_header(index) == header) return _dyld_get_image_name(index);
    }
    return NULL;
}

static void rebind_selected_image(const struct mach_header *header, intptr_t slide) {
    atomic_fetch_add_explicit(&image_filter_readers, 1, memory_order_acquire);
    if (!atomic_load_explicit(&image_filter_published, memory_order_acquire)) {
        atomic_fetch_sub_explicit(&image_filter_readers, 1, memory_order_release);
        return;
    }

    const char *path = path_for_header(header);
    if (!selected_image_name(path)) {
        atomic_fetch_sub_explicit(&image_filter_readers, 1, memory_order_release);
        return;
    }

    struct rebinding_result results[4] = {{0}};
    struct rebinding bindings[] = {
        {"mach_absolute_time", (void *)warped_mach_absolute_time, &original_mach_absolute, &results[0]},
        {"mach_continuous_time", (void *)warped_mach_continuous_time, &original_mach_continuous, &results[1]},
        {"clock_gettime", (void *)warped_clock_gettime, &original_clock_gettime, &results[2]},
        {"CACurrentMediaTime", (void *)warped_ca_current_media_time, &original_ca_media_time, &results[3]},
    };
    int result = rebind_symbols_image((void *)header, slide, bindings, sizeof(bindings) / sizeof(bindings[0]));
    const uint32_t bits[] = {MGT_HOOK_MACH_ABSOLUTE, MGT_HOOK_MACH_CONTINUOUS,
                             MGT_HOOK_CLOCK_GETTIME, MGT_HOOK_CA_MEDIA_TIME};
    uint32_t bound = 0;
    bool failed = result != 0;
    for (size_t index = 0; index < sizeof(results) / sizeof(results[0]); ++index) {
        if (results[index].rebound != 0) bound |= bits[index];
        if (results[index].failed != 0) failed = true;
    }
    atomic_fetch_or_explicit(&hook_mask, bound, memory_order_release);
    if (failed) {
        atomic_store_explicit(&binding_failure, true, memory_order_release);
        atomic_store_explicit(&image_filter_published, false, memory_order_release);
        set_speed_continuous(1.0);
    }
    atomic_fetch_sub_explicit(&image_filter_readers, 1, memory_order_release);
}

static void rebind_loaded_images(void) {
    uint32_t count = _dyld_image_count();
    for (uint32_t index = 0; index < count; index++) {
        const struct mach_header *header = _dyld_get_image_header(index);
        if (header != NULL) {
            rebind_selected_image(header, _dyld_get_image_vmaddr_slide(index));
        }
    }
}

MGT_EXPORT uint32_t MGTTimeWarpABI(void) {
    return MGT_TIME_WARP_ABI;
}

MGT_EXPORT uint32_t MGTTimeWarpHookMask(void) {
    return atomic_load_explicit(&hook_mask, memory_order_acquire);
}

MGT_EXPORT int MGTTimeWarpInstallState(const char *image_names, size_t length) {
    if (atomic_load_explicit(&binding_failure, memory_order_acquire)) return MGT_INSTALL_PARTIAL;
    if (atomic_load_explicit(&installed, memory_order_acquire)) {
        if (image_names == NULL || length != image_filter.length
                || memcmp(image_names, image_filter.names, length) != 0) return -4;
        return MGT_INSTALL_INSTALLED;
    }
    if (atomic_load_explicit(&image_filter_published, memory_order_acquire)) return MGT_INSTALL_IN_PROGRESS;
    return MGT_INSTALL_UNINSTALLED;
}

MGT_EXPORT double MGTTimeWarpGetSpeed(void) {
    return atomic_load_explicit(&trainer_speed, memory_order_acquire);
}

MGT_EXPORT int MGTTimeWarpInstall(const char *image_names, size_t length, double speed) {
    if (image_names == NULL || length == 0 || length >= MGT_IMAGE_FILTER_CAPACITY) return -2;
    if (!valid_speed(speed)) return -1;

    lock_install();
    if (atomic_load_explicit(&binding_failure, memory_order_acquire)) {
        unlock_install();
        return -7;
    }
    if (atomic_load_explicit(&installed, memory_order_acquire)) {
        int result;
        if (length != image_filter.length || memcmp(image_names, image_filter.names, length) != 0) {
            result = -4;
        } else if (atomic_load_explicit(&hook_mask, memory_order_acquire) == 0) {
            result = -3;
        } else {
            result = set_speed_continuous(speed);
        }
        unlock_install();
        return result;
    }

    memcpy(image_filter.names, image_names, length);
    image_filter.names[length] = '\0';
    image_filter.length = length;

    if (mach_timebase_info(&timebase) != KERN_SUCCESS || timebase.numer == 0 || timebase.denom == 0) {
        unlock_install();
        return -5;
    }

    /* Publish an immutable filter while callbacks may read it. Failed installs
     * unpublish and drain readers before allowing a later retry to replace it. */
    atomic_store_explicit(&image_filter_published, true, memory_order_release);
    bool was_registered = atomic_exchange_explicit(&callback_registered, true, memory_order_acq_rel);
    if (!was_registered) {
        /* dyld invokes a newly registered callback synchronously for loaded
         * images. The callback must not acquire install_lock. */
        _dyld_register_func_for_add_image(rebind_selected_image);
    } else {
        rebind_loaded_images();
    }

    if (atomic_load_explicit(&binding_failure, memory_order_acquire)) {
        atomic_store_explicit(&image_filter_published, false, memory_order_release);
        while (atomic_load_explicit(&image_filter_readers, memory_order_acquire) != 0) {}
        set_speed_continuous(1.0);
        unlock_install();
        return -7;
    }

    if (atomic_load_explicit(&hook_mask, memory_order_acquire) == 0) {
        atomic_store_explicit(&image_filter_published, false, memory_order_release);
        while (atomic_load_explicit(&image_filter_readers, memory_order_acquire) != 0) {}

        if (atomic_load_explicit(&binding_failure, memory_order_acquire)) {
            unlock_install();
            return -7;
        }
        /* A callback that began before publication was disabled may have bound
         * a hook while we drained it. Preserve that successful install. */
        if (atomic_load_explicit(&hook_mask, memory_order_acquire) == 0) {
            unlock_install();
            return -3;
        }
        atomic_store_explicit(&image_filter_published, true, memory_order_release);
    }

    /* A failed first admission has no clock history. Start accumulating
     * offset only once a binding receipt proves the clock is in use. */
    if (set_speed_continuous(speed) != 0) {
        unlock_install();
        return -7;
    }
    atomic_store_explicit(&installed, true, memory_order_release);
    unlock_install();
    return 0;
}

MGT_EXPORT int MGTTimeWarpSetSpeed(double speed) {
    if (atomic_load_explicit(&binding_failure, memory_order_acquire)) return -7;
    if (!atomic_load_explicit(&installed, memory_order_acquire)) return -6;
    if (atomic_load_explicit(&hook_mask, memory_order_acquire) == 0) return -3;
    return set_speed_continuous(speed);
}
