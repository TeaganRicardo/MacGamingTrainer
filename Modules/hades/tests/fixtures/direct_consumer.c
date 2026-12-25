/* Disposable Lua 5.2 process. Use the actual Core rendezvous, descriptor
 * transfer, claim, completion and wake path with a synthetic Hades world. */
#include "MailboxExports.h"
#include <lua.h>
#include <lauxlib.h>
#include <lualib.h>
#include <mach-o/dyld.h>

#define MGT_MAILBOX_IMAGE_NAME "OwnedHades"
#define MGT_MAILBOX_RENDEZVOUS_ENABLED 1
#define MGT_MAILBOX_HAS_CONTROL 1
#define MGT_MAILBOX_RETAINS_RECEIPT 1
#include "MailboxRendezvousProtocol.h"

typedef struct {
    MGTMailboxSlot *slot;
    lua_State *state;
    uint64_t hi, lo;
} MailboxLease;
#include "MailboxConsumer.h"

static lua_State *state;
static unsigned delivered, clock_reads;
static uint64_t observed_hi, observed_lo;
static int loadWorld(void);
static int changed;
static int mgtMailboxIsReady(void) { return state != NULL && access("clock-wait", F_OK) != 0; }
static int mgtMailboxStatusProvesUnevaluated(int32_t status) { return status == -1000 || status == -1001; }
static int mgtMailboxReceiptIsDefinite(uint32_t outcome, int32_t status, const unsigned char *result, size_t length) {
    return outcome == MGT_MAILBOX_SUCCESS && status == 0 && result != NULL && length > 0;
}

static int mgtMailboxRendezvousInstallSlot(int slot_fd, int wake_fd, uint64_t hi, uint64_t lo,
                                          uint32_t pid, char *output, size_t size) {
    int rc = mgtMailboxBeginInstall(output, size);
    MGTMailboxSlot *slot = NULL;
    if (rc) close(slot_fd);
    else rc = mgtMailboxMapSlotFd(slot_fd, hi, lo, pid, &slot, output, size);
    if (rc) {
        close(wake_fd);
        return rc;
    }
    MailboxLease candidate = { slot, state, hi, lo };
    installing = 1;
    changed = 0;
    return mgtMailboxFinishRendezvousInstall(&candidate, wake_fd, 0, pid);
}

/* Synthetic scalar. Check single-lease ownership on reads, writes and ACKs. */
static float speed = 1;
static uint32_t pending_speed, next_speed;
static int mgtMailboxRendezvousControl(uint32_t op, uint32_t flags, const uint8_t *payload,
                                       uint32_t length, uint32_t *value, double *number,
                                       char *diag, size_t capacity) {
    (void)payload; (void)diag; (void)capacity;
    if (flags || !delivered || active_lease.hi != observed_hi ||
        active_lease.lo != observed_lo || mgt_mailbox_state(active_lease.slot) != MGT_MAILBOX_IDLE) abort();
    if (op == 4) {
        uint32_t seq;
        if (length != sizeof(seq)) abort();
        memcpy(&seq, payload, sizeof(seq));
        if (!pending_speed || pending_speed != seq) abort();
        pending_speed = 0;
        return MGT_RDV_OK;
    }
    if (pending_speed) abort();
    if (op == 2) {
        if (length != sizeof(speed)) abort();
        memcpy(&speed, payload, sizeof(speed));
        *number = speed;
        *value = pending_speed = ++next_speed;
        if (access("clock-writes", F_OK) == 0) printf("speed %g\n", speed);
        return MGT_RDV_OK;
    }
    if (length) abort();
    if (op == 3) {
        *number = speed = 1;
        return MGT_RDV_OK;
    }
    if (op != 1) abort();
    ++clock_reads;
    *number = access("clock-invalid", F_OK) == 0 ? 11.0 : speed;
    if (access("clock-verify", F_OK) == 0) {
        *value = 3; /* Verification failed despite a plausible number. */
        return MGT_RDV_FAILURE;
    }
    if (access("clock-code", F_OK) == 0) *value = 3; /* Contradictory OK. */
    return MGT_RDV_OK;
}

#include "MailboxRendezvous.h"

/* Finish a command only once the test has killed the worker that sent it. */
static void holdForLostWorker(void) {
    if (access("hold", F_OK) != 0) return;
    printf("holding\n");
    while (access("hold", F_OK) == 0) usleep(1000);
}

