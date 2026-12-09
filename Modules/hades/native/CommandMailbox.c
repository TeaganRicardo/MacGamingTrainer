/* Hades I command transport: the x86_64 game-side hook and Lua payload around
 * the Core mailbox (Native/CommandMailbox). Protocol entry points are compiled
 * for both arm64 (producer) and x86_64 (target consumer under Rosetta 2), so
 * every shared-memory transition uses the same C11 ABI. The target hook
 * replaces sgg::HadesApp::Update(float) via its writable __DATA vtable slot
 * with zero __TEXT patching. */
#if !defined(__APPLE__) && !defined(_POSIX_C_SOURCE)
#define _POSIX_C_SOURCE 200809L
#endif
#include "MailboxExports.h"
#include "SupportedBuildIdentity.h"

#if defined(MGT_MAILBOX_RUNTIME_TEST) || (defined(__APPLE__) && defined(__x86_64__) && !defined(MGT_MAILBOX_PORTABLE_TEST))
#if !defined(MGT_MAILBOX_RUNTIME_TEST) && defined(__APPLE__) && defined(__x86_64__) && !defined(MGT_MAILBOX_PORTABLE_TEST)
#include <dlfcn.h>
#define MGT_MAILBOX_RENDEZVOUS_ENABLED 1
#endif
typedef struct lua_State lua_State;
typedef int (*LuaCFunction)(lua_State *);

/* Exact Lua 5.2 API and supported x86_64 Game.macOS image. */
#define LUA_APIS(X) \
    X(int, gettop, (lua_State *), 0x27ad, "554889e5488b4710488b4f20482b0148") \
    X(void, settop, (lua_State *, int), 0x27c6, "554889e585f67836488b4710488b4f20") \
    X(int, checkstack, (lua_State *, int), 0x2634, "554889e54157415653508975e4488b47") \
    X(int, type, (lua_State *, int), 0x2a08, "554889e5e84afeffff483b05085a5200") \
    X(const char *, tolstring, (lua_State *, int, size_t *), 0x2cdd, "554889e54157415653504989d64189f7") \
    X(const char *, pushlstring, (lua_State *, const char *, size_t), 0x2efd, "554889e54157415653504989d64989f7") \
    X(void, pushcclosure, (lua_State *, LuaCFunction, int), 0x30d0, "554889e54157415653504989f74889fb") \
    X(void, pushlightuserdata, (lua_State *, void *), 0x3190, "554889e5488b4710488930c740080200") \
    X(void, rawget, (lua_State *, int), 0x32ca, "554889e553504889fbe883f5ffff488b") \
    X(void, rawset, (lua_State *, int), 0x356d, "554889e54157415653504989ffe8dcf2") \
    X(int, loadbufferx, (lua_State *, const char *, size_t, const char *, const char *), 0x191e1, "554889e54883ec10488d45f048893048") \
    X(int, pcallk, (lua_State *, int, int, int, int, LuaCFunction), 0x37e8, "554889e54157415641554154534883ec")

#define DECLARE_API(result, name, arguments, rva, prefix) result (*name) arguments;
typedef struct {
    LUA_APIS(DECLARE_API)
} LuaAPI;
#undef DECLARE_API

enum {
    GENERATION_CHANGED = -1000,
    STACK_UNAVAILABLE = -1001,
    LUA_REGISTRY = -1001000,
    LUA_STRING = 4
};

#define HADES_APP_UPDATE_RVA ((uintptr_t)UINT64_C(0x0c4b80))
#define HADES_APP_VTABLE_RVA ((uintptr_t)UINT64_C(0x52e2c8))
#define HADES_APP_UPDATE_VSLOT_RVA ((uintptr_t)UINT64_C(0x52e2f8))
#define LUA_INTERFACE_RVA ((uintptr_t)UINT64_C(0x5430a8))
#define HADES_APP_UPDATE_PREFIX "554889e54157415641554154534883ec"

typedef struct {
    MGTMailboxSlot *slot;
    lua_State *state;
    uint64_t hi, lo;
} MailboxLease;

