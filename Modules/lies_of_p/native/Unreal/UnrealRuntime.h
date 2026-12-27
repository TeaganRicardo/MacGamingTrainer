#ifndef MGT_UNREAL_RUNTIME_H
#define MGT_UNREAL_RUNTIME_H

#include <math.h>
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <objc/message.h>
#include <objc/runtime.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include "UnrealImage.h"
#include "../SupportedSymbols.h"

/* Native UE4 macOS ABI. The pack supplies symbols for one verified image.
 * Do not retain UObject pointers beyond the current game-thread callback. */
typedef struct {
    int32_t index;
    int32_t serial;
} MGTUnrealWeakObject;

typedef struct {
    Class task_class;
    const uint32_t *thread_id;
    const uint8_t *thread_initialized;
    const uint8_t *running;
    const uint8_t *exit_requested;
    const uint8_t *collecting;
    void *const *engine;
    void *const *world;
    bool (*is_game_world)(const void *);
    bool (*has_begun_play)(const void *);
    void *(*get_player)(const void *, int32_t);
    bool (*is_local)(const void *);
    void *(*get_class)(const void *);
    bool (*is_child)(void *, void *);
    void (*weak_assign)(MGTUnrealWeakObject *, const void *);
    void *(*weak_get)(const MGTUnrealWeakObject *);
    void *(*world_settings)(const void *, bool, bool);
    float (*get_dilation)(const void *);
    void (*set_dilation)(const void *, float);
} MGTUnrealAPI;

static inline bool mgt_unreal_bind(MGTUnrealImage image, MGTUnrealAPI *api) {
    if (!image || !api) return false;
    MGTUnrealAPI bound;
#define MGT_UE_BIND(member, symbol) \
    if (!(bound.member = (__typeof__(bound.member))mgt_unreal_address(image, symbol))) return false
    MGT_UE_BIND(task_class, UE_APPLE_ASYNC_TASK);
    MGT_UE_BIND(thread_id, UE_GAME_THREAD_ID);
    MGT_UE_BIND(thread_initialized, UE_GAME_THREAD_INITIALIZED);
    MGT_UE_BIND(running, UE_RUNNING);
    MGT_UE_BIND(exit_requested, UE_EXIT_REQUESTED);
    MGT_UE_BIND(collecting, UE_GARBAGE_COLLECTING);
    MGT_UE_BIND(engine, UE_ENGINE);
    MGT_UE_BIND(world, UE_WORLD);
    MGT_UE_BIND(is_game_world, UE_IS_GAME_WORLD);
    MGT_UE_BIND(has_begun_play, UE_HAS_BEGUN_PLAY);
    MGT_UE_BIND(get_player, UE_GET_PLAYER);
    MGT_UE_BIND(is_local, UE_IS_LOCAL);
    MGT_UE_BIND(get_class, UE_GET_CLASS);
    MGT_UE_BIND(is_child, UE_IS_CHILD);
    MGT_UE_BIND(weak_assign, UE_WEAK_ASSIGN);
    MGT_UE_BIND(weak_get, UE_WEAK_GET);
    MGT_UE_BIND(world_settings, UE_WORLD_SETTINGS);
    MGT_UE_BIND(get_dilation, UE_GET_DILATION);
    MGT_UE_BIND(set_dilation, UE_SET_DILATION);
#undef MGT_UE_BIND
    *api = bound;
    return true;
}

static inline bool mgt_unreal_is_game_thread(const MGTUnrealAPI *api) {
    return api && api->thread_initialized && __atomic_load_n(api->thread_initialized, __ATOMIC_ACQUIRE)
        && __atomic_load_n(api->thread_id, __ATOMIC_RELAXED) == pthread_mach_thread_np(pthread_self());
}

static inline bool mgt_unreal_running(const MGTUnrealAPI *api) {
    return api && api->running && __atomic_load_n(api->running, __ATOMIC_ACQUIRE)
        && !__atomic_load_n(api->exit_requested, __ATOMIC_ACQUIRE);
}

