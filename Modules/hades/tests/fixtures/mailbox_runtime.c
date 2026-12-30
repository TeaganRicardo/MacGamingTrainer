/* Exercise the Hades I production consumer against real Lua 5.2 and temporary leases.
 * Only the platform vtable hook is replaced; no game is launched. */
#define _POSIX_C_SOURCE 200809L
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/wait.h>
#include <time.h>
#include "lua.h"
#include "lauxlib.h"
#include "lualib.h"

static int fixture_main_thread = 1;
static int fixtureMainThread(void) { return fixture_main_thread; }
static unsigned clock_calls;
static int fixtureClockGettime(clockid_t clock, struct timespec *now) {
    ++clock_calls;
    return clock_gettime(clock, now);
}
#define pthread_main_np fixtureMainThread
#define clock_gettime fixtureClockGettime
#define MGT_MAILBOX_RUNTIME_TEST 1
#include "CommandMailbox.c"
#include "../../../../tests/fixtures/owned_mailbox/producer_exit.h"
#undef clock_gettime

static lua_State *fixture_state;
static unsigned gettop_calls, tostring_calls;
static int fail_growth;
static uint64_t generation;

static void *allocateLua(void *context, void *pointer, size_t old_size, size_t size) {
    (void)context;
    if (size == 0) { free(pointer); return NULL; }
    if (fail_growth && (pointer == NULL || size > old_size)) return NULL;
    return realloc(pointer, size);
}

static int countGettop(lua_State *state) { ++gettop_calls; return lua_gettop(state); }
static const char *countTostring(lua_State *state, int index, size_t *length) {
    ++tostring_calls;
    return lua_tolstring(state, index, length);
}

static void freshProcess(void) {
    if (active_lease.slot) free(active_lease.slot);
    if (fixture_state) lua_close(fixture_state);
    memset(&active_lease, 0, sizeof(active_lease));
    process_tainted = 0;
    receipt_pending = 0;
    memset(&retained_receipt, 0, sizeof(retained_receipt));
    memset(&completed_receipt, 0, sizeof(completed_receipt));
    in_pump = installing = fail_growth = 0;
    fixture_main_thread = 1;
    fixture_state = lua_newstate(allocateLua, NULL);
    assert(fixture_state);
    luaL_openlibs(fixture_state);
    lua = (LuaAPI){
        .gettop = countGettop, .settop = lua_settop, .checkstack = lua_checkstack,
        .type = lua_type, .tolstring = countTostring, .pushlstring = lua_pushlstring,
        .pushcclosure = lua_pushcclosure, .pushlightuserdata = lua_pushlightuserdata,
        .rawget = lua_rawget, .rawset = lua_rawset, .loadbufferx = luaL_loadbufferx,
        .pcallk = lua_pcallk,
    };
    image_base = (uintptr_t)&fixture_state - LUA_INTERFACE_RVA;
    MGTMailboxSlot *slot = calloc(1, sizeof(*slot));
    assert(slot && mgt_mailbox_init(slot, 0x1234, ++generation,
                                    (uint32_t)getpid(), (uint32_t)getpid()) == MGT_MAILBOX_OK);
    active_lease = (MailboxLease){ slot, fixture_state, 0x1234, generation };
    lua_pushliteral(fixture_state, "stack sentinel");
    assert(bindGeneration(&active_lease) == LUA_OK);
    assert(generationMatches(&active_lease));
    gettop_calls = tostring_calls = clock_calls = 0;
}

static void submit(const char *source) {
    MGTMailboxSlot *slot = active_lease.slot;
    uint64_t sequence = atomic_load_explicit(&slot->highest_sequence, memory_order_relaxed) + 1;
    assert(mgt_mailbox_submit(slot, active_lease.hi, active_lease.lo, sequence,
                              source, strlen(source)) == MGT_MAILBOX_OK);
}

