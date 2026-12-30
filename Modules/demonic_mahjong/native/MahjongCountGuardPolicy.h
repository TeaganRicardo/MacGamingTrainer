#ifndef MGT_MAHJONG_COUNT_GUARD_POLICY_H
#define MGT_MAHJONG_COUNT_GUARD_POLICY_H
#include <stdbool.h>
#include <stdint.h>
#include <limits.h>

static int32_t drawGuardDelta(bool currentOwner,bool explicitEdit,int32_t current,int32_t delta) {
    return currentOwner&&!explicitEdit&&current>0&&delta<0?0:delta;
}
static bool consumedOneHuSlot(int32_t totalBefore,int32_t cursorBefore,int32_t totalAfter,int32_t cursorAfter) {
    return cursorBefore>=0&&totalBefore>cursorBefore&&totalBefore<INT32_MAX&&
        totalAfter==totalBefore&&cursorAfter==cursorBefore+1;
}
typedef enum { HU_NO_CONSUMPTION, HU_CONSUMED_ONE, HU_CONSUMPTION_UNCONFIRMED } HuConsumption;
static HuConsumption observedHuConsumption(bool typedTween,int32_t totalBefore,int32_t cursorBefore,
                                         int32_t totalAfter,int32_t cursorAfter) {
    if(!typedTween&&totalAfter==totalBefore&&cursorAfter==cursorBefore)return HU_NO_CONSUMPTION;
    if(typedTween&&consumedOneHuSlot(totalBefore,cursorBefore,totalAfter,cursorAfter))return HU_CONSUMED_ONE;
    return HU_CONSUMPTION_UNCONFIRMED;
}
static bool huSlotAppended(int32_t totalBefore,int32_t cursorAfter,int32_t totalAfter,int32_t finalCursor) {
    return totalBefore<INT32_MAX&&totalAfter==totalBefore+1&&finalCursor==cursorAfter;
}
#endif
