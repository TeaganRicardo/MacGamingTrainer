#define _DEFAULT_SOURCE 1
#include <assert.h>
#include <stddef.h>
#include <stdio.h>
#include "MailboxProtocol.h"
#include "MahjongManaged.h"
#include "MahjongProgression.h"
#include "MahjongPatternUnlock.h"

static Object *targets[64];
static uintptr_t nextHandle = 1;
static uintptr_t weakRef(Object *object, bool trackResurrection) {
    assert(!trackResurrection && object && nextHandle < sizeof(targets)/sizeof(*targets));
    uintptr_t h = nextHandle++;
    targets[h] = object;
    return h;
}
static Object *getTarget(uintptr_t h) { return targets[h]; }
static void freeHandle(uintptr_t h) { assert(h < nextHandle); targets[h] = NULL; }
static bool parse(const char *text, CurrencyRequest *request) {
    MGTMailboxRequest packet = {1, (const unsigned char *)text, strlen(text)};
    return parseCurrency(&packet, request);
}
static bool parsePattern(const char *text, PatternRequest *request) {
    MGTMailboxRequest packet = {1, (const unsigned char *)text, strlen(text)};
    return parsePatternUnlock(&packet, request);
}
int main(void) {
    managed.gchandle_new_weakref = weakRef;
    managed.gchandle_get_target = getTarget;
    managed.gchandle_free = freeHandle;
    // Signal a regression if stale-command preflight invokes any runtime API.
    int objects[7] = {0};
    MahjongLiveProfile owner = {(Object *)&objects[0], (Object *)&objects[1],
        (Object *)&objects[2], (Object *)&objects[3], (Object *)&objects[4], 0};
    Object *handle = (Object *)&objects[5];
    assert(bindProfile(owner, handle));
    char original[33]; strcpy(original, profileBinding.token);
    assert(strlen(original) == 32 && bindProfile(owner, handle) && !strcmp(original, profileBinding.token));
    // Same address but expired weak ref is not the same live managed object.
    targets[profileBinding.refs[3]] = NULL;
    assert(!sameProfileBinding(owner, handle));
    assert(bindProfile(owner, handle) && strcmp(original, profileBinding.token));
    char beforeSlot[33]; strcpy(beforeSlot, profileBinding.token);
    owner.slot = 2;
    assert(bindProfile(owner, handle) && strcmp(beforeSlot, profileBinding.token));
    char beforeAccount[33]; strcpy(beforeAccount, profileBinding.token);
    owner.account = (Object *)&objects[6];
    assert(bindProfile(owner, handle) && strcmp(beforeAccount, profileBinding.token));
    CurrencyRequest request;
    char text[128];
    snprintf(text, sizeof(text), "currency:%s:merit:2147483647", profileBinding.token);
    assert(parse(text, &request) && request.field == 3 && request.type == 3 && request.requested == INT32_MAX);
    snprintf(text, sizeof(text), "currency:%s:essence:0", profileBinding.token);
    assert(parse(text, &request) && request.field == 4 && request.type == 4 && request.requested == 0);
    snprintf(text, sizeof(text), "currency:%s:cash:1", profileBinding.token); assert(!parse(text, &request));
    snprintf(text, sizeof(text), "currency:%s:merit:-1", profileBinding.token); assert(!parse(text, &request));
    snprintf(text, sizeof(text), "currency:%s:merit:2147483648", profileBinding.token); assert(!parse(text, &request));
    snprintf(text, sizeof(text), "currency:%s:merit:12junk", profileBinding.token); assert(!parse(text, &request));
    snprintf(text, sizeof(text), "currency:%s:merit:1", original);
    assert(parse(text, &request));
    int32_t actual = -1; bool hasActual = false;
    assert(executeCurrency(request, &actual, &hasActual) == CURRENCY_NOT_STARTED && !hasActual);
    PatternRequest pattern;
    snprintf(text, sizeof(text), "pattern:%s:0:1,2,140", profileBinding.token);
    assert(parsePattern(text, &pattern) && pattern.requested == 0 && pattern.count == 3);
    PatternCatalog c = {.count=3,.ids={1,2,140},.unlocked={true,true,false}};
    assert(patternMatches(pattern,c) && !patternsConfirmed(pattern,c));
    c.unlocked[2]=true;
    assert(patternsConfirmed(pattern,c));
    c.ids[2]=139;
    assert(!patternMatches(pattern,c) && !patternsConfirmed(pattern,c));
    snprintf(text, sizeof(text), "pattern:%s:2:1,2,140", profileBinding.token);
    assert(parsePattern(text, &pattern));
    c.ids[2]=140; c.unlocked[2]=false;
    assert(patternsConfirmed(pattern,c));
    snprintf(text, sizeof(text), "pattern:%s:3:1,2,140", profileBinding.token);
    assert(!parsePattern(text, &pattern));
    snprintf(text, sizeof(text), "pattern:%s:0:1,1", profileBinding.token);
    assert(!parsePattern(text, &pattern));
    snprintf(text, sizeof(text), "pattern:%s:0:1,02", profileBinding.token);
    assert(!parsePattern(text, &pattern));
    snprintf(text, sizeof(text), "pattern:%s:0:1,2147483648", profileBinding.token);
    assert(!parsePattern(text, &pattern));
    snprintf(text, sizeof(text), "pattern:%s:0:1,", profileBinding.token);
    assert(!parsePattern(text, &pattern));
    snprintf(text, sizeof(text), "pattern:%s:0:1,2", original);
    assert(parsePattern(text, &pattern));
    assert(executePatternUnlock(pattern, &actual, &hasActual) == CURRENCY_NOT_STARTED && !hasActual);
    clearProfileBinding();
    assert(!profileBinding.token[0]);
    puts("mahjong_profile_binding_ok");
}