static MGTMailboxReceipt receipt(uint32_t outcome, int status, char *output, size_t capacity) {
    MGTMailboxSlot *slot = active_lease.slot;
    MGTMailboxReceipt result;
    assert(mgt_mailbox_read(slot, active_lease.hi, active_lease.lo, slot->sequence,
                            &result, output, capacity) == MGT_MAILBOX_OK);
    assert(result.outcome == outcome && result.status == status);
    assert(result.length <= capacity);
    if (outcome == MGT_MAILBOX_CANCELLED)
        assert(result.queue_ns == 0 && result.execution_ns == 0);
    if (result.length < capacity) output[result.length] = 0;
    assert(lua_gettop(fixture_state) == 1);
    assert(strcmp(lua_tostring(fixture_state, 1), "stack sentinel") == 0);
    return result;
}

static void acknowledge(void) {
    MGTMailboxSlot *slot = active_lease.slot;
    assert(mgt_mailbox_ack(slot, active_lease.hi, active_lease.lo, slot->sequence) == MGT_MAILBOX_OK);
}

static pid_t exitedProducer(void) {
    pid_t child = fork();
    assert(child >= 0);
    if (child == 0) _exit(0);
    int status;
    assert(waitpid(child, &status, 0) == child && WIFEXITED(status));
    assert(!producerAlive((uint32_t)child));
    return child;
}

static void testIdleAndMainThread(void) {
    freshProcess();
    for (unsigned index = 0; index < 1000; ++index) mgtCommandMailboxPump();
    assert(gettop_calls == 0 && tostring_calls == 0);
    assert(atomic_load(&active_lease.slot->heartbeat_count) == 1000);
    assert(clock_calls == 1000);
    submit("marker = (marker or 0) + 1; return 'completed'");
    fixture_main_thread = 0;
    mgtCommandMailboxPump();
    assert(mgt_mailbox_state(active_lease.slot) == MGT_MAILBOX_POSTED && gettop_calls == 0);
    fixture_main_thread = 1;
    mgtCommandMailboxPump();
    char output[256];
    receipt(MGT_MAILBOX_SUCCESS, 0, output, sizeof(output));
    assert(strcmp(output, "completed") == 0);
    uint64_t claimed_before = atomic_load(&active_lease.slot->claimed_count);
    mgtCommandMailboxPump();
    assert(atomic_load(&active_lease.slot->claimed_count) == claimed_before);
    lua_getglobal(fixture_state, "marker");
    assert(lua_tointeger(fixture_state, -1) == 1); lua_pop(fixture_state, 1);
    acknowledge();
}

static uint64_t lua_entered_ns, lua_finished_ns;

static void pauseForTiming(void) {
    struct timespec delay = {0, 5000000};
    while (nanosleep(&delay, &delay) != 0) assert(errno == EINTR);
}

static int timedLuaWork(lua_State *state) {
    (void)state;
    lua_entered_ns = mgt_mailbox_monotonic_ns();
    pauseForTiming();
    lua_finished_ns = mgt_mailbox_monotonic_ns();
    return 0;
}

static void testQueueAndExecutionTiming(void) {
    freshProcess();
    lua_pushcfunction(fixture_state, timedLuaWork);
    lua_setglobal(fixture_state, "timed_work");
    submit("timed_work(); return 'timed'");
    uint64_t submitted = active_lease.slot->submitted_ns;
    pauseForTiming();
    uint64_t pump_started = mgt_mailbox_monotonic_ns();
    mgtCommandMailboxPump();
    uint64_t pump_finished = mgt_mailbox_monotonic_ns();
    pauseForTiming();
    char output[32];
    MGTMailboxReceipt result = receipt(MGT_MAILBOX_SUCCESS, 0, output, sizeof(output));
    assert(strcmp(output, "timed") == 0);
    assert(result.queue_ns >= pump_started - submitted);
    assert(result.queue_ns <= lua_entered_ns - submitted);
    assert(result.queue_ns >= UINT64_C(5000000));
    assert(result.execution_ns >= lua_finished_ns - lua_entered_ns);
    assert(result.execution_ns >= UINT64_C(5000000));
    assert(submitted + result.queue_ns + result.execution_ns >= lua_finished_ns);
    assert(submitted + result.queue_ns + result.execution_ns <= pump_finished);
    acknowledge();
}

