#ifndef MGT_MAHJONG_EVENT_CHOICE_POLICY_H
#define MGT_MAHJONG_EVENT_CHOICE_POLICY_H
#include <stdbool.h>
#include <stdint.h>
#include <limits.h>

// Native picker selects the first cumulative positive eligible weight
// strictly greater than Random.Next(total). Preserve stock RNG consumption.
static bool eventThreshold(int32_t prefix,int32_t weight,int32_t total,int32_t *out){
    if(prefix<0||weight<=0||total<=0||prefix>=total||weight>total-prefix)return false;
    *out=prefix;return true;
}
static bool eventConsumption(int32_t beforeCount,int32_t afterCount,int32_t beforeVersion,int32_t afterVersion,bool targetPresent,bool selected){
    return beforeCount>0&&afterCount==beforeCount-1&&beforeVersion!=afterVersion&&!targetPresent&&selected;
}
#endif
