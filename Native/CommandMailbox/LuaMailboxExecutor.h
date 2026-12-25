/* Mailbox payload runtime for games that embed Lua 5.2.
 *
 * A module's CommandMailbox.c includes this in place of MailboxConsumer.h,
 * inside its consumer build guard, after it has defined:
 *   - MGT_MAILBOX_IMAGE_NAME, as for MailboxConsumer.h.
 *   - LUA_APIS(X): X(result, name, arguments, rva, prefix) for every function
 *     in LuaAPI, from the supported image.
 *   - LUA_INTERFACE_RVA: where that image keeps its lua_State pointer.
 *   - MGT_LUA_CHUNK_NAME: the name Lua errors give a request's chunk.
 * and, only when the game needs them:
 *   - MGT_LUA_PREPARES_CHUNK and the hook mgtLuaPrepareChunk.
 *   - MGT_LUA_UNSETTLED_MARKERS: further strings, comma separated, that name
 *     an unknown or restart-required outcome in this game's receipts.
 *
 * This file owns the Lua registry generation, chunk execution, readiness and
 * the proof that a request never ran. The module owns image verification and
 * its frame hook, and sets image_base before hook_installed. */
#ifndef MGT_LUA_MAILBOX_EXECUTOR_H
#define MGT_LUA_MAILBOX_EXECUTOR_H
#include "MailboxProtocol.h"
#include "LuaMailboxStatus.h"

typedef struct lua_State lua_State;
typedef int (*LuaCFunction)(lua_State *);

#define DECLARE_API(result, name, arguments, rva, prefix) result (*name) arguments;
typedef struct {
    LUA_APIS(DECLARE_API)
} LuaAPI;
#undef DECLARE_API

enum {
    LUA_REGISTRY = -1001000,
    LUA_STRING = 4
};

typedef struct {
    MGTMailboxSlot *slot;
    lua_State *state;
    uint64_t hi, lo;
} MailboxLease;

static LuaAPI lua;
static uintptr_t image_base;
static MailboxLease *installing_lease;
static char registry_key;
#if !defined(MGT_MAILBOX_RUNTIME_TEST)
static _Atomic int hook_installed;
#endif

/* A successful Lua receipt can be proven by a new worker's journal. */
#define MGT_MAILBOX_RETAINS_RECEIPT 1
#include "MailboxConsumer.h"

#if defined(MGT_LUA_PREPARES_CHUNK)
/* Runs before every chunk, on the lease's own Lua state. Any status but 0
 * refuses the request without evaluating it: a positive Lua status leaves its
 * message on the Lua stack, a negative one writes it to `diagnostic`. */
static int mgtLuaPrepareChunk(lua_State *state, char *diagnostic, size_t capacity);
#endif

static int mgtMailboxStatusProvesUnevaluated(int32_t status) {
    return mgtLuaStatusProvesUnevaluated(status);
}

/* Only a clean, nonempty Lua string receipt is definite for reconnect proof;
 * the worker treats invalid UTF-8 as unknown. A marker counts anywhere in the
 * text: error() prefixes the chunk position, and some handlers return the
 * marker as a value. */
static int mgtMailboxReceiptIsDefinite(uint32_t outcome, int32_t status,
                                       const unsigned char *result, size_t length) {
    static const char *const unsettled[] = {
        "MGT_OUTCOME_UNKNOWN:", "MGT_RESIDENT_RESTART_REQUIRED:",
#if defined(MGT_LUA_UNSETTLED_MARKERS)
        MGT_LUA_UNSETTLED_MARKERS
#endif
    };
    if (outcome != MGT_MAILBOX_SUCCESS || status != 0 || result == NULL || length == 0
        || !mgtMailboxIsStrictUtf8(result, length)) return 0;
    for (size_t index = 0; index < sizeof(unsettled) / sizeof(unsettled[0]); ++index)
        if (mgtMailboxContainsMarker(result, length, unsettled[index])) return 0;
    return 1;
}

static int writeRegistryToken(lua_State *state) {
    uint64_t token[2] = { installing_lease->hi, installing_lease->lo };
    lua.pushlightuserdata(state, &registry_key);
    lua.pushlstring(state, (const char *)token, sizeof(token));
    lua.rawset(state, LUA_REGISTRY);
    return 0;
}

static int bindGeneration(MailboxLease *lease) {
    lua_State *state = lease->state;
    installing_lease = lease;
    int top = lua.gettop(state);
    int result;
    if (!lua.checkstack(state, 8)) result = MGT_LUA_STACK_UNAVAILABLE;
    else {
        lua.pushcclosure(state, writeRegistryToken, 0);
        result = lua.pcallk(state, 0, 0, 0, 0, NULL);
    }
    lua.settop(state, top);
    installing_lease = NULL;
    return result;
}

static lua_State *currentLuaState(void) {
    return *(lua_State *volatile *)(image_base + LUA_INTERFACE_RVA);
}

static int generationMatches(const MailboxLease *lease) {
    lua_State *current = currentLuaState();
    if (current != lease->state || current == NULL) return 0;
    int top = lua.gettop(current);
    lua.pushlightuserdata(current, &registry_key);
    lua.rawget(current, LUA_REGISTRY);
    const char *token = NULL;
    size_t size = 0;
    if (lua.type(current, -1) == LUA_STRING) token = lua.tolstring(current, -1, &size);
    const uint64_t expected[2] = { lease->hi, lease->lo };
    int matches = token != NULL && size == sizeof(expected) && memcmp(token, expected, sizeof(expected)) == 0;
    lua.settop(current, top);
    return matches;
}

