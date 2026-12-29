/* Exercise the production consumer against real Lua 5.2 and temporary slots.
 * Only the platform rendezvous/code patch is replaced; no game is launched. */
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
static unsigned query_calls, gettop_calls, tostring_calls;
static int query_status, fail_growth;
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
static int queryInstaller(lua_State *state, uintptr_t base, char *output, size_t capacity) {
    (void)state; (void)base;
    ++query_calls;
    if (query_status) snprintf(output, capacity, "fixture native query unavailable");
    return query_status;
}

static void freshProcess(void) {
    if (active_lease.slot) free(active_lease.slot);
    if (fixture_state) lua_close(fixture_state);
    memset(&active_lease, 0, sizeof(active_lease));
    process_tainted = 0;
    receipt_pending = 0;
    memset(&retained_receipt, 0, sizeof(retained_receipt));
    memset(&completed_receipt, 0, sizeof(completed_receipt));
    in_pump = installing = fail_growth = query_status = 0;
    cached_query_installer = queryInstaller;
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
    /* The same indirection as ScriptManager::LuaInterface, without an image. */
    image_base = (uintptr_t)&fixture_state - LUA_INTERFACE_RVA;
    MGTMailboxSlot *slot = calloc(1, sizeof(*slot));
    assert(slot && mgt_mailbox_init(slot, 0x1234, ++generation,
                                    (uint32_t)getpid(), (uint32_t)getpid()) == MGT_MAILBOX_OK);
    active_lease = (MailboxLease){ slot, fixture_state, 0x1234, generation };
    lua_pushliteral(fixture_state, "stack sentinel");
    assert(bindGeneration(&active_lease) == LUA_OK);
    assert(generationMatches(&active_lease));
    gettop_calls = tostring_calls = query_calls = clock_calls = 0;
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
    assert(gettop_calls == 0 && tostring_calls == 0 && query_calls == 0);
    assert(atomic_load(&active_lease.slot->heartbeat_count) == 1000);
    assert(clock_calls == 1000); /* One existing heartbeat sample per idle frame. */
    submit("marker = (marker or 0) + 1; return 'completed'");
    fixture_main_thread = 0;
    mgtCommandMailboxPump();
    assert(mgt_mailbox_state(active_lease.slot) == MGT_MAILBOX_POSTED && query_calls == 0);
    fixture_main_thread = 1;
    mgtCommandMailboxPump();
    char output[256];
    receipt(MGT_MAILBOX_SUCCESS, 0, output, sizeof(output));
    assert(strcmp(output, "completed") == 0 && query_calls == 1);
    mgtCommandMailboxPump(); /* A complete, unacknowledged command cannot run twice. */
    assert(query_calls == 1);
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
    pauseForTiming(); /* Delayed host polling cannot enlarge either duration. */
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
    assert(query_calls == 0 && mgt_mailbox_flags(active_lease.slot) == MGT_MAILBOX_CLOSED_FLAG);
    assert(!process_tainted);
    /* The rejected source never ran; a dead/recovering producer need not ACK. */
    assert(canRetireLease(output, sizeof(output)) == 0);
    lua_getglobal(fixture_state, "marker"); assert(lua_isnil(fixture_state, -1)); lua_pop(fixture_state, 1);

    freshProcess();
    lua_State *original = fixture_state;
    fixture_state = luaL_newstate(); assert(fixture_state);
    submit("return 'must not execute on replacement VM'");
    mgtCommandMailboxPump();
    assert(query_calls == 0 && gettop_calls == 0 && lua_gettop(fixture_state) == 0);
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
    assert(query_calls == 0 && !process_tainted && mgt_mailbox_flags(active_lease.slot) == 0);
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
    submit("error('known Lua refusal')"); mgtCommandMailboxPump();
    receipt(MGT_MAILBOX_ERROR, LUA_ERRRUN, output, sizeof(output));
    assert(strstr(output, "known Lua refusal") && !process_tainted);
    acknowledge();
    submit("syntax is not valid Lua!"); mgtCommandMailboxPump();
    receipt(MGT_MAILBOX_ERROR, LUA_ERRSYNTAX, output, sizeof(output));
    assert(!process_tainted); acknowledge();
    query_status = -42;
    submit("marker = 1; return 'must not execute'"); mgtCommandMailboxPump();
    receipt(MGT_MAILBOX_ERROR, -42, output, sizeof(output));
    assert(strstr(output, "native query unavailable") && !process_tainted);
    acknowledge();

    freshProcess();
    submit("return 123"); mgtCommandMailboxPump();
    /* Only registry's known string was converted. Result-number conversion
     * would allocate outside pcall; the consumer must reject it first. */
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
    assert(query_calls == 0 && atomic_load(&active_lease.slot->claimed_count) == 0);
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

    freshProcess();
    submit("error('ordinary Lua failure')"); mgtCommandMailboxPump();
    char failure_bytes[256];
    MGTMailboxReceipt failed = receipt(MGT_MAILBOX_ERROR, LUA_ERRRUN, failure_bytes, sizeof(failure_bytes));
    mgt_mailbox_close(active_lease.slot, active_lease.hi, active_lease.lo);
    /* Terminal failure bytes are retained; this does not prove their business
     * effect or authorize a replacement producer to execute before resolution. */
    assert(canRetireLease(output, sizeof(output)) == 0 && !process_tainted && receipt_pending);
    assert(retained_receipt.outcome == MGT_MAILBOX_ERROR && retained_receipt.status == LUA_ERRRUN);
    assert(retained_receipt.sequence == failed.sequence && retained_receipt.length == failed.length);
    assert(memcmp(retained_receipt.bytes, failure_bytes, failed.length) == 0);
}

