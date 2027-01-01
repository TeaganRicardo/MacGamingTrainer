#ifndef MGT_MAHJONG_SPEED_HOOK_H
#define MGT_MAHJONG_SPEED_HOOK_H
#include "MahjongSpeed.h"
#include "UnityTimeScaleHook.h"

// Installed GameAssembly UUID is checked before this binding. The two
// IL2CPP Time wrappers resolve and tail-call these exact adjacent bss slots:
// get 0x5021e1c -> 0x693f6f0, set 0x5021e5c -> 0x693f6f8.
// Every stock get/set call crosses the wrappers; no timer or code patch.
static float hookedSpeedGet(void);
static void hookedSpeedSet(float stock);
static MGTUnitySpeedHook speedHook = {
    .speed = {.points = 100}, .hookedGet = hookedSpeedGet, .hookedSet = hookedSpeedSet,
    .minimum = MAHJONG_SPEED_MIN_POINTS, .maximum = MAHJONG_SPEED_MAX_POINTS
};

static float hookedSpeedGet(void) {
    return pthread_main_np() ? mgtUnitySpeedGet(&speedHook.speed) : speedHook.speed.get();
}
static void hookedSpeedSet(float stock) {
    MGTUnitySpeed *speed = &speedHook.speed;
    if (pthread_main_np()) mgtUnitySpeedSetForLease(speed, stock,
        (speed->points==100&&!speed->owned&&!speed->resetPending)||mahjongEffectLeaseCurrent());
    else speed->set(stock);
}
static void bindSpeed(void *assembly, uintptr_t base) {
    static const uint8_t expected[16] = {
        0x31,0x1d,0x89,0xb8,0x9d,0x0d,0x36,0x2e,0xa8,0xdd,0xe5,0xa0,0x4f,0xe8,0xc1,0x88
    };
    static const MGTUnitySpeedWitness witnesses[] = {
        {0x5021e1c, "f44fbea9fd7b01a9fd430091f3c800d0"},
        {0x5021e5c, "e923bd6df44f01a9fd7b02a9fd830091"},
        {0x5021e2c, "607a43f9800000b4fd7b41a9f44fc2a8"},
        {0x5021e6c, "f3c800d0607e43f9a00000b4fd7b42a9"}
    };
    mgtUnitySpeedBind(&speedHook, assembly, base, witnesses, sizeof witnesses / sizeof *witnesses, 0x693f6f0, expected);
}
#endif
