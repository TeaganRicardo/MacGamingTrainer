#ifndef MGT_MAHJONG_GUARD_SEMANTICS_H
#define MGT_MAHJONG_GUARD_SEMANTICS_H
#include <stdbool.h>
#include <stdint.h>
// No refill and no suppressing ordinary gains. Deliberate trainer edits
// bypass the matching feature; rejected/stale owners never change arguments.
static int32_t guardHealthValue(bool active, bool intentional, int32_t before, int32_t proposed) {
    return active && !intentional && before > 0 && proposed < before ? before : proposed;
}
static int32_t guardSoulDelta(bool active, bool intentional, int32_t delta) {
    return active && !intentional && delta < 0 ? 0 : delta;
}
// Map resource objects perform their own limit admission before their
// actual stock SetValue/ModifyValue. Respect a newly reduced cap but never
// consume below the current effective floor; do not resurrect dead health.
static int32_t guardMapValue(bool health,bool active,int32_t before,int32_t cap,int32_t proposed,bool delta) {
    if(!active||before<0||cap<0||(health&&before==0))return proposed;
    int32_t floor=before<cap?before:cap;
    int64_t target=delta?(int64_t)before+proposed:proposed;
    if(target>=floor)return proposed;
    return delta?floor-before:floor;
}
#endif
