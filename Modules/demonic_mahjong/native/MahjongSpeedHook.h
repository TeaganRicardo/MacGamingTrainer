#ifndef MGT_MAHJONG_SPEED_HOOK_H
#define MGT_MAHJONG_SPEED_HOOK_H
#include "MahjongSpeed.h"
#include "MailboxPatch.h"

// Installed GameAssembly UUID is checked before this binding. The two
// IL2CPP Time wrappers resolve and tail-call these exact adjacent bss slots:
// get 0x5021e1c -> 0x693f6f0, set 0x5021e5c -> 0x693f6f8.
// Every stock get/set call crosses the wrappers; no timer or code patch.
static MahjongSpeed speedState = {.points = 100};
static _Atomic uintptr_t *speedGetSlot, *speedSetSlot;
static bool speedInstalled;
static int mgtRdvReadImageUuid(uintptr_t base, uint8_t out_uuid[16]);

static float hookedSpeedGet(void) {
    return pthread_main_np() ? gameSpeedGet(&speedState) : speedState.get();
}
static void hookedSpeedSet(float stock) {
    if (pthread_main_np()) gameSpeedSetForLease(&speedState, stock,
        (speedState.points==100&&!speedState.owned&&!speedState.resetPending)||mahjongEffectLeaseCurrent());
    else speedState.set(stock);
}
static bool sameSpeedEngine(void *getter, void *setter) {
    static const uint8_t expected[16] = {
        0x31,0x1d,0x89,0xb8,0x9d,0x0d,0x36,0x2e,0xa8,0xdd,0xe5,0xa0,0x4f,0xe8,0xc1,0x88
    };
    Dl_info get, set;
    uint8_t uuid[16];
    return getter && setter && dladdr(getter, &get) && dladdr(setter, &set) && get.dli_fbase == set.dli_fbase &&
        mgtRdvReadImageUuid((uintptr_t)get.dli_fbase, uuid) && !memcmp(uuid, expected, sizeof(uuid));
}
static bool speedSlotsCurrent(void) {
    if (!speedGetSlot || !speedSetSlot) return false;
    uintptr_t get = atomic_load_explicit(speedGetSlot, memory_order_acquire);
    uintptr_t set = atomic_load_explicit(speedSetSlot, memory_order_acquire);
    return speedInstalled ?
        get == (uintptr_t)hookedSpeedGet && set == (uintptr_t)hookedSpeedSet :
        (!get || get == (uintptr_t)speedState.get) && (!set || set == (uintptr_t)speedState.set);
}
static void bindSpeed(void *assembly, uintptr_t base) {
    void *(*resolve)(const char *) = dlsym(assembly, "il2cpp_resolve_icall");
    if (!base || !resolve || !prefixMatches(base + 0x5021e1c, "f44fbea9fd7b01a9fd430091f3c800d0") ||
        !prefixMatches(base + 0x5021e5c, "e923bd6df44f01a9fd7b02a9fd830091") ||
        !prefixMatches(base + 0x5021e2c, "607a43f9800000b4fd7b41a9f44fc2a8") ||
        !prefixMatches(base + 0x5021e6c, "f3c800d0607e43f9a00000b4fd7b42a9")) return;
    void *getter = resolve("UnityEngine.Time::get_timeScale()");
    void *setter = resolve("UnityEngine.Time::set_timeScale(System.Single)");
    if (!sameSpeedEngine(getter, setter)) return;
    MGTPatchPages pages;
    uintptr_t slot = base + 0x693f6f0;
    if (!mgtPatchPages(slot, 2 * sizeof(uintptr_t), &pages) ||
        pages.protection != (VM_PROT_READ | VM_PROT_WRITE)) return;
    speedState.get = (float (*)(void))getter;
    speedState.set = (void (*)(float))setter;
    speedGetSlot = (_Atomic uintptr_t *)slot;
    speedSetSlot = speedGetSlot + 1;
}
static bool installSpeedHooks(void) {
    if (!speedSlotsCurrent()) return false;
    if (speedInstalled) return true;
    uintptr_t get = atomic_load_explicit(speedGetSlot, memory_order_acquire);
    uintptr_t set = atomic_load_explicit(speedSetSlot, memory_order_acquire);
    if (mgtPatchDataSlot((uintptr_t)speedGetSlot, get, (uintptr_t)hookedSpeedGet)) return false;
    if (mgtPatchDataSlot((uintptr_t)speedSetSlot, set, (uintptr_t)hookedSpeedSet)) {
        // No non-neutral factor has been set. Restore the first slot; even if
        // competing code changed it meanwhile, this wrapper remains neutral.
        (void)mgtPatchDataSlot((uintptr_t)speedGetSlot, (uintptr_t)hookedSpeedGet, (uintptr_t)speedState.get);
        return false;
    }
    speedInstalled = true;
    return true;
}
static SpeedOutcome executeSpeed(int32_t points, int32_t *actual, bool *hasActual) {
    *hasActual = false;
    if (!speedState.get || !speedState.set || !speedSlotsCurrent()) return SPEED_NOT_STARTED;
    if (points != 100) {
        // Don't install or enable anything while the real stock game is paused.
        float stock = gameSpeedGet(&speedState);
        if (!validSpeedStock(stock) || stock == 0 || !installSpeedHooks()) return SPEED_NOT_STARTED;
    }
    return changeSpeed(&speedState, points, actual, hasActual);
}
static bool clearSpeed(void) {
    if (speedState.get && speedState.set && (speedState.points != 100 || speedState.owned || speedState.resetPending))
        return neutralSpeed(&speedState);
    return true;
}
static void formatSpeed(bool *available, char value[24]) {
    int32_t points;
    *available = speedSlotsCurrent() && validSpeedStock(speedState.get());
    memcpy(value, "null", 5);
    if (*available && actualSpeed(&speedState, &points))
        snprintf(value, 24, "%d.%02d", points / 100, points % 100);
}
#endif
