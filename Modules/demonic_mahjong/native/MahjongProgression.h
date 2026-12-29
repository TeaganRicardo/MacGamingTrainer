#ifndef MGT_MAHJONG_PROGRESSION_H
#define MGT_MAHJONG_PROGRESSION_H
#include <errno.h>
#include <inttypes.h>
#include <stdlib.h>

static struct {
    Class *handle, *tokenType;
    Field *instance;
    const Method *updateToken;
} progression;
static bool bindProgression(const Image *game, const Image *core) {
    progression.handle = managed.class_from_name(game, "MaJiang", "AccountGameDataHandle");
    progression.tokenType = managed.class_from_name(game, "MaJiang.TokenStore", "TokenType");
    Class *empty = managed.class_from_name(core, "System", "Void");
    if (!progression.handle || !progression.tokenType || !empty ||
        !managed.class_is_enum(progression.tokenType) ||
        !exactType(managed.class_enum_basetype(progression.tokenType), api.integer)) return false;
    progression.instance = typedField(progression.handle, "_instance", progression.handle, true);
    progression.updateToken = signature(progression.handle, "UpdateToken", false, empty, 4,
        (Class *[]){progression.tokenType, api.integer, api.boolean, api.boolean});
    return progression.instance && progression.updateToken;
}

enum { PROFILE_REF_COUNT = 6 };
static struct {
    uintptr_t refs[PROFILE_REF_COUNT];
    int32_t slot;
    char token[33];
} profileBinding;
static void clearProfileBinding(void) {
    for (size_t i = 0; i < PROFILE_REF_COUNT; ++i)
        if (profileBinding.refs[i]) managed.gchandle_free(profileBinding.refs[i]);
    memset(&profileBinding, 0, sizeof(profileBinding));
}
static bool sameProfileBinding(MahjongLiveProfile p, Object *handle) {
    Object *refs[] = {p.manager, p.saver, p.gameSaver, p.account, p.currency, handle};
    if (!profileBinding.token[0] || profileBinding.slot != p.slot) return false;
    for (size_t i = 0; i < PROFILE_REF_COUNT; ++i)
        if (!refs[i] || !profileBinding.refs[i] || managed.gchandle_get_target(profileBinding.refs[i]) != refs[i])
            return false;
    return true;
}
static bool bindProfile(MahjongLiveProfile p, Object *handle) {
    if (sameProfileBinding(p, handle)) return true;
    clearProfileBinding();
    Object *refs[] = {p.manager, p.saver, p.gameSaver, p.account, p.currency, handle};
    for (size_t i = 0; i < PROFILE_REF_COUNT; ++i) {
        if (!refs[i] || !(profileBinding.refs[i] = managed.gchandle_new_weakref(refs[i], false))) {
            clearProfileBinding();
            return false;
        }
    }
    profileBinding.slot = p.slot;
    // Random opaque capability; never encode a managed address or account ID.
    uint64_t nonce[2];
    arc4random_buf(nonce, sizeof(nonce));
    snprintf(profileBinding.token, sizeof(profileBinding.token), "%016" PRIx64 "%016" PRIx64, nonce[0], nonce[1]);
    return true;
}
static Object *profileHandle(MahjongObservation o) {
    if (!o.hasCurrencies || !progression.instance || !progression.updateToken) return NULL;
    Object *handle;
    if (!staticObject(progression.handle, progression.instance, progression.handle, &handle) || !handle) return NULL;
    // The exact pinned UpdateToken body follows the same GameManager→Saver→
    // AccountGameData→CurrencyData fields. Do not invoke its lazy singleton getter.
    return handle;
}
static bool profileCurrent(MahjongLiveProfile p, Object *handle) {
    Object *account, *currency, *nowHandle;
    return sameSave(p.manager, p.saver, p.gameSaver, p.slot) &&
        objectField(p.saver, api.saverAccount, api.account, &account) && account == p.account &&
        objectField(account, api.accountCurrency, api.currency, &currency) && currency == p.currency &&
        staticObject(progression.handle, progression.instance, progression.handle, &nowHandle) && nowHandle == handle &&
        sameProfileBinding(p, handle);
}
static const char *observeProfileBinding(MahjongObservation o, MahjongLiveProfile p) {
    if (o.saveObservation == OWNER_ABSENT || o.managerObservation == OWNER_ABSENT) {
        clearProfileBinding();
        return NULL;
    }
    Object *handle = profileHandle(o);
    if (!handle || !bindProfile(p, handle) || !profileCurrent(p, handle)) return NULL;
    return profileBinding.token;
}
typedef struct {
    char owner[33];
    const char *id;
    int field;
    int32_t type, requested;
} CurrencyRequest;
static bool parseCurrency(const MGTMailboxRequest *request, CurrencyRequest *out) {
    const unsigned char prefix[] = "currency:";
    if (request->length < sizeof(prefix)-1+32+1+5+1+1 || request->length >= 96 ||
        memcmp(request->source, prefix, sizeof(prefix)-1)) return false;
    char text[96]; memcpy(text, request->source, request->length); text[request->length] = 0;
    if (strlen(text) != request->length) return false;
    char *owner = text + sizeof(prefix)-1, *id = owner + 33;
    if (owner[32] != ':') return false;
    for (int i = 0; i < 32; ++i)
        if (!((owner[i] >= '0' && owner[i] <= '9') || (owner[i] >= 'a' && owner[i] <= 'f'))) return false;
    memcpy(out->owner, owner, 32); out->owner[32] = 0;
    char *amount = strchr(id, ':');
    if (!amount) return false;
    *amount++ = 0;
    if (!strcmp(id, "merit")) { out->id = "merit"; out->field = 3; out->type = 3; }
    else if (!strcmp(id, "essence")) { out->id = "essence"; out->field = 4; out->type = 4; }
    else return false;
    if (!*amount) return false;
    for (char *p = amount; *p; ++p) if (*p < '0' || *p > '9') return false;
    errno = 0; char *end;
    long long n = strtoll(amount, &end, 10);
    if (errno || *end || n < 0 || n > INT32_MAX) return false;
    out->requested = (int32_t)n;
    return true;
}
typedef enum { CURRENCY_NOT_STARTED, CURRENCY_CONFIRMED, CURRENCY_UNCONFIRMED } CurrencyOutcome;
static CurrencyOutcome executeCurrency(CurrencyRequest request, int32_t *actual, bool *hasActual) {
    MahjongObservation before = {0}; MahjongLiveProfile p = {0};
    if (!profileBinding.token[0] || strcmp(profileBinding.token, request.owner) ||
        !observeMahjong(&before, &p) || !before.hasCurrencies) return CURRENCY_NOT_STARTED;
    Object *handle = profileHandle(before);
    if (!handle || !profileCurrent(p, handle)) return CURRENCY_NOT_STARTED;
    int32_t current = before.currencies[request.field];
    if (current < 0) return CURRENCY_NOT_STARTED;
    int64_t delta64 = (int64_t)request.requested - current;
    if (delta64 < INT32_MIN || delta64 > INT32_MAX) return CURRENCY_NOT_STARTED;
    if (delta64 == 0) { *actual = current; *hasActual = true; return CURRENCY_CONFIRMED; }
    int32_t delta = (int32_t)delta64;
    uint8_t accumulate = 0, saveNow = 0;
    Object *ignored = NULL;
    // Exact local balance branch only. The installed body proves false,false
    // skips accumulation counters and explicit save/cloud delegate dispatch.
    bool invoked = callChecked(progression.updateToken, handle,
        (void *[]){&request.type, &delta, &accumulate, &saveNow}, &ignored);
    MahjongObservation after = {0}; MahjongLiveProfile next = {0};
    *hasActual = observeMahjong(&after, &next) && after.hasCurrencies && profileCurrent(next, handle);
    if (*hasActual) *actual = after.currencies[request.field];
    return invoked && *hasActual && *actual == request.requested ? CURRENCY_CONFIRMED : CURRENCY_UNCONFIRMED;
}
#endif