/* Finish a request that has not reached Lua. A changed generation also closes
 * the lease, which belongs to a Lua state that no longer exists. */
static void refuseUnevaluated(MailboxLease *lease, const MGTMailboxRequest *request, int status,
                              const char *message, uint64_t started) {
    finishRequest(lease, request, MGT_MAILBOX_ERROR, status, message, strlen(message), started);
    if (status == MGT_LUA_GENERATION_CHANGED) mgt_mailbox_close(lease->slot, lease->hi, lease->lo);
}

/* Run one claimed request through Lua. The receipt is the chunk's string
 * result; anything else leaves the outcome unknown. */
static void mgtMailboxExecute(MailboxLease *lease, const MGTMailboxRequest *request, uint64_t started) {
    lua_State *current = currentLuaState();
    if (current != lease->state || current == NULL) {
        refuseUnevaluated(lease, request, MGT_LUA_GENERATION_CHANGED,
                          "Lua generation changed before command execution", started);
        return;
    }
    if (!lua.checkstack(current, 8)) {
        refuseUnevaluated(lease, request, MGT_LUA_STACK_UNAVAILABLE,
                          "Lua stack capacity is unavailable before command execution", started);
        return;
    }
    if (!generationMatches(lease)) {
        refuseUnevaluated(lease, request, MGT_LUA_GENERATION_CHANGED,
                          "Lua registry generation changed before command execution", started);
        return;
    }
    int top = lua.gettop(current);
    char diagnostic[512] = {0};
    int status = 0;
#if defined(MGT_LUA_PREPARES_CHUNK)
    status = mgtLuaPrepareChunk(current, diagnostic, sizeof(diagnostic));
#endif
    if (status == 0)
        status = lua.loadbufferx(current, (const char *)request->source, request->length,
                                 MGT_LUA_CHUNK_NAME, NULL);
    if (status == 0) status = lua.pcallk(current, 0, 1, 0, 0, NULL);
    uint32_t outcome = status == 0 ? MGT_MAILBOX_SUCCESS : MGT_MAILBOX_ERROR;
    const char *result = diagnostic;
    size_t length = strlen(diagnostic);
    if (status >= 0) {
        /* Type-check before tolstring: coercing a number can allocate outside
         * pcall and longjmp through this native caller. A receipt is a string. */
        if (lua.type(current, -1) != LUA_STRING) {
            result = "Lua did not return a string receipt";
            length = strlen(result);
            outcome = MGT_MAILBOX_UNKNOWN;
        } else {
            result = lua.tolstring(current, -1, &length);
            if (result == NULL || length > MGT_MAILBOX_RESULT_CAPACITY) {
                result = "Lua receipt exceeds mailbox capacity or is unavailable";
                length = strlen(result);
                outcome = MGT_MAILBOX_UNKNOWN;
            }
        }
    }
    /* Copy before popping the Lua value; its bytes belong to the Lua GC. */
    finishRequest(lease, request, outcome, status, result, length, started);
    lua.settop(current, top);
}

#if !defined(MGT_MAILBOX_RUNTIME_TEST)
/* Check every API's first bytes in the verified image at `base`. */
__attribute__((unused)) static int resolveLua(uintptr_t base, LuaAPI *candidate, char *output, size_t capacity) {
#define RESOLVE_API(result, name, arguments, rva, prefix) \
    if (!prefixMatches(base + rva, prefix)) \
        return failure(output, capacity, INSTALL_FAILURE, \
                       MGT_MAILBOX_IMAGE_NAME " Lua binding mismatch: " #name); \
    candidate->name = (result (*) arguments)(base + rva);
    LUA_APIS(RESOLVE_API)
#undef RESOLVE_API
    return 0;
}

static int mgtMailboxIsReady(void) {
    if (atomic_load_explicit(&hook_installed, memory_order_acquire) == 0 || image_base == 0) return 0;
    lua_State *current = NULL;
    return readSelf(image_base + LUA_INTERFACE_RVA, &current, sizeof(current)) && current != NULL;
}

/* Begin installing `candidate`; mgtMailboxFinish...Install must follow. */
static int beginLuaLease(MailboxLease *candidate, char *output, size_t capacity) {
    installing = 1;
    if (bindGeneration(candidate) != 0)
        return failure(output, capacity, INSTALL_FAILURE, "Cannot bind mailbox Lua registry generation");
    if (mgt_mailbox_monotonic_ns() == 0)
        return failure(output, capacity, INSTALL_FAILURE, "Cannot read mailbox monotonic clock");
    return 0;
}

/* Lease the producer's slot to the running Lua state, after the module has
 * begun the installation and verified the image. Always closes both descriptors. */
static int installLuaSlot(int slot_fd, int wake_fd, uint64_t hi, uint64_t lo, uint32_t producer_pid,
                          char *output, size_t capacity) {
    lua_State *current = NULL;
    MGTMailboxSlot *slot = NULL;
    int result;
    if (!readSelf(image_base + LUA_INTERFACE_RVA, &current, sizeof(current)) || current == NULL) {
        close(slot_fd);
        result = failure(output, capacity, MGT_RDV_WAITING, "LuaInterface is not yet initialized");
    } else result = mgtMailboxMapSlotFd(slot_fd, hi, lo, producer_pid, &slot, output, capacity);
    if (result != 0) {
        if (wake_fd >= 0) close(wake_fd);
        return result;
    }
    MailboxLease candidate = { slot, current, hi, lo };
    result = beginLuaLease(&candidate, output, capacity);
    return mgtMailboxFinishRendezvousInstall(&candidate, wake_fd, result, producer_pid);
}
#endif

#endif
