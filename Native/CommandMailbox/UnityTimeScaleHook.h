#ifndef MGT_UNITY_TIME_SCALE_HOOK_H
#define MGT_UNITY_TIME_SCALE_HOOK_H
#include "UnityTimeScale.h"
#include "MailboxPatch.h"

static int mgtRdvReadImageUuid(uintptr_t base, uint8_t out_uuid[16]);

typedef struct {
    MGTUnitySpeed speed;
    _Atomic uintptr_t *getSlot, *setSlot;
    float (*hookedGet)(void);
    void (*hookedSet)(float);
    int32_t minimum, maximum;
    bool installed;
} MGTUnitySpeedHook;

typedef struct { uintptr_t address; const char *prefix; } MGTUnitySpeedWitness;

static inline bool mgtUnitySpeedSlotsCurrent(const MGTUnitySpeedHook *hook) {
    if (!hook->getSlot || !hook->setSlot) return false;
    uintptr_t get = atomic_load_explicit(hook->getSlot, memory_order_acquire);
    uintptr_t set = atomic_load_explicit(hook->setSlot, memory_order_acquire);
    return hook->installed
        ? get == (uintptr_t)hook->hookedGet && set == (uintptr_t)hook->hookedSet
        : (!get || get == (uintptr_t)hook->speed.get) && (!set || set == (uintptr_t)hook->speed.set);
}

static inline void mgtUnitySpeedBind(MGTUnitySpeedHook *hook, void *assembly, uintptr_t base,
                                     const MGTUnitySpeedWitness *witnesses, size_t count, uintptr_t slots,
                                     const uint8_t expectedUUID[16]) {
    void *(*resolve)(const char *) = dlsym(assembly, "il2cpp_resolve_icall");
    if (!base || !resolve) return;
    for (size_t i = 0; i < count; ++i)
        if (!prefixMatches(base + witnesses[i].address, witnesses[i].prefix)) return;
    void *getter = resolve("UnityEngine.Time::get_timeScale()");
    void *setter = resolve("UnityEngine.Time::set_timeScale(System.Single)");
    Dl_info get, set;
    uint8_t uuid[16];
    if (!getter || !setter || !dladdr(getter, &get) || !dladdr(setter, &set) ||
        get.dli_fbase != set.dli_fbase ||
        !mgtRdvReadImageUuid((uintptr_t)get.dli_fbase, uuid) || memcmp(uuid, expectedUUID, sizeof uuid)) return;
    MGTPatchPages pages;
    uintptr_t slot = base + slots;
    if (!mgtPatchPages(slot, 2 * sizeof(uintptr_t), &pages) ||
        pages.protection != (VM_PROT_READ | VM_PROT_WRITE)) return;
    hook->speed.get = (float (*)(void))getter;
    hook->speed.set = (void (*)(float))setter;
    hook->getSlot = (_Atomic uintptr_t *)slot;
    hook->setSlot = hook->getSlot + 1;
}

static inline bool mgtUnitySpeedInstall(MGTUnitySpeedHook *hook) {
    if (!mgtUnitySpeedSlotsCurrent(hook)) return false;
    if (hook->installed) return true;
    uintptr_t get = atomic_load_explicit(hook->getSlot, memory_order_acquire);
    uintptr_t set = atomic_load_explicit(hook->setSlot, memory_order_acquire);
    if (mgtPatchDataSlot((uintptr_t)hook->getSlot, get, (uintptr_t)hook->hookedGet)) return false;
    if (mgtPatchDataSlot((uintptr_t)hook->setSlot, set, (uintptr_t)hook->hookedSet)) {
        // No factor has been set. Restore the first slot; even if a foreign
        // write replaced it meanwhile, this wrapper remains neutral.
        (void)mgtPatchDataSlot((uintptr_t)hook->getSlot, (uintptr_t)hook->hookedGet, (uintptr_t)hook->speed.get);
        return false;
    }
    hook->installed = true;
    return true;
}

static inline MGTUnitySpeedOutcome mgtUnitySpeedExecute(MGTUnitySpeedHook *hook, int32_t points,
                                                         int32_t *actual, bool *hasActual) {
    *hasActual = false;
    if (!hook->speed.get || !hook->speed.set || !mgtUnitySpeedSlotsCurrent(hook)) return MGT_UNITY_SPEED_NOT_STARTED;
    if (points != 100) {
        // Don't install hooks or enable a factor while the game's stock clock is paused.
        float stock = mgtUnitySpeedGet(&hook->speed);
        if (!mgtUnitySpeedValidStock(stock) || stock == 0 || !mgtUnitySpeedInstall(hook)) return MGT_UNITY_SPEED_NOT_STARTED;
    }
    return mgtUnitySpeedChange(&hook->speed, points, hook->minimum, hook->maximum, actual, hasActual);
}

static inline bool mgtUnitySpeedClear(MGTUnitySpeedHook *hook) {
    MGTUnitySpeed *speed = &hook->speed;
    if (speed->get && speed->set && (speed->points != 100 || speed->owned || speed->resetPending))
        return mgtUnitySpeedNeutral(speed);
    return true;
}

static inline void mgtUnitySpeedFormat(const MGTUnitySpeedHook *hook, bool *available, char value[24]) {
    int32_t points;
    *available = mgtUnitySpeedSlotsCurrent(hook) && mgtUnitySpeedValidStock(hook->speed.get());
    memcpy(value, "null", 5);
    if (*available && mgtUnitySpeedActual(&hook->speed, &points))
        snprintf(value, 24, "%d.%02d", points / 100, points % 100);
}
#endif
