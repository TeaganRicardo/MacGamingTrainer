#ifndef MGT_UNITY_TIME_SCALE_H
#define MGT_UNITY_TIME_SCALE_H
#include <stdint.h>
#include <math.h>
#include <stdbool.h>

// The game's own speed controls and pause state own stock. The trainer
// composes a coefficient over it; an independent engine write supersedes
// the last exact readback rather than being overwritten by stale stock.
typedef struct {
    float (*get)(void);
    void (*set)(float);
    int32_t points;
    float stock, readback;
    bool owned, resetPending;
} MGTUnitySpeed;
typedef enum { MGT_UNITY_SPEED_NOT_STARTED, MGT_UNITY_SPEED_CONFIRMED, MGT_UNITY_SPEED_UNCONFIRMED } MGTUnitySpeedOutcome;

static inline bool mgtUnitySpeedValidStock(float value) { return isfinite(value) && value >= 0; }
static inline float mgtUnitySpeedScaleStock(float value, int32_t points) { return value * ((float)points / 100.0f); }
static inline bool mgtUnitySpeedOwned(const MGTUnitySpeed *speed, float raw) {
    return speed->owned && mgtUnitySpeedValidStock(raw) && raw == speed->readback;
}
static inline float mgtUnitySpeedGet(const MGTUnitySpeed *speed) {
    float raw = speed->get();
    return mgtUnitySpeedOwned(speed, raw) ? speed->stock : raw;
}
static inline void mgtUnitySpeedSet(MGTUnitySpeed *speed, float stock) {
    float effective = mgtUnitySpeedScaleStock(stock, speed->points);
    if (speed->points == 100 || !mgtUnitySpeedValidStock(stock) || !mgtUnitySpeedValidStock(effective)) {
        speed->set(stock);
        speed->points = 100;
        float read = speed->get();
        if (speed->owned && (!mgtUnitySpeedValidStock(read) || read != stock)) {
            // An attempted neutral stock write did not prove release.
            speed->resetPending = true;
            if (mgtUnitySpeedValidStock(read)) speed->readback = read;
            return;
        }
        speed->owned = speed->resetPending = false;
        return;
    }
    speed->stock = stock;
    speed->set(effective);
    speed->readback = speed->get();
    speed->owned = mgtUnitySpeedValidStock(speed->readback);
    speed->resetPending = false;
}
static inline void mgtUnitySpeedSetForLease(MGTUnitySpeed *speed,float stock,bool liveLease) {
    if(!liveLease){
        speed->points=100;
        if(mgtUnitySpeedValidStock(stock))speed->stock=stock;
    }
    mgtUnitySpeedSet(speed,stock);
}
static inline bool mgtUnitySpeedActual(const MGTUnitySpeed *speed, int32_t *points) {
    float raw = speed->get();
    if (!mgtUnitySpeedValidStock(raw) || speed->resetPending) return false;
    if (speed->points == 100 && !speed->owned) { *points = 100; return true; }
    if (!mgtUnitySpeedOwned(speed, raw) || speed->stock == 0 ||
        raw != mgtUnitySpeedScaleStock(speed->stock, speed->points)) return false;
    *points = speed->points;
    return true;
}
static inline bool mgtUnitySpeedNeutral(MGTUnitySpeed *speed) {
    float raw = speed->get();
    speed->points = 100; // all subsequent stock writes are neutral, even if readback fails
    if (!mgtUnitySpeedValidStock(raw)) { speed->resetPending = speed->owned; return false; }
    if (speed->resetPending && !mgtUnitySpeedOwned(speed, raw)) {
        // A subsequent observed engine value displaced the last exact held
        // readback. Never restore stale stock over that independent write.
        speed->owned = speed->resetPending = false;
        return true;
    }
    if (mgtUnitySpeedOwned(speed, raw) && raw != speed->stock) {
        speed->set(speed->stock);
        float restored = speed->get();
        if (!mgtUnitySpeedValidStock(restored) || restored != speed->stock) {
            speed->resetPending = true;
            if (mgtUnitySpeedValidStock(restored)) speed->readback = restored;
            return false;
        }
    }
    // A stock/foreign write that already displaced the exact owned value
    // is authoritative. Do not restore an old stock value over it.
    speed->owned = speed->resetPending = false;
    return true;
}
static inline MGTUnitySpeedOutcome mgtUnitySpeedChange(MGTUnitySpeed *speed, int32_t points,
                                                        int32_t minimum, int32_t maximum,
                                                        int32_t *actual, bool *hasActual) {
    *hasActual = false;
    if (points < minimum || points > maximum) return MGT_UNITY_SPEED_NOT_STARTED;
    if (points == 100) {
        bool neutral = mgtUnitySpeedNeutral(speed);
        *hasActual = mgtUnitySpeedActual(speed, actual);
        return neutral && *hasActual && *actual == 100 ? MGT_UNITY_SPEED_CONFIRMED : MGT_UNITY_SPEED_UNCONFIRMED;
    }
    float raw = speed->get();
    float stock = mgtUnitySpeedOwned(speed, raw) ? speed->stock : raw;
    if (!mgtUnitySpeedValidStock(stock) || stock == 0 || !mgtUnitySpeedValidStock(mgtUnitySpeedScaleStock(stock, points)) || speed->resetPending)
        return MGT_UNITY_SPEED_NOT_STARTED;
    if (speed->points == points && mgtUnitySpeedActual(speed, actual)) {
        *hasActual = true;
        return MGT_UNITY_SPEED_CONFIRMED;
    }
    speed->points = points;
    mgtUnitySpeedSet(speed, stock);
    *hasActual = mgtUnitySpeedActual(speed, actual);
    return *hasActual && *actual == points ? MGT_UNITY_SPEED_CONFIRMED : MGT_UNITY_SPEED_UNCONFIRMED;
}
#endif