static void testGeneration(void) {
    char output[256];
    freshProcess();
    lua.pushlightuserdata(fixture_state, &registry_key);
    lua_pushnil(fixture_state); lua_rawset(fixture_state, LUA_REGISTRYINDEX);
    submit("marker = 1; return 'must not execute'");
    mgtCommandMailboxPump();
    receipt(MGT_MAILBOX_ERROR, MGT_LUA_GENERATION_CHANGED, output, sizeof(output));
    assert(mgt_mailbox_flags(active_lease.slot) == MGT_MAILBOX_CLOSED_FLAG);
    assert(!process_tainted);
    assert(canRetireLease(output, sizeof(output)) == 0);
    lua_getglobal(fixture_state, "marker"); assert(lua_isnil(fixture_state, -1)); lua_pop(fixture_state, 1);

    freshProcess();
    lua_State *original = fixture_state;
    fixture_state = luaL_newstate(); assert(fixture_state);
    submit("return 'must not execute on replacement VM'");
    mgtCommandMailboxPump();
    assert(gettop_calls == 0 && lua_gettop(fixture_state) == 0);
    lua_close(fixture_state); fixture_state = original;
    receipt(MGT_MAILBOX_ERROR, MGT_LUA_GENERATION_CHANGED, output, sizeof(output));
    acknowledge();
}

static int noStack(lua_State *state, int extra) { (void)state; (void)extra; return 0; }

/* A request refused for lack of Lua stack never ran, so losing its worker
 * leaves nothing unknown. The Lua state is unchanged and the lease stays open. */
static void testStackUnavailable(void) {
    char output[256];
    freshProcess();
    lua.checkstack = noStack;
    submit("marker = 1; return 'must not execute'");
    mgtCommandMailboxPump();
    receipt(MGT_MAILBOX_ERROR, MGT_LUA_STACK_UNAVAILABLE, output, sizeof(output));
    assert(!process_tainted && mgt_mailbox_flags(active_lease.slot) == 0);
    lua.checkstack = lua_checkstack;
    lua_getglobal(fixture_state, "marker"); assert(lua_isnil(fixture_state, -1)); lua_pop(fixture_state, 1);
    acknowledge();
    submit("return 'the lease still works'");
    mgtCommandMailboxPump();
    receipt(MGT_MAILBOX_SUCCESS, 0, output, sizeof(output));
    acknowledge();

    lua.checkstack = noStack;
    submit("return 'must not execute'");
    completeBeforeProducerExit();
    assert(canRetireLease(output, sizeof(output)) == 0 && !process_tainted && !receipt_pending);
}

static void testErrorsAndBounds(void) {
    char output[512];
    freshProcess();
    submit("error('hades.error.runtimeNotReady')"); mgtCommandMailboxPump();
    receipt(MGT_MAILBOX_ERROR, LUA_ERRRUN, output, sizeof(output));
    assert(strstr(output, "hades.error.runtimeNotReady") && !process_tainted);
    acknowledge();
    submit("syntax is not valid Lua!"); mgtCommandMailboxPump();
    receipt(MGT_MAILBOX_ERROR, LUA_ERRSYNTAX, output, sizeof(output));
    assert(!process_tainted); acknowledge();

    freshProcess();
    submit("return 123"); mgtCommandMailboxPump();
    /* Only registry check read the string token; number return was rejected before tolstring. */
    assert(tostring_calls == 1);
    receipt(MGT_MAILBOX_UNKNOWN, 0, output, sizeof(output));
    assert(process_tainted && mgt_mailbox_flags(active_lease.slot) == MGT_MAILBOX_LEASE_FLAGS);

    freshProcess();
    submit("return string.rep('x', 262144)"); mgtCommandMailboxPump();
    char *maximum = malloc(MGT_MAILBOX_RESULT_CAPACITY); assert(maximum);
    MGTMailboxReceipt exact = receipt(MGT_MAILBOX_SUCCESS, 0, maximum, MGT_MAILBOX_RESULT_CAPACITY);
    assert(exact.length == MGT_MAILBOX_RESULT_CAPACITY && maximum[0] == 'x'
           && maximum[MGT_MAILBOX_RESULT_CAPACITY - 1] == 'x');
    free(maximum); acknowledge();
    submit("return string.rep('x', 262145)"); mgtCommandMailboxPump();
    receipt(MGT_MAILBOX_UNKNOWN, 0, output, sizeof(output));
    assert(process_tainted && strstr(output, "capacity"));
}