static LuaAPI lua;
static uintptr_t image_base;
static MailboxLease *installing_lease;
#if !defined(MGT_MAILBOX_RUNTIME_TEST)
typedef void (*HadesAppUpdateFn)(void *self, float delta_time);
static HadesAppUpdateFn original_hades_app_update;
static _Atomic int hook_installed;
#endif
static char registry_key;

#define MGT_MAILBOX_IMAGE_NAME "Hades"
#include "MailboxConsumer.h"

#if !defined(MGT_MAILBOX_RUNTIME_TEST)
static void mgtHadesAppUpdateHook(void *self, float delta_time) {
    mgtCommandMailboxPump();
    if (original_hades_app_update != NULL) {
        original_hades_app_update(self, delta_time);
    }
}
#endif

#if !defined(MGT_MAILBOX_RUNTIME_TEST)
static int verifyImage(uintptr_t base, char *output, size_t capacity) {
    uintptr_t max_rva = LUA_INTERFACE_RVA > HADES_APP_UPDATE_VSLOT_RVA
        ? LUA_INTERFACE_RVA : HADES_APP_UPDATE_VSLOT_RVA;
    static const uint8_t expected_uuid[16] = { MGT_SUPPORTED_GAME_UUID_BYTES };
    int verified = mgtMailboxVerifyImage(base, UINT32_C(0x01000007), max_rva, expected_uuid,
                                         "Mailbox requires " MGT_SUPPORTED_GAME_DESCRIPTION, output, capacity);
    if (verified != 0) return verified;
    LuaAPI candidate;
#define RESOLVE_API(result, name, arguments, rva, prefix) \
    if (!prefixMatches(base + rva, prefix)) \
        return failure(output, capacity, INSTALL_FAILURE, "Hades Lua binding mismatch: " #name); \
    candidate.name = (result (*) arguments)(base + rva);
    LUA_APIS(RESOLVE_API)
#undef RESOLVE_API
    if (!prefixMatches(base + HADES_APP_UPDATE_RVA, HADES_APP_UPDATE_PREFIX))
        return failure(output, capacity, INSTALL_FAILURE, "HadesApp::Update entry prologue mismatch");
    uintptr_t current_vslot = 0;
    if (!readSelf(base + HADES_APP_UPDATE_VSLOT_RVA, &current_vslot, sizeof(current_vslot)))
        return failure(output, capacity, INSTALL_FAILURE, "Cannot read HadesApp::Update vtable slot");
    if (atomic_load_explicit(&hook_installed, memory_order_acquire)) {
        if (base != image_base || current_vslot != (uintptr_t)mgtHadesAppUpdateHook)
            return failure(output, capacity, INSTALL_RESTART_REQUIRED, "Existing mailbox hook has changed");
    } else if (current_vslot != base + HADES_APP_UPDATE_RVA) {
        return failure(output, capacity, INSTALL_RESTART_REQUIRED,
                       "HadesApp::Update vtable slot is already modified or incompatible with this mailbox");
    }
    lua = candidate;
    return 0;
}

/* Installation runs only at a verified main-thread debugger boundary with all
 * other threads stopped. Updates only the writable __DATA vtable slot. */
static int installHook(uintptr_t base, char *output, size_t capacity) {
    if (atomic_load_explicit(&hook_installed, memory_order_acquire)) return 0;
    uintptr_t vslot = base + HADES_APP_UPDATE_VSLOT_RVA;
    if ((vslot % sizeof(uintptr_t)) != 0)
        return failure(output, capacity, INSTALL_FAILURE, "Unaligned HadesApp::Update vtable slot");
    mach_vm_address_t region = vslot;
    mach_vm_size_t region_size = 0;
    vm_region_basic_info_data_64_t info;
    mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t object = MACH_PORT_NULL;
    kern_return_t result = mach_vm_region(mach_task_self(), &region, &region_size,
        VM_REGION_BASIC_INFO_64, (vm_region_info_t)&info, &count, &object);
    if (object != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), object);
    if (result != KERN_SUCCESS || region > vslot || region_size < sizeof(uintptr_t)
        || vslot - region > region_size - sizeof(uintptr_t)
        || (info.protection & VM_PROT_EXECUTE))
        return failure(output, capacity, INSTALL_FAILURE, "Cannot identify writable HadesApp vtable memory");
    int changed_protection = 0;
    mach_vm_address_t page = vslot & ~((mach_vm_address_t)vm_page_size - 1);
    if (vslot + sizeof(uintptr_t) > page + vm_page_size)
        return failure(output, capacity, INSTALL_FAILURE, "Unsupported HadesApp vtable page boundary");
    if (!(info.protection & VM_PROT_WRITE)) {
        result = mach_vm_protect(mach_task_self(), page, vm_page_size, FALSE,
                                 info.protection | VM_PROT_WRITE);
        if (result != KERN_SUCCESS)
            return failure(output, capacity, INSTALL_FAILURE, "Cannot prepare writable HadesApp vtable page");
        changed_protection = 1;
    }
    original_hades_app_update = (HadesAppUpdateFn)(base + HADES_APP_UPDATE_RVA);
    atomic_store_explicit((_Atomic uintptr_t *)vslot, (uintptr_t)mgtHadesAppUpdateHook, memory_order_release);
    if (changed_protection) {
        result = mach_vm_protect(mach_task_self(), page, vm_page_size, FALSE, info.protection);
        if (result != KERN_SUCCESS) {
            process_tainted = 1;
            return failure(output, capacity, INSTALL_RESTART_REQUIRED,
                           "Cannot restore HadesApp vtable page protection after installing mailbox hook");
        }
    }
    image_base = base;
    atomic_store_explicit(&hook_installed, 1, memory_order_release);
    return 0;
}
#endif

