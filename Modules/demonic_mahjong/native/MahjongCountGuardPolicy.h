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
static bool huSlotAppended(int32_t totalBefore,int32_t cursorAfter,int32_t totalAfter,int32_t finalCursor) {
    return totalBefore<INT32_MAX&&totalAfter==totalBefore+1&&finalCursor==cursorAfter;
}
#endif