static void testLeaseRecovery(void) {
    char output[256];
    freshProcess();
    assert(canRetireLease(output, sizeof(output)) == INSTALL_FAILURE);
    assert(mgt_mailbox_flags(active_lease.slot) == 0 && !process_tainted);
    active_lease.slot->producer_pid = (uint32_t)exitedProducer();
    assert(canRetireLease(output, sizeof(output)) == 0 && !process_tainted);
    assert(mgt_mailbox_flags(active_lease.slot) == MGT_MAILBOX_CLOSED_FLAG);

    freshProcess();
    active_lease.slot->producer_pid = (uint32_t)exitedProducer();
    submit("marker = 1; return 'must not execute after producer death'");
    mgtCommandMailboxPump();
    receipt(MGT_MAILBOX_CANCELLED, 0, output, sizeof(output));
    assert(atomic_load(&active_lease.slot->claimed_count) == 0);
    assert(!process_tainted);
    assert(canRetireLease(output, sizeof(output)) == 0 && !process_tainted);

    freshProcess();
    submit("return 'cancelled before execution'");
    assert(mgt_mailbox_cancel(active_lease.slot, active_lease.hi, active_lease.lo,
                              active_lease.slot->sequence) == MGT_MAILBOX_OK);
    assert(canRetireLease(output, sizeof(output)) == INSTALL_FAILURE && !process_tainted);
    mgt_mailbox_close(active_lease.slot, active_lease.hi, active_lease.lo);
    assert(canRetireLease(output, sizeof(output)) == 0 && !process_tainted);

    freshProcess();
    submit("return 'received but not acknowledged'"); mgtCommandMailboxPump();
    receipt(MGT_MAILBOX_SUCCESS, 0, output, sizeof(output));
    assert(canRetireLease(output, sizeof(output)) == INSTALL_FAILURE && !process_tainted);
    mgt_mailbox_close(active_lease.slot, active_lease.hi, active_lease.lo);
    /* A definite receipt is kept for proof rather than erased or trusted. */
    assert(canRetireLease(output, sizeof(output)) == 0 && !process_tainted && receipt_pending);
    assert(mgtMailboxRefuseUnresolvableInstall(output, sizeof(output)) == INSTALL_RESTART_REQUIRED);

    /* Structural terminal receipt retention does not prove any effect. */
    static const char *definite[] = { "{\"result\":{}}", "caf\xc3\xa9",
        "at hades.error.outcomeUnknown", "at hades.error.restartRequired", "x MGT_OUTCOME_UNKNOWN: lost",
        "x MGT_RESIDENT_RESTART_REQUIRED: reload" };
    static const char *unclear[] = { "", "\xff\xfe" };
    for (size_t index = 0; index < sizeof(definite) / sizeof(definite[0]); ++index) {
        const unsigned char *text = (const unsigned char *)definite[index];
        assert(mgtMailboxReceiptIsTerminal(MGT_MAILBOX_SUCCESS, 0, text, strlen(definite[index])) == 1);
        assert(mgtMailboxReceiptIsTerminal(MGT_MAILBOX_SUCCESS, 1, text, strlen(definite[index])) == 0);
        assert(mgtMailboxReceiptIsTerminal(MGT_MAILBOX_ERROR, 0, text, strlen(definite[index])) == 0);
    }
    for (size_t index = 0; index < sizeof(unclear) / sizeof(unclear[0]); ++index)
        assert(mgtMailboxReceiptIsTerminal(MGT_MAILBOX_SUCCESS, 0, (const unsigned char *)unclear[index],
                                           strlen(unclear[index])) == 0);

    freshProcess();
    submit("error('ordinary Lua failure')"); mgtCommandMailboxPump();
    receipt(MGT_MAILBOX_ERROR, LUA_ERRRUN, output, sizeof(output));
    mgt_mailbox_close(active_lease.slot, active_lease.hi, active_lease.lo);
    assert(canRetireLease(output, sizeof(output)) == 0 && !process_tainted && receipt_pending);
    assert(retained_receipt.outcome == MGT_MAILBOX_ERROR && retained_receipt.status == LUA_ERRRUN);
}

