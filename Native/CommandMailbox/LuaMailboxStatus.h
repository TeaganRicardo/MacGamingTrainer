/* Receipt statuses of a Lua mailbox (LuaMailboxExecutor.h) that no Lua API
 * returns. The game and the Swift worker both judge them here, so they always
 * agree on which refused request may be sent again. */
#ifndef MGT_LUA_MAILBOX_STATUS_H
#define MGT_LUA_MAILBOX_STATUS_H
#include <stdint.h>

enum {
    MGT_LUA_GENERATION_CHANGED = -1000,
    MGT_LUA_STACK_UNAVAILABLE = -1001
};

/* Whether an ERROR receipt with this status proves that the request's chunk
 * never ran. mgtMailboxExecute writes these two only before it loads the
 * chunk, and loading or calling a chunk returns one of Lua's own statuses,
 * which are never negative. Lua's statuses prove nothing: LUA_ERRRUN also ends
 * a chunk that already changed the game. */
static inline int mgtLuaStatusProvesUnevaluated(int32_t status) {
    return status == MGT_LUA_GENERATION_CHANGED || status == MGT_LUA_STACK_UNAVAILABLE;
}

#endif
