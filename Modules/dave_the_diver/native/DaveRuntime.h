#ifndef MGT_DAVE_RUNTIME_H
#define MGT_DAVE_RUNTIME_H
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>

enum {
    DAVE_OXYGEN = 1, DAVE_AMMO = 2, DAVE_SPEED = 4, DAVE_DRONES = 8,
    DAVE_RESET = 16, DAVE_DAMAGE = 32, DAVE_TRAPS = 64, DAVE_WEIGHT = 128,
    DAVE_STEALTH = 256, DAVE_CATCH = 512, DAVE_WASABI = 1024,
    DAVE_STAMINA = 2048, DAVE_PATIENCE = 4096, DAVE_BATTERY = 8192, DAVE_EDIT = 0x8000
};

// Ordered exactly like DaveLive.fields. Missing metrics are distinct from zero.
typedef enum {
    AIR, CAPACITY, ROUNDS, MAGAZINE, DRONES, TRAPS, SWIM, DEPTH, HIT_GRACE,
    BREATH_TIME, SPEED, LOAD_LIMIT, GOLD, BEI, FLAME, FOLLOWERS, WASABI, STAMINA,
    LOOT_PRICE, CARGO_PRICE, RESEARCH, TRUST, SERVING, LIKES, CHARM, TIPS, OTHER_SALES, BATTERY, METRIC_COUNT
} DaveMetric;
_Static_assert(METRIC_COUNT <= 32, "metric availability mask overflow");
typedef enum { NONE, DIVING, RESTAURANT, BOAT } DaveRegion;

typedef struct {
    DaveRegion region;
    uint64_t actor, weapon, accessory;
    uint32_t profile, report;
    float value[METRIC_COUNT];
    uint32_t metrics;
    int32_t base_rounds, max_wasabi;
    uint16_t supported, protected;
} DaveFrame;

static inline void daveRecord(DaveFrame *frame, DaveMetric key, float value) {
    frame->value[key] = value;
    frame->metrics |= 1u << key;
}

typedef struct {
    // Zero requests all controls. Maintenance only needs the active locks.
    DaveFrame (*read)(uint16_t locks);
    bool (*protect)(uint64_t actor, uint16_t bit, bool enabled);
    bool (*edit)(DaveFrame expected, DaveMetric key, float value);
    bool (*scale)(float rate);
    // Stateful effects are owned by the current actor only.
    bool (*effects)(DaveFrame expected, uint16_t mask);
} DaveRuntime;

int MGTDaveStart(const char *path, DaveRuntime api, char *diagnostic, size_t size);
void MGTDaveUpdate(void);
#endif
