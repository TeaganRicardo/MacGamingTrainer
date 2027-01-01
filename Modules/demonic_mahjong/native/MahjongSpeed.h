#ifndef MGT_MAHJONG_SPEED_H
#define MGT_MAHJONG_SPEED_H
#include "MailboxProtocol.h"
#include "UnityTimeScale.h"

enum { MAHJONG_SPEED_MIN_POINTS = 25, MAHJONG_SPEED_MAX_POINTS = 300 };

static bool parseSpeed(const MGTMailboxRequest *request, int32_t *points) {
    const char prefix[] = "speed:";
    size_t offset = sizeof(prefix)-1;
    if (request->length < offset + 2 || request->length > offset + 3 ||
        memcmp(request->source, prefix, offset)) return false;
    int32_t n = 0;
    for (size_t i = offset; i < request->length; ++i) {
        unsigned char c = request->source[i];
        if (c < '0' || c > '9') return false;
        n = 10 * n + c - '0';
    }
    if (n < MAHJONG_SPEED_MIN_POINTS || n > MAHJONG_SPEED_MAX_POINTS) return false;
    *points = n;
    return true;
}
#endif
