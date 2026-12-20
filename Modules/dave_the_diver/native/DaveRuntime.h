#ifndef MGT_DAVE_RUNTIME_H
#define MGT_DAVE_RUNTIME_H
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>

typedef uint32_t DaveFlags;
#define DAVE_PLAN UINT32_C(0x20000000)
#define DAVE_LOCK UINT32_C(0x40000000)
#define DAVE_EDIT UINT32_C(0x80000000)
enum {
    DAVE_OXYGEN = 1, DAVE_AMMO = 2, DAVE_SPEED = 4, DAVE_DRONES = 8,
    DAVE_RESET = 16, DAVE_DAMAGE = 32, DAVE_TRAPS = 64, DAVE_WEIGHT = 128,
    DAVE_STEALTH = 256, DAVE_CATCH = 512, DAVE_WASABI = 1024,
    DAVE_STAMINA = 2048, DAVE_PATIENCE = 4096, DAVE_BATTERY = 8192,
    DAVE_POWER = 1u << 14, DAVE_HARPOON = 1u << 15, DAVE_FREEZE = 1u << 16, DAVE_ITEMS = 1u << 17,
    DAVE_MONEY_MULT = 1u << 18, DAVE_ITEM_MULT = 1u << 19,
    DAVE_NO_CONSUME = 1u << 20, DAVE_PERFECT_SERVICE = 1u << 21
};

// Ordered exactly like DaveLive.fields. Missing metrics are distinct from zero.
typedef enum {
    AIR, CAPACITY, ROUNDS, MAGAZINE, DRONES, TRAPS, SWIM, DEPTH, HIT_GRACE,
    BREATH_TIME, SPEED, LOAD_LIMIT, GOLD, BEI, FLAME, FOLLOWERS, WASABI, STAMINA,
    LOOT_PRICE, CARGO_PRICE, RESEARCH, TRUST, SERVING, LIKES, CHARM, TIPS, OTHER_SALES, BATTERY,
    POWER, ITEMS, MONEY_MULT, ITEM_MULT, METRIC_COUNT
} DaveMetric;
_Static_assert(METRIC_COUNT <= 32, "metric availability mask overflow");
typedef enum { NONE, DIVING, RESTAURANT, BOAT } DaveRegion;

typedef struct {
    DaveRegion region;
    uint64_t actor, weapon, accessory;
    uint32_t profile, report, buffs;
    bool harpoonFight, speedBlocked, renewSpeed;
    float value[METRIC_COUNT];
    uint32_t metrics, readOnly;
    int32_t base_rounds, max_wasabi;
    uint32_t frozenFish, removedStops;
    DaveFlags supported, protected, blockedProtection;
} DaveFrame;

static inline void daveRecord(DaveFrame *frame, DaveMetric key, float value) {
    frame->value[key] = value;
    frame->metrics |= 1u << key;
}

typedef struct {
    // Zero requests all controls. Maintenance only needs the active locks.
    DaveFrame (*read)(DaveFlags locks);
    bool (*protect)(uint64_t actor, DaveFlags bit, bool enabled);
    bool (*edit)(DaveFrame expected, DaveMetric key, float value);
    bool (*scale)(float rate);
    // Stateful effects are owned by the current actor only.
    bool (*effects)(DaveFrame expected, DaveFlags mask);
    void (*resetEconomy)(void);
} DaveRuntime;

int MGTDaveStart(const char *path, DaveRuntime api, char *diagnostic, size_t size);
void MGTDaveUpdate(void);
#endif
