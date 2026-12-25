#ifndef MGT_DAVE_RUNTIME_H
#define MGT_DAVE_RUNTIME_H
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>

typedef uint32_t DaveFlags;
// Requests. The low bits carry a control, a metric or an action index.
#define DAVE_COUNTS UINT32_C(0x04000000)
#define DAVE_STOCK UINT32_C(0x08000000)
#define DAVE_RUN UINT32_C(0x10000000)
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
    DAVE_NO_CONSUME = 1u << 20, DAVE_PERFECT_SERVICE = 1u << 21, DAVE_DENSITY = 1u << 22,
    // Reported with the controls, but never owned: what the loaded save accepts now.
    DAVE_CROPS = 1u << 23, DAVE_BREEDING = 1u << 24, DAVE_STORAGE = 1u << 25
};
typedef enum { WATER_CROPS = 1, RIPEN_CROPS, BREED_FISH, RUN_COUNT } DaveRun;

// Each kind of item lives in its own part of the save. item_catalog.json
// assigns every item to one of these, in this order.
typedef enum {
    STORE_INGREDIENTS, STORE_INVENTORY, STORE_SEA_PEOPLE, STORE_JUNGLE_INGREDIENTS, STORE_JUNGLE_ITEMS, STORE_COUNT
} DaveStore;
typedef struct { uint32_t store; int32_t id, count; } DaveStock;
enum { DAVE_STOCK_LIMIT = 9999, DAVE_STOCK_CAPACITY = 4096 };

// Ordered exactly like DaveLive.fields. Missing metrics are distinct from zero.
typedef enum {
    AIR, CAPACITY, ROUNDS, MAGAZINE, DRONES, TRAPS, SWIM, DEPTH, HIT_GRACE,
    BREATH_TIME, SPEED, LOAD_LIMIT, GOLD, BEI, FLAME, FOLLOWERS, WASABI, STAMINA,
    LOOT_PRICE, CARGO_PRICE, RESEARCH, TRUST, SERVING, LIKES, CHARM, TIPS, OTHER_SALES, BATTERY,
    POWER, ITEMS, METRIC_COUNT
} DaveMetric;
_Static_assert(METRIC_COUNT <= 32, "metric availability mask overflow");
typedef enum { NONE, DIVING, RESTAURANT, BOAT } DaveRegion;

typedef struct {
    DaveRegion region;
    uint64_t actor, weapon, accessory;
    uint32_t profile, report, buffs;
    uintptr_t saveObject; // Local identity only; never put a managed address on the wire.
    bool saveUnloaded; // Confirmed by IsGameLoaded; missing evidence is not an unload.
    bool harpoonFight, speedBlocked, renewSpeed;
    float value[METRIC_COUNT];
    uint32_t metrics, readOnly;
    int32_t base_rounds, max_wasabi;
    uint32_t frozenFish, removedStops;
    DaveFlags supported, protected, blockedProtection;
    // Rules shared by the whole process, and one-shot work on the loaded save.
    DaveFlags sharable, shared, actions;
    float moneyRate, itemRate;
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
    // Gains, costs and breeding also run between scenes. These rules follow
    // the switches alone and stay on until they are turned off.
    void (*share)(DaveFlags mask, float moneyRate, float itemRate);
    // 0: done and read back. 1: refused before any change. -1: outcome unknown.
    int (*run)(DaveRun action, uint32_t *changed);
    int (*stock)(DaveStock wanted, int32_t *before, int32_t *after);
    // Every owned item in one pass. Returns a mask of the stores that were read.
    uint32_t (*counts)(DaveStock *out, unsigned capacity, unsigned *count);
    // An outstanding lock receipt only needs loaded-save identity, not metrics.
    DaveFrame (*readSave)(void);
} DaveRuntime;

int MGTDaveStart(const char *path, DaveRuntime api, char *diagnostic, size_t size);
void MGTDaveUpdate(void);
#endif
