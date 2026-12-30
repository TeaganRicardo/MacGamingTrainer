#ifndef MGT_MAHJONG_PATTERN_UNLOCK_H
#define MGT_MAHJONG_PATTERN_UNLOCK_H
#include "MahjongProgression.h"

enum { PATTERN_LIMIT = 512, PATTERN_PACKET_LIMIT = 8192 };
static struct {
    Class *staticData, *catalog, *payload, *foundList;
    Field *globalStaticData, *found;
    const Method *getCatalog, *count, *item, *id, *contains, *add, *unlockAll;
    bool ready;
} patternAPI;

static bool bindPatternUnlock(const Image *game, const Image *core) {
    memset(&patternAPI, 0, sizeof(patternAPI));
    Class *empty = managed.class_from_name(core, "System", "Void");
    patternAPI.staticData = managed.class_from_name(game, "MaJiang", "GlobalStaticDataManager");
    patternAPI.catalog = managed.class_from_name(game, "MaJiang.DataConstruct.MaJiang", "FanZhongPayloadList");
    patternAPI.payload = managed.class_from_name(game, "MaJiang.DataConstruct.MaJiang", "FanZhongPayload");
    if (!empty || !patternAPI.staticData || !patternAPI.catalog || !patternAPI.payload) return false;
    patternAPI.globalStaticData = typedField(api.global, "staticDataMgr", patternAPI.staticData, false);
    patternAPI.getCatalog = getter(patternAPI.staticData, "get_FanZhongPayloadList", false, patternAPI.catalog);
    patternAPI.count = getter(patternAPI.catalog, "get_Count", false, api.integer);
    patternAPI.item = signature(patternAPI.catalog, "get_Item", false, patternAPI.payload, 1, (Class *[]){api.integer});
    patternAPI.id = getter(patternAPI.payload, "get_ID", false, api.integer);
    Field *found = managed.class_get_field_from_name(api.saver, "_playFanNewFound");
    patternAPI.foundList = found ? managed.class_from_type(managed.field_get_type(found)) : NULL;
    if (!patternAPI.foundList || managed.class_is_valuetype(patternAPI.foundList)) return false;
    patternAPI.found = typedField(api.saver, "_playFanNewFound", patternAPI.foundList, false);
    patternAPI.contains = signature(patternAPI.foundList, "Contains", false, api.boolean, 1, (Class *[]){api.integer});
    patternAPI.add = signature(api.saver, "PlayFanNewFoundAdd", false, empty, 1, (Class *[]){api.integer});
    patternAPI.unlockAll = signature(api.saver, "UnlockAllFan", false, empty, 1, (Class *[]){patternAPI.catalog});
    return patternAPI.ready = patternAPI.globalStaticData && patternAPI.getCatalog && patternAPI.count &&
        patternAPI.item && patternAPI.id && patternAPI.found && patternAPI.contains && patternAPI.add && patternAPI.unlockAll;
}

typedef struct {
    int32_t count, ids[PATTERN_LIMIT];
    bool unlocked[PATTERN_LIMIT];
    Object *global, *data, *catalog, *found;
} PatternCatalog;

static int patternIndex(const int32_t *ids, int32_t count, int32_t id) {
    for (int32_t i = 0; i < count; ++i) if (ids[i] == id) return i;
    return -1;
}
static bool patternCurrent(MahjongLiveProfile p, Object *handle, PatternCatalog c) {
    Object *global, *data, *catalog, *found;
    return profileCurrent(p, handle) &&
        staticObject(api.global, api.globalInstance, api.global, &global) && global == c.global &&
        objectField(global, patternAPI.globalStaticData, patternAPI.staticData, &data) && data == c.data &&
        callChecked(patternAPI.getCatalog, data, NULL, &catalog) && catalog == c.catalog &&
        objectField(p.saver, patternAPI.found, patternAPI.foundList, &found) && found == c.found;
}
static bool readPatternCatalog(MahjongObservation o, MahjongLiveProfile p, Object *handle, PatternCatalog *out) {
    if (!patternAPI.ready || !handle || o.globalObservation != OWNER_PRESENT || !profileCurrent(p, handle))
        return false;
    int32_t globalID;
    if (!staticObject(api.global, api.globalInstance, api.global, &out->global) ||
        unityIdentity(out->global, api.global, &globalID) != OWNER_PRESENT || globalID != o.globalInstance ||
        !objectField(out->global, patternAPI.globalStaticData, patternAPI.staticData, &out->data) || !out->data ||
        !callChecked(patternAPI.getCatalog, out->data, NULL, &out->catalog) || !isObject(out->catalog, patternAPI.catalog) ||
        !objectField(p.saver, patternAPI.found, patternAPI.foundList, &out->found) || !out->found ||
        !readInt(patternAPI.count, out->catalog, &out->count) || out->count <= 0 || out->count > PATTERN_LIMIT) return false;
    for (int32_t i = 0; i < out->count; ++i) {
        Object *payload, *box;
        int32_t index = i, id;
        if (!callChecked(patternAPI.item, out->catalog, (void *[]){&index}, &payload) ||
            !isObject(payload, patternAPI.payload) || !readInt(patternAPI.id, payload, &id) ||
            id <= 0 || patternIndex(out->ids, i, id) >= 0 ||
            !callChecked(patternAPI.contains, out->found, (void *[]){&id}, &box)) return false;
        void *raw = isObject(box, api.boolean) ? managed.object_unbox(box) : NULL;
        if (!raw) return false;
        out->ids[i] = id;
        out->unlocked[i] = *(uint8_t *)raw != 0;
    }
    return patternCurrent(p, handle, *out);
}