static MGTMailboxRdvRetainedKey currentKey(void) {
    return (MGTMailboxRdvRetainedKey){ active_lease.hi, active_lease.lo, active_lease.slot->sequence };
}

/* What a successful installation does after canRetireLease: a new slot and
 * Lua registry generation become the active lease of a live producer. */
static void installLease(void) {
    char output[256];
    assert(canRetireLease(output, sizeof(output)) == 0);
    MGTMailboxSlot *slot = calloc(1, sizeof(*slot));
    assert(slot && mgt_mailbox_init(slot, 0x1234, ++generation,
                                    (uint32_t)getpid(), (uint32_t)getpid()) == MGT_MAILBOX_OK);
    free(active_lease.slot);
    active_lease = (MailboxLease){ slot, fixture_state, 0x1234, generation };
    assert(bindGeneration(&active_lease) == LUA_OK);
    query_calls = 0;
}

static void testTerminalCatalogRead(void) {
    char output[256];
    const char *chunks[] = {
        "return __MacGamingTrainerV1.encodeCatalogSnapshot(\"0123456789abcdef0123456789abcdef\",262144)",
        "return __MacGamingTrainerV1.readCatalogPage(\"0123456789abcdef0123456789abcdef\",0,262144)",
        "return __MacGamingTrainerV1.readCatalogPage(\"0123456789abcdef0123456789abcdef\",73127,262144)",
        "return __MacGamingTrainerV1.encodeCatalogSnapshot(\"0123456789abcdef0123456789abcdef\",262144) -- more",
        "return __MacGamingTrainerV1.encodeCatalogSnapshot((function() x=1;return '0123456789abcdef0123456789abcdef' end)(),262144)",
        "return __MacGamingTrainerV1.encodeCatalogSnapshot(\"0123456789abcdef0123456789abcdeG\",262144)",
        "return __MacGamingTrainerV1.encodeCatalogSnapshot(\"0123456789abcdef0123456789abcdef\",1)",
        "return __MacGamingTrainerV1.readCatalogPage(\"0123456789abcdef0123456789abcdef\",(x or 0),262144)",
        "return __MacGamingTrainerV1.readCatalogPage(\"0123456789abcdef0123456789abcdef\",01,262144)",
        "return __MacGamingTrainerV1.readCatalogPage(\"0123456789abcdef0123456789abcdef\",-1,262144)",
        "return __MacGamingTrainerV1.readStatusPage(12,262144)",
    };
    for (size_t i = 0; i < sizeof(chunks) / sizeof(*chunks); ++i) {
        freshProcess();
        assert(luaL_dostring(fixture_state,
            "local function page() return '{}' end "
            "__MacGamingTrainerV1 = {encodeCatalogSnapshot=page, readCatalogPage=page, readStatusPage=page}") == LUA_OK);
        submit(chunks[i]);
        mgtCommandMailboxPump();
        receipt(MGT_MAILBOX_SUCCESS, 0, output, sizeof(output));
        assert(canRetireLease(output, sizeof(output)) == INSTALL_FAILURE && !process_tainted);
        assert(mgt_mailbox_close(active_lease.slot, active_lease.hi, active_lease.lo) == MGT_MAILBOX_OK);
        installLease();
        if (i < 3) {
            assert(!process_tainted && !receipt_pending);
            submit(chunks[0]);
            mgtCommandMailboxPump();
            receipt(MGT_MAILBOX_SUCCESS, 0, output, sizeof(output));
            acknowledge();
        } else {
            assert(!process_tainted && receipt_pending);
        }
    }
}

