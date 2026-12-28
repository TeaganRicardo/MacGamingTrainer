#ifndef MGT_LOP_ECONOMY_H
#define MGT_LOP_ECONOMY_H

#include "LiesOfPOwnerFence.h"
#include "Unreal/UnrealImage.h"
#include "SupportedSymbols.h"

enum { LOP_MAX_ERGO = 999999999 };
typedef struct {
    int32_t (*balance)(void *);
    void (*acquire)(void *, int32_t);
    bool (*spend)(void *, int32_t);
} LOPEconomyAPI;

static inline bool lop_economy_bind(MGTUnrealImage image, LOPEconomyAPI *api) {
    if (!image || !api) return false;
    *api = (LOPEconomyAPI){
        .balance = (__typeof__(api->balance))mgt_unreal_address(image, LOP_GET_ERGO),
        .acquire = (__typeof__(api->acquire))mgt_unreal_address(image, LOP_ADD_ERGO),
        .spend = (__typeof__(api->spend))mgt_unreal_address(image, LOP_SPEND_ERGO)
    };
    return api->balance && api->acquire && api->spend;
}

// The game's currency mutators also notify the HUD. These take a positive
// delta, while the workbench always submits an absolute target.
static inline bool lop_ergo_valid(int32_t value) { return value >= 0 && value <= LOP_MAX_ERGO; }

static inline bool lop_set_ergo_checked(const LOPEconomyAPI *api, void *data, int32_t desired,
                                         LOPOwnerFence fence, bool *attempted) {
    *attempted = false;
    if (!data || !lop_ergo_valid(desired) || !lop_owner_current(fence)) return false;
    int32_t current = api->balance(data);
    if (!lop_ergo_valid(current) || !lop_owner_current(fence)) return false;
    *attempted = desired != current;
    if (desired > current) api->acquire(data, desired - current);
    if (desired < current && !api->spend(data, current - desired)) return false;
    return lop_owner_current(fence);
}
#endif
