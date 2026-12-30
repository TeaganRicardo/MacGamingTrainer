#ifndef MGT_MAHJONG_SPEED_H
#define MGT_MAHJONG_SPEED_H
#include "MailboxProtocol.h"
#include <math.h>
#include <stdbool.h>

// The game's own TimeScaleButton/menu/pause code owns stock. Our process
// coefficient never replaces that setting. Only the exact managed wrapper's
// engine calls are composed; a foreign engine change is not overwritten.
typedef struct {
    float (*get)(void);
    void (*set)(float);
    int32_t points;
    float stock, readback;
    bool owned, resetPending;
} MahjongSpeed;
typedef enum { SPEED_NOT_STARTED, SPEED_CONFIRMED, SPEED_UNCONFIRMED } SpeedOutcome;

static bool validSpeedStock(float value) { return isfinite(value) && value >= 0; }
static float scaleStock(float value, int32_t points) { return value * ((float)points / 100.0f); }
static bool ownsSpeed(MahjongSpeed *speed, float raw) {
    return speed->owned && validSpeedStock(raw) && raw == speed->readback;
}
static float gameSpeedGet(MahjongSpeed *speed) {
    float raw = speed->get();
    return ownsSpeed(speed, raw) ? speed->stock : raw;
}
static void gameSpeedSet(MahjongSpeed *speed, float stock) {
    float effective = scaleStock(stock, speed->points);
    if (speed->points == 100 || !validSpeedStock(stock) || !validSpeedStock(effective)) {
        speed->set(stock);
        speed->points = 100;
        float read = speed->get();
        if (speed->owned && (!validSpeedStock(read) || read != stock)) {
            // An attempted neutral stock write did not prove release.
            speed->resetPending = true;
            if (validSpeedStock(read)) speed->readback = read;
            return;
        }
        speed->owned = speed->resetPending = false;
        return;
    }
    speed->stock = stock;
    speed->set(effective);
    speed->readback = speed->get();
    speed->owned = validSpeedStock(speed->readback);
    speed->resetPending = false;
}
static void gameSpeedSetForLease(MahjongSpeed *speed,float stock,bool liveLease) {
    if(!liveLease){
        speed->points=100;
        if(validSpeedStock(stock))speed->stock=stock;
    }
    gameSpeedSet(speed,stock);
}
static bool actualSpeed(MahjongSpeed *speed, int32_t *points) {
    float raw = speed->get();
    if (!validSpeedStock(raw) || speed->resetPending) return false;
    if (speed->points == 100 && !speed->owned) { *points = 100; return true; }
    if (!ownsSpeed(speed, raw) || speed->stock == 0 ||
        raw != scaleStock(speed->stock, speed->points)) return false;
    *points = speed->points;
    return true;
}
static bool neutralSpeed(MahjongSpeed *speed) {
    float raw = speed->get();
    speed->points = 100; // all subsequent stock writes are neutral, even if readback fails
    if (!validSpeedStock(raw)) { speed->resetPending = speed->owned; return false; }
    if (speed->resetPending && !ownsSpeed(speed, raw)) {
        // A subsequent observed engine value displaced the last exact held
        // readback. Never restore stale stock over that independent write.
        speed->owned = speed->resetPending = false;
        return true;
    }
    if (ownsSpeed(speed, raw) && raw != speed->stock) {
        speed->set(speed->stock);
        float restored = speed->get();
        if (!validSpeedStock(restored) || restored != speed->stock) {
            speed->resetPending = true;
            if (validSpeedStock(restored)) speed->readback = restored;
            return false;
        }
    }
    // A stock/foreign write that already displaced the exact owned value
    // is authoritative. Do not restore an old stock value over it.
    speed->owned = speed->resetPending = false;
    return true;
}
static SpeedOutcome changeSpeed(MahjongSpeed *speed, int32_t points, int32_t *actual, bool *hasActual) {
    *hasActual = false;
    if (points < 25 || points > 300) return SPEED_NOT_STARTED;
    if (points == 100) {
        bool neutral = neutralSpeed(speed);
        *hasActual = actualSpeed(speed, actual);
        return neutral && *hasActual && *actual == 100 ? SPEED_CONFIRMED : SPEED_UNCONFIRMED;
    }
    float raw = speed->get();
    float stock = ownsSpeed(speed, raw) ? speed->stock : raw;
    if (!validSpeedStock(stock) || stock == 0 || !validSpeedStock(scaleStock(stock, points)) || speed->resetPending)
        return SPEED_NOT_STARTED;
    if (speed->points == points && actualSpeed(speed, actual)) {
        *hasActual = true;
        return SPEED_CONFIRMED;
    }
    speed->points = points;
    gameSpeedSet(speed, stock);
    *hasActual = actualSpeed(speed, actual);
    return *hasActual && *actual == points ? SPEED_CONFIRMED : SPEED_UNCONFIRMED;
}
static bool parseSpeed(const MGTMailboxRequest *request, int32_t *points) {
    const char prefix[] = "speed:";
    size_t offset = sizeof(prefix)-1;
    if (request->length < offset + 2 || request->length > offset + 3 ||
        memcmp(request->source, prefix, offset)) return false;
    int32_t n = 0;
    for (size_t i = offset; i < request->length; ++i) {
        unsigned char c = request->source[i];
        if (c < '0' || c > '9') return false;
        n = 10 * n + c - '0';
    }
    if (n < 25 || n > 300) return false;
    *points = n;
    return true;
}
#endif
