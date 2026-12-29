#ifndef MGT_MAHJONG_MATCH_MUTATIONS_H
#define MGT_MAHJONG_MATCH_MUTATIONS_H
#include "MahjongMatch.h"
#include <errno.h>

typedef struct {
    char owner[33];
    int32_t requested;
} MatchDrawRequest;
typedef enum { MATCH_NOT_STARTED, MATCH_CONFIRMED, MATCH_UNCONFIRMED } MatchOutcome;
static bool parseMatchDrawsLeft(const MGTMailboxRequest *request, MatchDrawRequest *out) {
    const unsigned char prefix[] = "match_draws_left:";
    size_t offset = sizeof(prefix)-1;
    if (request->length < offset + 34 || request->length >= offset + 45 ||
        memcmp(request->source, prefix, offset)) return false;
    char text[64];
    memcpy(text, request->source, request->length);
    text[request->length] = 0;
    if (strlen(text) != request->length) return false;
    char *owner = text + offset, *amount = owner + 33;
    if (owner[32] != ':') return false;
    for (size_t i = 0; i < 32; ++i)
        if (!((owner[i] >= '0' && owner[i] <= '9') || (owner[i] >= 'a' && owner[i] <= 'f'))) return false;
    memcpy(out->owner, owner, 32);
    out->owner[32] = 0;
    for (char *p = amount; *p; ++p)
        if (*p < '0' || *p > '9') return false;
    errno = 0;
    char *end;
    long long target = strtoll(amount, &end, 10);
    if (errno || *end || target < 0 || target > INT32_MAX) return false;
    out->requested = (int32_t)target;
    return true;
}

static MatchOutcome executeMatchDrawsLeft(MatchDrawRequest request, int32_t *actual, bool *hasActual) {
    MahjongMatchObservation before;
    MatchDrawOwner owner;
    *hasActual = false;
    if (!matchAPI.addDraws || strcmp(drawBinding.token, request.owner) ||
        !observeMatchOwner(&before, &owner) || !sameDrawBinding(owner) ||
        !before.drawsLeft.present || before.drawsLeft.value < 0 || !before.drawsTotal.present)
        return MATCH_NOT_STARTED;
    int32_t delta = request.requested - before.drawsLeft.value;
    if (!delta) {
        *actual = before.drawsLeft.value;
        *hasActual = true;
        return MATCH_CONFIRMED;
    }
    // Exact installed game method adds the delta to the live remaining
    // counter, refreshes the text, and dispatches the existing change event.
    // It does not edit the distinct total-count field.
    uint8_t needEffect = 0;
    Object *ignored;
    bool invoked = callChecked(matchAPI.addDraws, owner.refs[4],
        (void *[]){&delta, &needEffect}, &ignored);
    MahjongMatchObservation after;
    MatchDrawOwner next;
    *hasActual = observeMatchOwner(&after, &next) && sameDrawBinding(next) && after.drawsLeft.present;
    if (*hasActual) *actual = after.drawsLeft.value;
    return invoked && *hasActual && *actual == request.requested &&
        after.drawsTotal.present && after.drawsTotal.value == before.drawsTotal.value ?
        MATCH_CONFIRMED : MATCH_UNCONFIRMED;
}
#endif