static int resolveAs(uint32_t peer, uint64_t hi, uint64_t lo, uint32_t subop,
                     const MGTMailboxRdvRetainedKey *key, int descriptor, uint32_t *length) {
    char output[256];
    return mgtMailboxResolveRetained(peer, hi, lo, subop, key, descriptor, length, output, sizeof(output));
}

static int resolve(uint32_t subop, MGTMailboxRdvRetainedKey key, int descriptor, uint32_t *length) {
    return resolveAs((uint32_t)getpid(), active_lease.hi, active_lease.lo, subop, &key, descriptor, length);
}

static int privateFile(void) {
    char path[] = "/tmp/mgt-retained-XXXXXX";
    int descriptor = mkstemp(path);
    assert(descriptor >= 0 && unlink(path) == 0);
    return descriptor;
}

/* Leave a SUCCESS receipt unread and unacknowledged, then lose its producer. */
static MGTMailboxRdvRetainedKey completeAndLoseProducer(const char *source) {
    submit(source);
    completeBeforeProducerExit();
    return currentKey();
}

static void testRetainedReceipt(void) {
    char output[256];
    freshProcess();
    MGTMailboxRdvRetainedKey key = completeAndLoseProducer("marker = 1; return 'definite receipt'");
    MGTMailboxSlot *retired = active_lease.slot;
    assert(canRetireLease(output, sizeof(output)) == 0);
    assert(!process_tainted && receipt_pending);
    assert(mgt_mailbox_flags(retired) == MGT_MAILBOX_CLOSED_FLAG);
    /* A failed installation leaves this lease active; a retry keeps the record. */
    assert(canRetireLease(output, sizeof(output)) == 0 && receipt_pending && !process_tainted);
    installLease();

    /* The new lease is usable for proof only: its request is never claimed. */
    submit("marker = 100; return 'after proof'");
    for (int frame = 0; frame < 10; ++frame) mgtCommandMailboxPump();
    assert(mgt_mailbox_state(active_lease.slot) == MGT_MAILBOX_POSTED);
    assert(query_calls == 0 && atomic_load(&active_lease.slot->claimed_count) == 0);

    /* Only the exact, nonzero key of the retired lease matches. */
    MGTMailboxRdvRetainedKey wrong[] = {
        { key.generation_hi ^ 1, key.generation_lo, key.sequence },
        { key.generation_hi, key.generation_lo ^ 1, key.sequence },
        { key.generation_hi, key.generation_lo, key.sequence + 1 },
        { 0, 0, 0 },
        currentKey(),
    };
    for (size_t index = 0; index < sizeof(wrong) / sizeof(wrong[0]); ++index)
        for (uint32_t subop = MGT_RDV_RETAINED_READ; subop <= MGT_RDV_RETAINED_REJECT; ++subop)
            assert(resolve(subop, wrong[index], -1, NULL) == MGT_RDV_MISMATCH);
    assert(receipt_pending && !process_tainted);
    /* Only the active lease's own producer may resolve it. */
    assert(resolveAs((uint32_t)exitedProducer(), active_lease.hi, active_lease.lo,
                     MGT_RDV_RETAINED_ACCEPT, &key, -1, NULL) == MGT_RDV_UNAUTHORIZED);
    assert(resolveAs((uint32_t)getpid(), key.generation_hi, key.generation_lo,
                     MGT_RDV_RETAINED_ACCEPT, &key, -1, NULL) == MGT_RDV_UNAUTHORIZED);
    assert(resolveAs((uint32_t)getpid(), active_lease.hi, active_lease.lo,
                     MGT_RDV_RETAINED_ACCEPT, NULL, -1, NULL) == MGT_RDV_MISMATCH);
    assert(resolve(9, key, -1, NULL) == INSTALL_FAILURE);
    assert(receipt_pending && !process_tainted);
    /* No path install can take over: its lease could never resolve the record. */
    assert(mgtMailboxRefuseUnresolvableInstall(output, sizeof(output)) == INSTALL_RESTART_REQUIRED);
    assert(strstr(output, "restart") != NULL && receipt_pending && !process_tainted);

    /* The game writes only into a private file with no name and no content. */
    char linked_path[] = "/tmp/mgt-retained-linked-XXXXXX";
    int linked = mkstemp(linked_path);
    assert(linked >= 0 && fchmod(linked, 0600) == 0);
    assert(resolve(MGT_RDV_RETAINED_READ, key, linked, NULL) == INSTALL_FAILURE);
    struct stat untouched;
    assert(fstat(linked, &untouched) == 0 && untouched.st_size == 0);
    close(linked);
    assert(unlink(linked_path) == 0);
    int nonempty = privateFile();
    assert(write(nonempty, "save", 4) == 4);
    assert(resolve(MGT_RDV_RETAINED_READ, key, nonempty, NULL) == INSTALL_FAILURE);
    assert(fstat(nonempty, &untouched) == 0 && untouched.st_size == 4);
    close(nonempty);
    assert(receipt_pending && !process_tainted);

    /* READ copies the game's own record and changes nothing. */
    int descriptor = privateFile();
    assert(fchmod(descriptor, 0644) == 0);
    assert(resolve(MGT_RDV_RETAINED_READ, key, descriptor, NULL) == INSTALL_FAILURE);
    assert(fchmod(descriptor, 0600) == 0);
    uint32_t length = 0;
    assert(resolve(MGT_RDV_RETAINED_READ, key, descriptor, &length) == 0);
    assert(length == strlen("definite receipt") && receipt_pending);
    MGTMailboxRdvRetainedHeader header;
    char bytes[64] = {0};
    assert(pread(descriptor, &header, sizeof(header), 0) == (ssize_t)sizeof(header));
    assert(pread(descriptor, bytes, sizeof(bytes), sizeof(header)) == (ssize_t)length);
    close(descriptor);
    assert(header.magic == MGT_RDV_RETAINED_MAGIC && header.version == MGT_RDV_RETAINED_VERSION);
    assert(header.generation_hi == key.generation_hi && header.generation_lo == key.generation_lo);
    assert(header.sequence == key.sequence && header.outcome == MGT_MAILBOX_SUCCESS);
    assert(header.status == 0 && header.length == length && header.reserved == 0);
    assert(strcmp(bytes, "definite receipt") == 0);

    /* ACCEPT clears the record; the waiting request then runs exactly once. */
    assert(resolve(MGT_RDV_RETAINED_ACCEPT, key, -1, NULL) == 0);
    assert(!receipt_pending && !process_tainted && retained_receipt.length == 0);
    assert(resolve(MGT_RDV_RETAINED_ACCEPT, key, -1, NULL) == INSTALL_FAILURE);
    mgtCommandMailboxPump();
    receipt(MGT_MAILBOX_SUCCESS, 0, output, sizeof(output));
    assert(strcmp(output, "after proof") == 0 && query_calls == 1);
    lua_getglobal(fixture_state, "marker");
    assert(lua_tointeger(fixture_state, -1) == 100); lua_pop(fixture_state, 1);
    acknowledge();

    /* A record survives an intervening lease that ran nothing. */
    freshProcess();
    key = completeAndLoseProducer("return 'kept across leases'");
    installLease();
    active_lease.slot->producer_pid = (uint32_t)exitedProducer();
    installLease();
    assert(receipt_pending && !process_tainted && retained_receipt.sequence == key.sequence);
    assert(resolve(MGT_RDV_RETAINED_READ, key, -1, NULL) == INSTALL_FAILURE);
    assert(resolve(MGT_RDV_RETAINED_ACCEPT, key, -1, NULL) == 0 && !receipt_pending);

    /* REJECT leaves the outcome unknown for the rest of this process. */
    freshProcess();
    key = completeAndLoseProducer("return 'not in my journal'");
    installLease();
    assert(resolve(MGT_RDV_RETAINED_REJECT, key, -1, NULL) == 0);
    assert(process_tainted && !receipt_pending && retained_receipt.sequence == 0);
    assert(canRetireLease(output, sizeof(output)) == INSTALL_RESTART_REQUIRED);
    assert(resolve(MGT_RDV_RETAINED_ACCEPT, key, -1, NULL) == INSTALL_RESTART_REQUIRED);
}