/* GuardedMain services one task after each engine tick. The caller coalesces
 * pending work and checks its lease on delivery, including after a long load.
 * Returning true consumes our task even if the lease or player has changed. */
static inline bool mgt_unreal_enqueue(const MGTUnrealAPI *api, void (^callback)(void)) {
    // The pack's C-only linker does not require an Objective-C framework.
    // Bind the public runtime supplied by the running Cocoa game once.
    typedef void (*CreateTask)(id, SEL, bool (^)(void));
    static dispatch_once_t once;
    static Class cls;
    static SEL create;
    static CreateTask send;
    if (!callback || !mgt_unreal_running(api) || !api->task_class) return false;
    dispatch_once(&once, ^{
        Class (*lookup)(const char *) = dlsym(RTLD_DEFAULT, "objc_lookUpClass");
        SEL (*selector)(const char *) = dlsym(RTLD_DEFAULT, "sel_registerName");
        Method (*method)(Class, SEL) = dlsym(RTLD_DEFAULT, "class_getClassMethod");
        if (!lookup || !selector || !method) return;
        cls = lookup("FAppleAsyncTask");
        create = selector("CreateTaskWithBlock:");
        if (cls && create && method(cls, create)) send = (CreateTask)dlsym(RTLD_DEFAULT, "objc_msgSend");
    });
    if (!send || api->task_class != cls) return false;
    send((id)cls, create, ^bool {
        callback();
        return true;
    });
    return true;
}

/* UE assigns an object serial lazily. Resolving its weak pointer rejects
 * objects already pending destruction and distinguishes address reuse. */
static inline uint64_t mgt_unreal_identity(const MGTUnrealAPI *api, void *object) {
    if (!object || !mgt_unreal_is_game_thread(api) || !mgt_unreal_running(api) || *api->collecting) return 0;
    MGTUnrealWeakObject weak = { -1, 0 };
    api->weak_assign(&weak, object);
    if (weak.index < 0 || !weak.serial || api->weak_get(&weak) != object) return 0;
    return ((uint64_t)(uint32_t)weak.serial << 32) | (uint32_t)weak.index;
}

static inline void *mgt_unreal_world(const MGTUnrealAPI *api) {
    if (!mgt_unreal_is_game_thread(api) || !mgt_unreal_running(api) || *api->collecting || !*api->engine)
        return NULL;
    void *world = *api->world;
    return mgt_unreal_identity(api, world) && api->is_game_world(world) && api->has_begun_play(world)
        ? world : NULL;
}

static inline void *mgt_unreal_player(const MGTUnrealAPI *api, void *world, void *(*player_class)(void)) {
    if (!world || !player_class || world != mgt_unreal_world(api)) return NULL;
    void *player = api->get_player(world, 0);
    if (!mgt_unreal_identity(api, player) || !api->is_local(player)) return NULL;
    void *actual = api->get_class(player);
    void *expected = player_class();
    return actual && expected && api->is_child(actual, expected) ? player : NULL;
}

/* UE's getter unconditionally dereferences the persistent level's settings
 * when it finds a world. Loading can leave the level or settings unavailable. */
static inline uint64_t mgt_unreal_settings_identity(const MGTUnrealAPI *api, void *world) {
    if (!world || world != mgt_unreal_world(api)) return 0;
    return mgt_unreal_identity(api, api->world_settings(world, false, true));
}

static inline float mgt_unreal_speed(const MGTUnrealAPI *api, void *world) {
    if (!mgt_unreal_settings_identity(api, world)) return NAN;
    float speed = api->get_dilation(world);
    return isfinite(speed) && speed > 0 ? speed : NAN;
}

static inline float mgt_unreal_set_speed(const MGTUnrealAPI *api, void *world, float factor) {
    if (!isfinite(factor) || factor <= 0 || !isfinite(mgt_unreal_speed(api, world))) return NAN;
    api->set_dilation(world, factor);
    return mgt_unreal_speed(api, world); // The world can clamp the requested dilation.
}

#endif
