#ifndef MGT_LOP_WIRE_H
#define MGT_LOP_WIRE_H
#include <math.h>
#include <string.h>
#include "LiesOfPEconomy.h"
#include "LiesOfPStats.h"

enum { LOP_READ = 1, LOP_APPLY, LOP_REFILL, LOP_ERGO };
enum { LOP_INVALID = -41, LOP_CHANGED = -42, LOP_UNCONFIRMED = -43, LOP_NOT_READY = -44, LOP_EVENT_UNAVAILABLE = -45 };
enum { LOP_REPAIR = 1u << 4, LOP_INVULNERABILITY = 1u << 5, LOP_EVENT_MASK = LOP_ALL_STATS, LOP_CAP_SPEED = 1u << 6, LOP_CAP_ERGO_GAIN = 1u << 8, LOP_ORDINARY_CONSUMABLES = 1u << 9, LOP_PULSE_CELLS = 1u << 10, LOP_CAP_DAMAGE = 1u << 12, LOP_CAP_DEFENSE = 1u << 13 };

typedef struct {
    uint32_t operation;
    uint32_t mask;
    float speed;
    int32_t value;
    uint64_t binding;
    int32_t boosts[6]; // old fields only support typed unavailable refusal
    float ergo_gain; // independently declared enemy-earned multiplier
    float damage, defense; // independent ordinary native settlement factors
    uint32_t reserved;
} LOPPacket;
_Static_assert(sizeof(LOPPacket) == 64, "LiesOfPWire word count");

static inline bool lop_decode(const void *bytes, size_t count, LOPPacket *out) {
    if (!bytes || count != sizeof(*out)) return false;
    memcpy(out, bytes, count);
    if(out->reserved || !isfinite(out->ergo_gain) || out->ergo_gain<1 || out->ergo_gain>10 ||
       roundf(out->ergo_gain*100)/100!=out->ergo_gain ||
       !isfinite(out->damage)||out->damage<.25f||out->damage>3||roundf(out->damage*100)/100!=out->damage ||
       !isfinite(out->defense)||out->defense<.25f||out->defense>3||roundf(out->defense*100)/100!=out->defense)return false;
    if (out->operation == LOP_APPLY) {
        for (int i = 0; i < 6; ++i) if (out->boosts[i] < 0 || out->boosts[i] > 100) return false;
        return !(out->mask & ~(LOP_EVENT_MASK | LOP_REPAIR | LOP_INVULNERABILITY | LOP_ORDINARY_CONSUMABLES | LOP_PULSE_CELLS)) && !out->value
            && isfinite(out->speed) && out->speed >= 0.25f && out->speed <= 3;
    }
    for (int i = 0; i < 6; ++i) if (out->boosts[i]) return false;
    if (out->mask || out->speed != 1 || out->ergo_gain!=1 || out->damage!=1 || out->defense!=1) return false;
    switch (out->operation) {
        case LOP_READ: return !out->binding && !out->value;
        case LOP_REFILL: return out->binding && !out->value;
        case LOP_ERGO: return out->binding && lop_ergo_valid(out->value);
        default: return false;
    }
}
#endif