/* A closed lease's producer is gone or leaving, so it cannot resolve the record. */
static void testClosedLeaseCannotResolve(void) {
    char output[256];
    freshProcess();
    MGTMailboxRdvRetainedKey key = completeAndLoseProducer("return 'closed lease'");
    installLease();
    mgt_mailbox_close(active_lease.slot, active_lease.hi, active_lease.lo);
    for (uint32_t subop = MGT_RDV_RETAINED_READ; subop <= MGT_RDV_RETAINED_REJECT; ++subop) {
        int descriptor = privateFile();
        assert(resolve(subop, key, descriptor, NULL) == MGT_RDV_UNAUTHORIZED);
        struct stat metadata;
        assert(fstat(descriptor, &metadata) == 0 && metadata.st_size == 0);
        close(descriptor);
    }
    assert(receipt_pending && !process_tainted && retained_receipt.sequence == key.sequence);
    assert(mgtMailboxRefuseUnresolvableInstall(output, sizeof(output)) == INSTALL_RESTART_REQUIRED);
    /* Nothing pending: other installations proceed as before. */
    freshProcess();
    assert(mgtMailboxRefuseUnresolvableInstall(output, sizeof(output)) == 0);
}

/* A kept record belongs to one retired lease; it never excuses another lease's
 * unacknowledged receipt, even one the producer forged as a clean SUCCESS. */