static int formatPatternStatus(MahjongObservation o, MahjongLiveProfile p, char *out, size_t capacity) {
    PatternCatalog c = {0};
    Object *handle = profileHandle(o);
    if (!readPatternCatalog(o, p, handle, &c)) return snprintf(out, capacity, "null");
    size_t used = 0;
#define APPEND(...) do { \
    int n = snprintf(out + used, capacity - used, __VA_ARGS__); \
    if (n < 0 || (size_t)n >= capacity - used) return -1; \
    used += (size_t)n; \
} while (0)
    APPEND("{\"catalog\":[");
    for (int32_t i = 0; i < c.count; ++i) APPEND("%s%d", i ? "," : "", c.ids[i]);
    APPEND("],\"unlocked\":[");
    bool first = true;
    for (int32_t i = 0; i < c.count; ++i) if (c.unlocked[i]) {
        APPEND("%s%d", first ? "" : ",", c.ids[i]); first = false;
    }
    APPEND("]}");
#undef APPEND
    return (int)used;
}

typedef struct {
    char owner[33];
    int32_t requested, count, ids[PATTERN_LIMIT];
} PatternRequest;

static bool patternNumber(const char **text, int32_t *value) {
    const char *p = *text;
    if (*p < '0' || *p > '9' || (*p == '0' && p[1] >= '0' && p[1] <= '9')) return false;
    int64_t n = 0;
    do {
        n = n * 10 + (*p++ - '0');
        if (n > INT32_MAX) return false;
    } while (*p >= '0' && *p <= '9');
    *text = p; *value = (int32_t)n;
    return true;
}
static bool parseProfileCatalogRequest(const MGTMailboxRequest *request, const char *prefix, PatternRequest *out) {
    size_t prefixLength = strlen(prefix);
    size_t length = request->length;
    if (length < prefixLength+32+4 || length >= PATTERN_PACKET_LIMIT ||
        memcmp(request->source, prefix, prefixLength)) return false;
    char text[PATTERN_PACKET_LIMIT];
    memcpy(text, request->source, length); text[length] = 0;
    if (strlen(text) != length) return false;
    const char *p = text + prefixLength;
    for (int i = 0; i < 32; ++i)
        if (!((p[i] >= '0' && p[i] <= '9') || (p[i] >= 'a' && p[i] <= 'f'))) return false;
    if (p[32] != ':') return false;
    memcpy(out->owner, p, 32); out->owner[32] = 0; p += 33;
    if (!patternNumber(&p, &out->requested) || *p++ != ':') return false;
    out->count = 0;
    do {
        int32_t id;
        if (out->count == PATTERN_LIMIT || !patternNumber(&p, &id) || id <= 0 ||
            patternIndex(out->ids, out->count, id) >= 0) return false;
        out->ids[out->count++] = id;
        if (!*p) break;
        if (*p++ != ',') return false;
    } while (true);
    return out->requested == 0 || patternIndex(out->ids, out->count, out->requested) >= 0;
}
static bool parsePatternUnlock(const MGTMailboxRequest *request, PatternRequest *out) {
    return parseProfileCatalogRequest(request, "pattern:", out);
}
static bool patternMatches(PatternRequest request, PatternCatalog c) {
    return c.count == request.count && !memcmp(c.ids, request.ids, (size_t)c.count * sizeof(int32_t));
}
static bool patternsConfirmed(PatternRequest request, PatternCatalog c) {
    if (!patternMatches(request, c)) return false;
    for (int32_t i = 0; i < c.count; ++i)
        if ((!request.requested || c.ids[i] == request.requested) && !c.unlocked[i]) return false;
    return true;
}
static CurrencyOutcome executePatternUnlock(PatternRequest request, int32_t *actual, bool *hasActual) {
    MahjongObservation o = {0}; MahjongLiveProfile p = {0}; PatternCatalog c = {0};
    if (!profileBinding.token[0] || strcmp(profileBinding.token, request.owner) ||
        !observeMahjong(&o, &p)) return CURRENCY_NOT_STARTED;
    Object *handle = profileHandle(o);
    if (!readPatternCatalog(o, p, handle, &c) || !patternMatches(request, c)) return CURRENCY_NOT_STARTED;
    if (patternsConfirmed(request, c)) { *actual = request.requested; *hasActual = true; return CURRENCY_CONFIRMED; }
    if (!patternCurrent(p, handle, c)) return CURRENCY_NOT_STARTED;
    Object *ignored = NULL;
    bool invoked = request.requested
        ? callChecked(patternAPI.add, p.saver, (void *[]){&request.requested}, &ignored)
        : callChecked(patternAPI.unlockAll, p.saver, (void *[]){c.catalog}, &ignored);
    MahjongObservation after = {0}; MahjongLiveProfile next = {0}; PatternCatalog updated = {0};
    *hasActual = observeMahjong(&after, &next) && readPatternCatalog(after, next, handle, &updated) &&
        patternsConfirmed(request, updated);
    if (*hasActual) *actual = request.requested;
    return invoked && *hasActual ? CURRENCY_CONFIRMED : CURRENCY_UNCONFIRMED;
}
#endif
