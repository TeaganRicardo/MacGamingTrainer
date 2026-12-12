/* Owned child: run only the offline resident fixture, not an installed game.
 * The standard native pump and Swift worker exchange real slots and receipts. */
#include "MailboxExports.h"
#include <lua.h>
#include <lauxlib.h>
#include <lualib.h>
#include <string.h>

#define MGT_MAILBOX_IMAGE_NAME "OwnedH2"
#define MGT_MAILBOX_RENDEZVOUS_ENABLED 1
#define MGT_SUPPORTED_GAME_UUID_BYTES 1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16

typedef struct {
    MGTMailboxSlot *slot;
    lua_State *state;
    uint64_t hi, lo;
} MailboxLease;
#include "MailboxConsumer.h"

static lua_State *state;
static const char *scenario;
static int mgtMailboxIsReady(void) { return 1; }
static int mgtMailboxStatusProvesUnevaluated(int32_t status) { return status == -1000; }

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
    return mgtMailboxFinishInstallWithWake(&candidate, wake_fd, 0);
}

#include "MailboxRendezvous.h"

static void mgtMailboxExecute(MailboxLease *lease, const MGTMailboxRequest *req, uint64_t started) {
    lua_State *L = lease->state;
    int second = req->sequence == 2;
    if (second && !strcmp(scenario, "changed"))
        luaL_dostring(L, "__MacGamingTrainerV1.traitInventoryGeneration = 'other'");
    if (second && !strcmp(scenario, "tray"))
        luaL_dostring(L, "ActiveScreens={TraitTrayScreen={}};thread=function(f,x) f(x) end;"
                      "TraitTrayScreenClose=function() ActiveScreens.TraitTrayScreen=nil end");
    if (second && !strcmp(scenario, "receipt"))
        luaL_dostring(L, "local m=__MacGamingTrainerV1;local encode=m.encodeObservation;"
                      "m.encodeObservation=function(r) m.encodeObservation=encode;"
                      "return encode({requestId=r.requestId,actionOutcome=r.actionOutcome,applied=r.applied,"
                      "lastAction=r.lastAction,duplicate=r.duplicate,__trainerActionObservationError='lost view'}) end");
    if (second && !strcmp(scenario, "mismatch"))
        luaL_dostring(L, "local m=__MacGamingTrainerV1;local encode=m.encodeObservation;"
                      "m.encodeObservation=function(r) r.requestId='other'; return encode(r) end");
    int status = luaL_loadbufferx(L, (const char *)req->source, req->length, "owned-reads", "t");
    if (!status) {
        /* Fixture operations can see resident calls only; no ambient file or process APIs. */
        lua_newtable(L);
        const char *names[] = { "__MacGamingTrainerV1", "ActiveScreens", "error", "type", "thread", "TraitTrayScreenClose" };
        for (size_t i = 0; i < sizeof(names) / sizeof(names[0]); ++i) {
            lua_getglobal(L, names[i]);
            lua_setfield(L, -2, names[i]);
        }
        lua_setupvalue(L, -2, 1);
        status = lua_pcall(L, 0, 1, 0);
    }
    size_t length = 0;
    const char *reply = lua_tolstring(L, -1, &length);
    printf("executed:%llu\n", (unsigned long long)req->sequence);
    fflush(stdout);
    if (second && !strcmp(scenario, "unknown"))
        finishRequest(lease, req, MGT_MAILBOX_UNKNOWN, 0, "lost action", 11, started);
    else
        finishRequest(lease, req, status ? MGT_MAILBOX_ERROR : MGT_MAILBOX_SUCCESS,
                      status, reply, length, started);
    lua_pop(L, 1);
}

int runOwned(const char *setup, const char *directory, const char *mode) {
    state = luaL_newstate();
    luaL_openlibs(state);
    if (luaL_dofile(state, setup) != LUA_OK) {
        fprintf(stderr, "%s\n", lua_tostring(state, -1));
        return 2;
    }
    scenario = mode;
    char path[108], error[512] = {0};
    snprintf(path, sizeof(path), "%s/mgt-r-ownedh2-%d.sock", directory, getpid());
    if (mgtRdvStart(path, error, sizeof(error))) {
        fprintf(stderr, "fixture start: %s\n", error);
        return 3;
    }
    puts("ready");
    fflush(stdout);
    while (1) {
        if (atomic_load(&mgt_rdv_pending)) mgtRdvDrainMainThread();
        if (active_lease.slot != NULL) {
            uint64_t n = atomic_load(&active_lease.slot->completed_count);
            /* Keep an unclaimed post pending until the producer cancels it. */
            if (!(n == 0 && !strcmp(mode, "stopped")) && !(n == 1 && !strcmp(mode, "expired")))
                mgtCommandMailboxPump();
        }
        usleep(500);
    }
}