static void testPendingRecordMeetsOtherReceipt(void) {
    char output[256];
    freshProcess();
    MGTMailboxRdvRetainedKey key = completeAndLoseProducer("return 'first lease'");
    installLease();
    MGTMailboxSlot *slot = active_lease.slot;
    submit("return 'never claimed'");
    for (int frame = 0; frame < 3; ++frame) mgtCommandMailboxPump();
    assert(mgt_mailbox_state(slot) == MGT_MAILBOX_POSTED && query_calls == 0);
    /* The producer writes a SUCCESS receipt the game never produced. */
    memcpy(slot->result, "first lease", 11);
    slot->result_length = 11;
    slot->outcome = MGT_MAILBOX_SUCCESS;
    slot->status = 0;
    slot->sequence = key.sequence;
    atomic_store(&slot->control, MGT_MAILBOX_COMPLETE);
    slot->producer_pid = (uint32_t)exitedProducer();
    assert(canRetireLease(output, sizeof(output)) == INSTALL_RESTART_REQUIRED && process_tainted);
    assert(mgt_mailbox_flags(slot) & MGT_MAILBOX_POISONED_FLAG);
}

/* After completion a closed but live producer may still rewrite its slot.
 * Retirement uses the game's own record of what it completed. */
static void testProducerRewritesCompletedSlot(void) {
    char output[256];
    static const char text[] = "definite receipt";
    const uint32_t lengths[] = { 4, MGT_MAILBOX_RESULT_CAPACITY, MGT_MAILBOX_RESULT_CAPACITY + 1, UINT32_MAX };
    for (size_t index = 0; index < sizeof(lengths) / sizeof(lengths[0]); ++index) {
        freshProcess();
        MGTMailboxRdvRetainedKey key = completeAndLoseProducer("return 'definite receipt'");
        active_lease.slot->result_length = lengths[index];
        assert(canRetireLease(output, sizeof(output)) == 0 && receipt_pending && !process_tainted);
        assert(retained_receipt.length == sizeof(text) - 1);
        assert(memcmp(retained_receipt.bytes, text, sizeof(text) - 1) == 0);
        assert(retained_receipt.bytes[sizeof(text) - 1] == 0);
        installLease();
        int descriptor = privateFile();
        uint32_t length = 0;
        assert(resolve(MGT_RDV_RETAINED_READ, key, descriptor, &length) == 0);
        struct stat metadata;
        assert(fstat(descriptor, &metadata) == 0);
        assert(length == sizeof(text) - 1
               && metadata.st_size == (off_t)(sizeof(MGTMailboxRdvRetainedHeader) + length));
        close(descriptor);
    }

    /* A failure rewritten as SUCCESS stays a failure. */
    freshProcess();
    completeAndLoseProducer("error('plain failure')");
    assert(active_lease.slot->outcome == MGT_MAILBOX_ERROR);
    active_lease.slot->outcome = MGT_MAILBOX_SUCCESS;
    active_lease.slot->status = 0;
    assert(canRetireLease(output, sizeof(output)) == 0 && receipt_pending && !process_tainted);
    assert(retained_receipt.outcome == MGT_MAILBOX_ERROR && retained_receipt.status == LUA_ERRRUN);

    /* A receipt moved to another sequence is not the one the game completed. */
    freshProcess();
    completeAndLoseProducer("return 'moved receipt'");
    active_lease.slot->sequence += 1;
    assert(canRetireLease(output, sizeof(output)) == INSTALL_RESTART_REQUIRED && process_tainted);
    assert(!receipt_pending);
}