static void mgtMailboxExecute(MailboxLease *lease, const MGTMailboxRequest *request, uint64_t started) {
    if (changed || access("generation", F_OK) == 0 || access("stack", F_OK) == 0) {
        int status = changed || access("generation", F_OK) == 0 ? -1000 : -1001;
        printf("declined %d\n", status);
        finishRequest(lease, request, MGT_MAILBOX_ERROR, status, "not evaluated", 13, started);
        if (status == -1000) mgt_mailbox_close(lease->slot, lease->hi, lease->lo);
        return;
    }
    if (access("stale", F_OK) == 0)
        luaL_dostring(state, "local m=MacGamingTrainerHades; m.saved=m.revision; m.revision='stale'");
    int status = luaL_loadbufferx(state, (const char *)request->source, request->length, "owned", "t");
    if (!status) status = lua_pcall(state, 0, 1, 0);
    if (!status && luaL_dostring(state, "assert(MacGamingTrainerHades.worldDefinitionsIdentity==expectedIdentity)")) status = 1;
    /* Assert effects in the resident itself, before releasing a Disconnect.
     * The Host's detached projection is not evidence that the game reset. */
    if (!status && memmem(request->source, request->length, "runtime.disable_all(", sizeof("runtime.disable_all(") - 1) &&
        luaL_dostring(state, "local s=MacGamingTrainerHades.status(); "
            "assert(not s.invincible and not s.healthLocked and not s.moneyLocked and not s.rerollsLocked); "
            "assert(next(s.resourceLocks)==nil and not s.features.invincibility and s.features.damageMultiplier==1)")) status = 1;
    if (access("stale", F_OK) == 0)
        luaL_dostring(state, "local m=MacGamingTrainerHades; m.revision=m.saved");
    size_t length = 0;
    const char *reply = lua_tolstring(state, -1, &length);
    if (status) fprintf(stderr, "fixture: %s\n", reply);
    observed_hi = lease->hi;
    observed_lo = lease->lo;
    printf("delivered %u\n", ++delivered);
    holdForLostWorker();
    if (access("lose", F_OK) == 0)
        finishRequest(lease, request, MGT_MAILBOX_UNKNOWN, 0, "lost", 4, started);
    else
        finishRequest(lease, request, status ? MGT_MAILBOX_ERROR : MGT_MAILBOX_SUCCESS, status, reply, length, started);
    lua_pop(state, 1);
}

static void frame(void) {
    if (unlink("reload") == 0) {
        lua_close(state);
        if (loadWorld() != 0) abort();
        changed = 1;
        printf("reloaded\n");
    }
    if (access("done", F_OK) == 0) {
        printf("clock %u\n", clock_reads);
        printf("done %u\n", delivered);
        exit(0);
    }
    if (atomic_load(&mgt_rdv_pending)) mgtRdvDrainMainThread();
    if (active_lease.slot) mgtCommandMailboxPump();
}

static int loadWorld(void) {
    state = luaL_newstate();
    luaL_openlibs(state);
    /* No file, module-loading or process APIs in the disposable game state. */
    if (luaL_dofile(state, "setup.lua") != LUA_OK
        || luaL_dostring(state, "io=nil; os=nil; require=nil; package=nil; debug=nil; dofile=nil; loadfile=nil")) {
        fprintf(stderr, "%s\n", lua_tostring(state, -1));
        return INSTALL_FAILURE;
    }
    return 0;
}

/* The shipping entry point and signature, called by the candidate. */
EXPORT int MGTCommandMailboxBootstrap(uintptr_t base, const char *socket_path, char *output, size_t capacity) {
    void (**hook)(void) = dlsym(RTLD_MAIN_ONLY, "mailbox_frame");
    if (base != (uintptr_t)_dyld_get_image_header(0) || !hook || !pthread_main_np()
        || access("refuse", F_OK) == 0) return INSTALL_FAILURE;
    if (access("crash", F_OK) == 0) *(volatile int *)8 = 0;
    while (access("hang", F_OK) == 0) usleep(1000);
    if (loadWorld() != 0) return INSTALL_FAILURE;
    int status = mgtRdvStart(socket_path, output, capacity);
    if (status == 0) *hook = frame;
    return status;
}