static void testSpeedResetAfterExit(void) {
    char output[512];
    freshProcess();
    assert(mgtHadesExitAllowsSpeedReset(active_lease.slot));
    submit("return 'finished'");
    assert(!mgtHadesExitAllowsSpeedReset(active_lease.slot));
    mgtCommandMailboxPump();
    receipt(MGT_MAILBOX_SUCCESS, 0, output, sizeof(output));
    assert(mgtHadesExitAllowsSpeedReset(active_lease.slot));

    freshProcess();
    active_lease.slot->producer_pid = (uint32_t)exitedProducer();
    submit("return 'never started'");
    // Owner exit is handled before the frame pump can cancel a dead producer.
    assert(!mgtHadesPrepareExitReset(0));
    assert(mgt_mailbox_state(active_lease.slot) == MGT_MAILBOX_POSTED);
    assert(mgtHadesPrepareExitReset(1));
    mgtCommandMailboxPump();
    receipt(MGT_MAILBOX_CANCELLED, 0, output, sizeof(output));
    assert(!atomic_load(&active_lease.slot->claimed_count) && !process_tainted);
    assert(mgtHadesExitAllowsSpeedReset(active_lease.slot));

    freshProcess();
    process_tainted = 1;
    assert(!mgtHadesPrepareExitReset(1));
    freshProcess();
    assert(mgt_mailbox_poison(active_lease.slot, active_lease.hi, active_lease.lo) == MGT_MAILBOX_OK);
    assert(!mgtHadesPrepareExitReset(1));

    freshProcess();
    submit("return 'already claimed'");
    MGTMailboxRequest request;
    assert(mgt_mailbox_claim(active_lease.slot, active_lease.hi, active_lease.lo, &request) == MGT_MAILBOX_OK);
    assert(!mgtHadesPrepareExitReset(1));
    assert(mgt_mailbox_state(active_lease.slot) == MGT_MAILBOX_EXECUTING);

    freshProcess();
    submit("error('partial')"); mgtCommandMailboxPump();
    receipt(MGT_MAILBOX_ERROR, LUA_ERRRUN, output, sizeof(output));
    assert(!mgtHadesExitAllowsSpeedReset(active_lease.slot));
    active_lease.slot->status = MGT_LUA_GENERATION_CHANGED; /* Refused before it ran. */
    assert(mgtHadesExitAllowsSpeedReset(active_lease.slot));
}

static void testProtectedRegistryAllocation(void) {
    freshProcess();
    MailboxLease candidate = active_lease;
    candidate.lo += 1000;
    lua_gc(fixture_state, LUA_GCSTOP, 0);
    assert(lua_checkstack(fixture_state, 8));
    fail_growth = 1;
    int status = bindGeneration(&candidate);
    fail_growth = 0;
    assert(status == LUA_ERRMEM);
    assert(lua_gettop(fixture_state) == 1 && generationMatches(&active_lease));
    assert(installing_lease == NULL);
}

int main(void) {
    testIdleAndMainThread();
    testQueueAndExecutionTiming();
    testGeneration();
    testStackUnavailable();
    testErrorsAndBounds();
    testLeaseRecovery();
    testSpeedResetAfterExit();
    testProtectedRegistryAllocation();
    free(active_lease.slot); active_lease.slot = NULL;
    lua_close(fixture_state); fixture_state = NULL;
    puts("hades_mailbox_runtime_ok");
    return 0;
}