/* Only nonterminal or malformed transport is quarantined. Business proof is
 * a separate decision after the replacement worker reads the terminal bytes. */
static void testIndefiniteReceiptsTaint(void) {
    static const char *sources[] = {
        "error('MGT_OUTCOME_UNKNOWN: prefixed by Lua with its chunk position')",
        "error('MGT_OUTCOME_UNKNOWN: raised without a position', 0)",
        "return 'MGT_OUTCOME_UNKNOWN: returned as a value; do not retry'",
        "return 'action: MGT_OUTCOME_UNKNOWN: inside the text'",
        "return 'cleanup MGT_RESIDENT_RESTART_REQUIRED: inside the text'",
        "error('a plain classified Lua error')",
        "return ''",
        "return 'invalid \\xff utf-8'",
        "return 'overlong \\xc0\\x80 nul'",
    };
    char output[256];
    for (size_t index = 0; index < sizeof(sources) / sizeof(sources[0]); ++index) {
        freshProcess();
        completeAndLoseProducer(sources[index]);
        if (index < 6) {
            assert(canRetireLease(output, sizeof(output)) == 0 && receipt_pending && !process_tainted);
            assert(retained_receipt.length > 0);
        } else {
            assert(canRetireLease(output, sizeof(output)) == INSTALL_RESTART_REQUIRED);
            assert(process_tainted && !receipt_pending && retained_receipt.length == 0);
        }
    }
    /* Lua's position prefix is really there, so a prefix-only check would miss it. */
    freshProcess();
    submit("error('MGT_OUTCOME_UNKNOWN: x')"); mgtCommandMailboxPump();
    receipt(MGT_MAILBOX_ERROR, LUA_ERRRUN, output, sizeof(output));
    assert(strncmp(output, "[string ", 8) == 0 && strstr(output, "]:1: MGT_OUTCOME_UNKNOWN: x"));

    /* An unknown outcome poisons its lease and is never retained. */
    freshProcess();
    completeAndLoseProducer("return 123");
    process_tainted = 0;
    assert(canRetireLease(output, sizeof(output)) == INSTALL_RESTART_REQUIRED && process_tainted);
    assert(!receipt_pending);

    /* A poisoned lease is never retained, even with a clean receipt. */
    freshProcess();
    completeAndLoseProducer("return 'clean but poisoned'");
    mgt_mailbox_poison(active_lease.slot, active_lease.hi, active_lease.lo);
    assert(canRetireLease(output, sizeof(output)) == INSTALL_RESTART_REQUIRED && process_tainted);
    assert(!receipt_pending);

    const unsigned char clean[] = "ok";
    assert(mgtMailboxReceiptIsTerminal(MGT_MAILBOX_SUCCESS, 0, clean, 2) == 1);
    /* An empty or unreadable receipt cannot name what happened. */
    assert(mgtMailboxReceiptIsTerminal(MGT_MAILBOX_SUCCESS, 0, NULL, 0) == 0);
    assert(mgtMailboxReceiptIsTerminal(MGT_MAILBOX_SUCCESS, 0, clean, 0) == 0);
    static const char *valid_utf8[] = {
        "a\xc3\xa9", "\xe2\x82\xac", "\xed\x9f\xbf", "\xee\x80\x80",
        "\xf0\x9f\x98\x80", "\xf4\x8f\xbf\xbf", "\xc2\x80",
    };
    for (size_t index = 0; index < sizeof(valid_utf8) / sizeof(valid_utf8[0]); ++index)
        assert(mgtMailboxReceiptIsTerminal(MGT_MAILBOX_SUCCESS, 0, (const unsigned char *)valid_utf8[index],
                                           strlen(valid_utf8[index])) == 1);
    static const char *invalid_utf8[] = {
        "\xff", "\x80", "ok\xc3", "\xe2\x82", "\xc0\x80", "\xc1\xbf", "\xe0\x80\x80",
        "\xe0\x9f\xbf", "\xf0\x80\x80\x80", "\xf0\x8f\xbf\xbf", "\xed\xa0\x80",
        "\xed\xbf\xbf", "\xf4\x90\x80\x80", "\xf5\x80\x80\x80", "\xe2\x28\xa1", "\xc3\x28",
    };
    for (size_t index = 0; index < sizeof(invalid_utf8) / sizeof(invalid_utf8[0]); ++index)
        assert(mgtMailboxReceiptIsTerminal(MGT_MAILBOX_SUCCESS, 0, (const unsigned char *)invalid_utf8[index],
                                           strlen(invalid_utf8[index])) == 0);
    /* A length-bounded UTF-8 marker is retained but does not prove an effect. */
    const unsigned char hidden[] = "ok\0MGT_RESIDENT_RESTART_REQUIRED:";
    assert(mgtMailboxReceiptIsTerminal(MGT_MAILBOX_SUCCESS, 0, hidden, sizeof(hidden) - 1) == 1);
    assert(mgtMailboxReceiptIsTerminal(MGT_MAILBOX_SUCCESS, 1, clean, 2) == 0);
    assert(mgtMailboxReceiptIsTerminal(MGT_MAILBOX_UNKNOWN, 0, clean, 2) == 0);
    assert(mgtMailboxReceiptIsTerminal(MGT_MAILBOX_ERROR, 2, clean, 2) == 1);
    const unsigned char tail[] = "xxMGT_OUTCOME_UNKNOWN:";
    assert(mgtMailboxReceiptIsTerminal(MGT_MAILBOX_SUCCESS, 0, tail, sizeof(tail) - 1) == 1);
    assert(mgtMailboxReceiptIsTerminal(MGT_MAILBOX_SUCCESS, 0, tail, sizeof(tail) - 2) == 1);
}

static void testProtectedRegistryAllocation(void) {
    freshProcess();
    MailboxLease candidate = active_lease;
    candidate.lo += 1000; /* A new binary string must be allocated. */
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
    testTerminalCatalogRead();
    testRetainedReceipt();
    testClosedLeaseCannotResolve();
    testPendingRecordMeetsOtherReceipt();
    testProducerRewritesCompletedSlot();
    testIndefiniteReceiptsTaint();
    testProtectedRegistryAllocation();
    free(active_lease.slot); active_lease.slot = NULL;
    lua_close(fixture_state); fixture_state = NULL;
    puts("mailbox_runtime_ok: idle/main-thread/clock, actual queue/execution timing, exactly-once claim, Lua stack/errors/bounds, registry generation/OOM, producer death, unacknowledged lease, retained receipt proof/reject/taint/closed lease/foreign receipt/rewritten slot/UTF-8");
    return 0;
}
