#ifndef MGT_VS_SPEED_H
#define MGT_VS_SPEED_H
#include "MailboxProtocol.h"
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>

/* Composes the trainer's Game Speed coefficient (10%..500%) over Unity's
 * Time.timeScale while preserving native SpeedupManager and pause (0.0f). */
typedef struct {
    float (*get)(void);
    void (*set)(float);
    int32_t points;
    float stock;
    float readback;
    bool owned;
    bool resetPending;
} VSSpeed;

typedef enum {
    VS_SPEED_NOT_STARTED = 0,
    VS_SPEED_CONFIRMED = 1,
    VS_SPEED_UNCONFIRMED = 2
} VSSpeedOutcome;

enum {
    VS_SPEED_MIN_POINTS = 10,
    VS_SPEED_MAX_POINTS = 500
};

static inline bool vsValidSpeedStock(float value) {
    return isfinite(value) && value >= 0.0f;
}

static inline float vsScaleStock(float value, int32_t points) {
    return value * ((float)points / 100.0f);
}

static inline bool vsOwnsSpeed(const VSSpeed *speed, float raw) {
    return speed->owned && vsValidSpeedStock(raw) && raw == speed->readback;
}

static inline float vsGameSpeedGet(const VSSpeed *speed) {
    float raw = speed->get();
    return vsOwnsSpeed(speed, raw) ? speed->stock : raw;
}

static inline void vsGameSpeedSet(VSSpeed *speed, float stock) {
    float effective = vsScaleStock(stock, speed->points);
    if (speed->points == 100 || !vsValidSpeedStock(stock) || !vsValidSpeedStock(effective)) {
        speed->set(stock);
        speed->points = 100;
        float read = speed->get();
        if (speed->owned && (!vsValidSpeedStock(read) || read != stock)) {
            speed->resetPending = true;
            if (vsValidSpeedStock(read)) speed->readback = read;
            return;
        }
        speed->owned = false;
        speed->resetPending = false;
        return;
    }
    speed->stock = stock;
    speed->set(effective);
    speed->readback = speed->get();
    speed->owned = vsValidSpeedStock(speed->readback);
    speed->resetPending = false;
}

static inline void vsGameSpeedSetForLease(VSSpeed *speed, float stock, bool liveLease) {
    if (!liveLease) {
        speed->points = 100;
        if (vsValidSpeedStock(stock)) speed->stock = stock;
    }
    vsGameSpeedSet(speed, stock);
}

static inline bool vsActualSpeed(const VSSpeed *speed, int32_t *points) {
    float raw = speed->get();
    if (!vsValidSpeedStock(raw) || speed->resetPending) return false;
    if (speed->points == 100 && !speed->owned) {
        *points = 100;
        return true;
    }
    if (!vsOwnsSpeed(speed, raw) || speed->stock == 0.0f ||
        raw != vsScaleStock(speed->stock, speed->points)) {
        return false;
    }
    *points = speed->points;
    return true;
}

static inline bool vsNeutralSpeed(VSSpeed *speed) {
    float raw = speed->get();
    speed->points = 100;
    if (!vsValidSpeedStock(raw)) {
        speed->resetPending = speed->owned;
        return false;
    }
    if (speed->resetPending && !vsOwnsSpeed(speed, raw)) {
        speed->owned = false;
        speed->resetPending = false;
        return true;
    }
    if (vsOwnsSpeed(speed, raw) && raw != speed->stock) {
        speed->set(speed->stock);
        float restored = speed->get();
        if (!vsValidSpeedStock(restored) || restored != speed->stock) {
            speed->resetPending = true;
            if (vsValidSpeedStock(restored)) speed->readback = restored;
            return false;
        }
    }
    speed->owned = false;
    speed->resetPending = false;
    return true;
}

static inline VSSpeedOutcome vsChangeSpeed(VSSpeed *speed, int32_t points, int32_t *actual, bool *hasActual) {
    *hasActual = false;
    if (points < VS_SPEED_MIN_POINTS || points > VS_SPEED_MAX_POINTS) return VS_SPEED_NOT_STARTED;
    if (points == 100) {
        bool neutral = vsNeutralSpeed(speed);
        *hasActual = vsActualSpeed(speed, actual);
        return neutral && *hasActual && *actual == 100 ? VS_SPEED_CONFIRMED : VS_SPEED_UNCONFIRMED;
    }
    float raw = speed->get();
    float stock = vsOwnsSpeed(speed, raw) ? speed->stock : raw;
    if (!vsValidSpeedStock(stock) || stock == 0.0f ||
        !vsValidSpeedStock(vsScaleStock(stock, points)) || speed->resetPending) {
        return VS_SPEED_NOT_STARTED;
    }
    if (speed->points == points && vsActualSpeed(speed, actual)) {
        *hasActual = true;
        return VS_SPEED_CONFIRMED;
    }
    speed->points = points;
    vsGameSpeedSet(speed, stock);
    *hasActual = vsActualSpeed(speed, actual);
    return *hasActual && *actual == points ? VS_SPEED_CONFIRMED : VS_SPEED_UNCONFIRMED;
}

static inline bool vsParseSpeedPacket(const unsigned char *source, size_t length, int32_t *points) {
    const char prefix[] = "speed:";
    size_t offset = sizeof(prefix) - 1;
    if (length < offset + 2 || length > offset + 3 || memcmp(source, prefix, offset)) return false;
    int32_t value = 0;
    for (size_t i = offset; i < length; ++i) {
        unsigned char c = source[i];
        if (c < '0' || c > '9') return false;
        value = value * 10 + (c - '0');
    }
    if (value < VS_SPEED_MIN_POINTS || value > VS_SPEED_MAX_POINTS) return false;
    *points = value;
    return true;
}

#endif
