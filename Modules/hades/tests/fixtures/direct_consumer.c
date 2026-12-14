/* Disposable Lua 5.2 process. Use the actual Core rendezvous, descriptor
 * transfer, claim, completion and wake path with a synthetic Hades world. */
#include "MailboxExports.h"
#include <lua.h>
#include <lauxlib.h>
#include <lualib.h>
#include <mach-o/dyld.h>

#define MGT_MAILBOX_IMAGE_NAME "OwnedHades"
#define MGT_MAILBOX_RENDEZVOUS_ENABLED 1

typedef struct {
    MGTMailboxSlot *slot;
    lua_State *state;
    uint64_t hi, lo;
} MailboxLease;
#include "MailboxConsumer.h"

static lua_State *state;
static unsigned delivered;
static int mgtMailboxIsReady(void) { return state != NULL; }
static int mgtMailboxStatusProvesUnevaluated(int32_t status) { return status == -1000 || status == -1001; }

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

static void mgtMailboxExecute(MailboxLease *lease, const MGTMailboxRequest *request, uint64_t started) {
    if (access("generation", F_OK) == 0 || access("stack", F_OK) == 0) {
        int status = access("generation", F_OK) == 0 ? -1000 : -1001;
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
    if (access("stale", F_OK) == 0)
        luaL_dostring(state, "local m=MacGamingTrainerHades; m.revision=m.saved");
    size_t length = 0;
    const char *reply = lua_tolstring(state, -1, &length);
    if (status) fprintf(stderr, "fixture: %s\n", reply);
    printf("delivered %u\n", ++delivered);
    if (access("lose", F_OK) == 0)
        finishRequest(lease, request, MGT_MAILBOX_UNKNOWN, 0, "lost", 4, started);
    else
        finishRequest(lease, request, status ? MGT_MAILBOX_ERROR : MGT_MAILBOX_SUCCESS, status, reply, length, started);
    lua_pop(state, 1);
}

static void frame(void) {
    if (access("done", F_OK) == 0) {
        printf("done %u\n", delivered);
        exit(0);
    }
    if (atomic_load(&mgt_rdv_pending)) mgtRdvDrainMainThread();
    if (active_lease.slot) mgtCommandMailboxPump();
}

/* The shipping entry point and signature, called by the candidate. */
EXPORT int MGTCommandMailboxBootstrap(uintptr_t base, const char *socket_path, char *output, size_t capacity) {
    void (**hook)(void) = dlsym(RTLD_MAIN_ONLY, "mailbox_frame");
    if (base != (uintptr_t)_dyld_get_image_header(0) || !hook || !pthread_main_np()
        || access("refuse", F_OK) == 0) return INSTALL_FAILURE;
    if (access("crash", F_OK) == 0) *(volatile int *)8 = 0;
    while (access("hang", F_OK) == 0) usleep(1000);
    state = luaL_newstate();
    luaL_openlibs(state);
    /* No file, module-loading or process APIs in the disposable game state. */
    if (luaL_dofile(state, "setup.lua") != LUA_OK
        || luaL_dostring(state, "io=nil; os=nil; require=nil; package=nil; debug=nil; dofile=nil; loadfile=nil")) {
        fprintf(stderr, "%s\n", lua_tostring(state, -1));
        return INSTALL_FAILURE;
    }
    int status = mgtRdvStart(socket_path, output, capacity);
    if (status == 0) *hook = frame;
    return status;
}