/* A changed Lua generation or missing stack capacity proves a Hades request
 * never ran. */
static int mgtMailboxStatusProvesUnevaluated(int32_t status) {
    return status == GENERATION_CHANGED || status == STACK_UNAVAILABLE;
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
    if (!lua.checkstack(state, 8)) result = STACK_UNAVAILABLE;
    else {
        lua.pushcclosure(state, writeRegistryToken, 0);
        result = lua.pcallk(state, 0, 0, 0, 0, NULL);
    }
    lua.settop(state, top);
    installing_lease = NULL;
    return result;
}

static int generationMatches(const MailboxLease *lease) {
    lua_State *current = *(lua_State *volatile *)(image_base + LUA_INTERFACE_RVA);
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

/* Run one claimed request through Lua. The receipt is the chunk's string
 * result; anything else leaves the outcome unknown. */
static void mgtMailboxExecute(MailboxLease *lease, const MGTMailboxRequest *request, uint64_t started) {
    MGTMailboxSlot *slot = lease->slot;
    lua_State *current = *(lua_State *volatile *)(image_base + LUA_INTERFACE_RVA);
    if (current != lease->state || current == NULL) {
        const char *message = "Lua generation changed before command execution";
        finishRequest(lease, request, MGT_MAILBOX_ERROR, GENERATION_CHANGED,
                      message, strlen(message), started);
        mgt_mailbox_close(slot, lease->hi, lease->lo);
        return;
    }
    if (!lua.checkstack(current, 8)) {
        const char *message = "Lua stack capacity is unavailable before command execution";
        finishRequest(lease, request, MGT_MAILBOX_ERROR, STACK_UNAVAILABLE,
                      message, strlen(message), started);
        return;
    }
    if (!generationMatches(lease)) {
        const char *message = "Lua registry generation changed before command execution";
        finishRequest(lease, request, MGT_MAILBOX_ERROR, GENERATION_CHANGED,
                      message, strlen(message), started);
        mgt_mailbox_close(slot, lease->hi, lease->lo);
        return;
    }
    int top = lua.gettop(current);
    int status = lua.loadbufferx(current, (const char *)request->source, request->length,
                                 "MacGamingTrainer.Hades", NULL);
    if (status == 0) status = lua.pcallk(current, 0, 1, 0, 0, NULL);
    uint32_t outcome = status == 0 ? MGT_MAILBOX_SUCCESS : MGT_MAILBOX_ERROR;
    const char *result = "";
    size_t length = 0;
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
static void mgtMailboxExpectedGameUuid(uint8_t out_uuid[16]) {
    static const uint8_t expected[16] = { MGT_SUPPORTED_GAME_UUID_BYTES };
    memcpy(out_uuid, expected, sizeof(expected));
}

static int mgtMailboxIsReady(void) {
    if (atomic_load_explicit(&hook_installed, memory_order_acquire) == 0 || image_base == 0) return 0;
    lua_State *current = NULL;
    return readSelf(image_base + LUA_INTERFACE_RVA, &current, sizeof(current)) && current != NULL;
}

static int mgtMailboxRendezvousInstallSlot(int slot_fd, int wake_fd, uint64_t hi, uint64_t lo,
                                           uint32_t producer_pid, char *output, size_t capacity) {
    int result = mgtMailboxBeginInstall(output, capacity);
    if (result != 0) goto close_fds;
    uintptr_t base = image_base;
    result = verifyImage(base, output, capacity);
    if (result != 0) goto close_fds;
    lua_State *current = NULL;
    if (!readSelf(base + LUA_INTERFACE_RVA, &current, sizeof(current)) || current == NULL) {
        result = failure(output, capacity, -3, "LuaInterface is not yet initialized");
        goto close_fds;
    }
    MGTMailboxSlot *slot = NULL;
    result = mgtMailboxMapSlotFd(slot_fd, hi, lo, producer_pid, &slot, output, capacity);
    slot_fd = -1;
    if (result != 0) goto close_fds;
    MailboxLease candidate = { slot, current, hi, lo };
    installing = 1;
    result = bindGeneration(&candidate);
    if (result == 0) {
        if (mgt_mailbox_monotonic_ns() == 0)
            result = failure(output, capacity, INSTALL_FAILURE, "Cannot read mailbox monotonic clock");
    } else result = failure(output, capacity, INSTALL_FAILURE, "Cannot bind mailbox Lua registry generation");
    return mgtMailboxFinishInstallWithWake(&candidate, wake_fd, result);

close_fds:
    if (slot_fd >= 0) close(slot_fd);
    if (wake_fd >= 0) close(wake_fd);
    return result;
}

#include "MailboxRendezvous.h"

EXPORT int MGTCommandMailboxInstall(void *state_pointer, uintptr_t base, const char *path,
                                    uint64_t hi, uint64_t lo, volatile unsigned char *phase,
                                    char *output, size_t capacity) {
    int result = mgtMailboxBeginInstall(output, capacity);
    if (result != 0) return result;
    result = verifyImage(base, output, capacity);
    if (result != 0) return result;
    lua_State *current = NULL;
    if (state_pointer == NULL || !readSelf(base + LUA_INTERFACE_RVA, &current, sizeof(current))
        || current != state_pointer)
        return failure(output, capacity, INSTALL_FAILURE, "LuaInterface changed before mailbox installation");
    MGTMailboxSlot *slot = NULL;
    result = mgtMailboxMapSlot(path, hi, lo, &slot, output, capacity);
    if (result != 0) return result;
    MailboxLease candidate = { slot, current, hi, lo };
    installing = 1;
    if (phase != NULL) *phase = 1;
    result = bindGeneration(&candidate);
    if (phase != NULL) *phase = 2;
    if (result == 0) {
        if (mgt_mailbox_monotonic_ns() == 0)
            result = failure(output, capacity, INSTALL_FAILURE, "Cannot read mailbox monotonic clock");
        else result = installHook(base, output, capacity);
    } else result = failure(output, capacity, INSTALL_FAILURE, "Cannot bind mailbox Lua registry generation");
    return mgtMailboxFinishInstall(&candidate, result);
}

EXPORT int MGTCommandMailboxBootstrap(uintptr_t base, const char *socket_path, char *output, size_t capacity) {
    int result = mgtMailboxBeginInstall(output, capacity);
    if (result != 0) return result;
    result = verifyImage(base, output, capacity);
    if (result != 0) return result;
    if (mgt_mailbox_monotonic_ns() == 0)
        return failure(output, capacity, INSTALL_FAILURE, "Cannot read mailbox monotonic clock");
    result = installHook(base, output, capacity);
    if (result != 0) return result;
    if (socket_path != NULL && socket_path[0] != 0) {
        int started = mgtRdvStart(socket_path, output, capacity);
        // The hook is installed; only the optional channel is unavailable.
        return started == 0 ? 0 : -3;
    }
    return 0;
}

#endif
#endif
