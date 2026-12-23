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
#include <math.h>
#if !defined(MGT_MAILBOX_RUNTIME_TEST) && defined(__APPLE__) && defined(__x86_64__) && !defined(MGT_MAILBOX_PORTABLE_TEST)
#include <dlfcn.h>
#include <sys/event.h>
#define MGT_MAILBOX_RENDEZVOUS_ENABLED 1
#define MGT_MAILBOX_HAS_CONTROL 1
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
/* Engine clock symbols from runtime/symbols.json for this supported image. */
#define APP_INSTANCE_RVA ((uintptr_t)UINT64_C(0x2281ca8))
#define AUTO_RESET_TIME_SCALE_RVA ((uintptr_t)UINT64_C(0x22813c4))
#define NO_FIXED_STEP_RVA ((uintptr_t)UINT64_C(0x1b4aeb4))
#define APP_USE_FIXED_STEP_OFFSET ((uintptr_t)0x1A)
#define APP_ACCUMULATOR_OFFSET ((uintptr_t)0x90)
#define APP_TIME_SCALE_OFFSET ((uintptr_t)0x94)
#define H1_FIXED_STEP_MAXIMUM 5.0f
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
/* A successful Lua receipt can be proven by a new worker's journal. */
#define MGT_MAILBOX_RETAINS_RECEIPT 1
#include "MailboxConsumer.h"

#if !defined(MGT_MAILBOX_RUNTIME_TEST)
static void mgtHadesCheckExitedClockOwner(void);

static void mgtHadesAppUpdateHook(void *self, float delta_time) {
    if (pthread_main_np()) mgtHadesCheckExitedClockOwner();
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

/* Installation runs only at a verified main-thread debugger boundary. Other
 * threads may run; only the main thread uses this writable __DATA vtable slot. */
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

static int containsMarker(const unsigned char *bytes, size_t length, const char *marker) {
    size_t size = strlen(marker);
    for (size_t offset = 0; length >= size && offset <= length - size; ++offset)
        if (memcmp(bytes + offset, marker, size) == 0) return 1;
    return 0;
}

/* Strict UTF-8 (RFC 3629), as the worker decodes a live receipt: no overlong
 * forms, surrogates, code points past U+10FFFF or truncated sequences. */
static int isStrictUtf8(const unsigned char *bytes, size_t length) {
    size_t index = 0;
    while (index < length) {
        unsigned char lead = bytes[index];
        if (lead < 0x80) { ++index; continue; }
        size_t extra;
        unsigned char low = 0x80, high = 0xbf;
        if (lead >= 0xc2 && lead <= 0xdf) extra = 1;
        else if (lead >= 0xe0 && lead <= 0xef) {
            extra = 2;
            if (lead == 0xe0) low = 0xa0;       /* overlong */
            else if (lead == 0xed) high = 0x9f; /* surrogates */
        } else if (lead >= 0xf0 && lead <= 0xf4) {
            extra = 3;
            if (lead == 0xf0) low = 0x90;       /* overlong */
            else if (lead == 0xf4) high = 0x8f; /* past U+10FFFF */
        } else return 0;
        if (length - index <= extra || bytes[index + 1] < low || bytes[index + 1] > high) return 0;
        for (size_t next = 2; next <= extra; ++next)
            if ((bytes[index + next] & 0xc0) != 0x80) return 0;
        index += extra + 1;
    }
    return 1;
}

/* Only a clean, nonempty UTF-8 Lua string receipt without unknown or
 * restart-required markers is definite for reconnect proof. */
static int mgtMailboxReceiptIsDefinite(uint32_t outcome, int32_t status,
                                       const unsigned char *result, size_t length) {
    return outcome == MGT_MAILBOX_SUCCESS && status == 0
        && result != NULL && length > 0 && isStrictUtf8(result, length)
        && !containsMarker(result, length, "hades.error.outcomeUnknown")
        && !containsMarker(result, length, "hades.error.restartRequired")
        && !containsMarker(result, length, "MGT_OUTCOME_UNKNOWN:")
        && !containsMarker(result, length, "MGT_RESIDENT_RESTART_REQUIRED:");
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
    return mgtMailboxFinishRendezvousInstall(&candidate, wake_fd, result, producer_pid);

close_fds:
    if (slot_fd >= 0) close(slot_fd);
    if (wake_fd >= 0) close(wake_fd);
    return result;
}

enum {
    MGT_H1_TS_CURRENT = 1u,
    MGT_H1_TS_SET = 2u,
    MGT_H1_TS_RESET = 3u,
    MGT_H1_TS_ACK_SPEED = 4u
};

enum {
    H1_TS_RES_OK = 0u,
    H1_TS_RES_INCOMPATIBLE = 1u,
    H1_TS_RES_RUNTIME_NOT_READY = 2u,
    H1_TS_RES_VERIFY_FAILED = 3u,
    H1_TS_RES_OUTCOME_UNKNOWN = 4u,
    H1_TS_RES_INVALID_VALUE = 5u,
    H1_TS_RES_TAINTED = 6u
};

static float normalizeH1Speed(float value) {
    return value == 0.0f ? 0.0f : value;
}

static int writeSelfChecked(uintptr_t address, const void *source, size_t size) {
    if (address == 0 || address > UINTPTR_MAX - size) return 0;
    return mach_vm_write(mach_task_self(), address, (vm_offset_t)source, (mach_msg_type_number_t)size)
        == KERN_SUCCESS;
}

/* Only a speed receipt durably acknowledged by its producer authorizes
 * cleanup on that process's exit. The one-shot kernel watch identifies the
 * original process even after its numeric PID is reused. */
static struct {
    int exit_watch;
    uint32_t pid;
    uint64_t hi;
    uint64_t lo;
    uint64_t next_check;
    uint32_t pending_receipt;
    int acknowledged;
} h1_clock_owner = { .exit_watch = -1 };
static uint32_t h1_clock_receipt;

static void releaseH1ClockOwner(void) {
    if (h1_clock_owner.exit_watch >= 0) close(h1_clock_owner.exit_watch);
    h1_clock_owner.exit_watch = -1;
    h1_clock_owner.pid = 0;
    h1_clock_owner.acknowledged = 0;
    h1_clock_owner.pending_receipt = 0;
}

static int currentH1ClockOwner(void) {
    return h1_clock_owner.pid != 0 && active_lease.slot != NULL
        && h1_clock_owner.pid == mgt_rdv_control_owner_pid
        && h1_clock_owner.hi == active_lease.hi && h1_clock_owner.lo == active_lease.lo;
}

static void prepareH1ClockOwner(void) {
    if (currentH1ClockOwner()) return;
    int fd = kqueue();
    if (fd >= 0) {
        struct kevent change;
        EV_SET(&change, mgt_rdv_control_owner_pid, EVFILT_PROC, EV_ADD | EV_ONESHOT, NOTE_EXIT, 0, NULL);
        if (fcntl(fd, F_SETFD, FD_CLOEXEC) != 0 || kevent(fd, &change, 1, NULL, 0, NULL) != 0) {
            close(fd);
            fd = -1;
        }
    }
    releaseH1ClockOwner();
    h1_clock_owner.exit_watch = fd;
    h1_clock_owner.pid = mgt_rdv_control_owner_pid;
    h1_clock_owner.hi = active_lease.hi;
    h1_clock_owner.lo = active_lease.lo;
    h1_clock_owner.next_check = 0;
}

static int mgtMailboxRendezvousControl(uint32_t subop, uint32_t flags, const uint8_t *payload,
                                       uint32_t payload_len, uint32_t *u32_out, double *f64_out,
                                       char *output, size_t capacity) {
    (void)flags;
    if (subop != MGT_H1_TS_CURRENT && subop != MGT_H1_TS_SET
        && subop != MGT_H1_TS_RESET && subop != MGT_H1_TS_ACK_SPEED) {
        return failure(output, capacity, -5, "Unsupported Hades TimeScale control sub-operation");
    }
    if (atomic_load_explicit(&process_tainted, memory_order_acquire) != 0) {
        *u32_out = H1_TS_RES_TAINTED;
        return failure(output, capacity, INSTALL_RESTART_REQUIRED, "Hades target is tainted");
    }
    if (subop == MGT_H1_TS_ACK_SPEED) {
        uint32_t receipt = 0;
        if (payload_len == sizeof(receipt)) memcpy(&receipt, payload, sizeof(receipt));
        if (receipt == 0 || receipt != h1_clock_owner.pending_receipt || !currentH1ClockOwner())
            return failure(output, capacity, INSTALL_FAILURE, "Hades speed receipt is not current");
        h1_clock_owner.pending_receipt = 0;
        h1_clock_owner.acknowledged = 1;
        return 0;
    }
    uintptr_t base = image_base;
    if (atomic_load_explicit(&hook_installed, memory_order_acquire) == 0 || base == 0) {
        *u32_out = H1_TS_RES_INCOMPATIBLE;
        return failure(output, capacity, INSTALL_FAILURE, "Hades mailbox hook is not installed");
    }
    uintptr_t app_ptr = 0;
    uint8_t auto_reset = 0xffu;
    uintptr_t auto_reset_addr = base + AUTO_RESET_TIME_SCALE_RVA;
    uintptr_t no_fixed_step_addr = base + NO_FIXED_STEP_RVA;
    if (!readSelf(base + APP_INSTANCE_RVA, &app_ptr, sizeof(app_ptr))
        || !readSelf(auto_reset_addr, &auto_reset, sizeof(auto_reset))) {
        *u32_out = H1_TS_RES_INCOMPATIBLE;
        return failure(output, capacity, INSTALL_FAILURE, "Cannot read Hades App::INSTANCE or AUTO_RESET_TIME_SCALE");
    }
    if (auto_reset > 1u) {
        *u32_out = H1_TS_RES_INCOMPATIBLE;
        return failure(output, capacity, INSTALL_FAILURE, "Unexpected sgg::Debug::AUTO_RESET_TIME_SCALE flag byte");
    }
    int skip_if_clean = subop == MGT_H1_TS_RESET;
    if (app_ptr == 0) {
        if (skip_if_clean && auto_reset == 0u) {
            releaseH1ClockOwner();
            *u32_out = H1_TS_RES_OK;
            *f64_out = 1.0;
            return 0;
        }
        *u32_out = H1_TS_RES_RUNTIME_NOT_READY;
        return failure(output, capacity, INSTALL_FAILURE, "sgg::App::INSTANCE is null");
    }
    uint8_t no_fixed_step = 0xffu;
    uint8_t use_fixed_step = 0xffu;
    uint32_t raw_scale_bits = 0;
    if (app_ptr > UINTPTR_MAX - APP_TIME_SCALE_OFFSET - sizeof(uint32_t)
        || !readSelf(no_fixed_step_addr, &no_fixed_step, 1)
        || !readSelf(app_ptr + APP_USE_FIXED_STEP_OFFSET, &use_fixed_step, 1)
        || !readSelf(app_ptr + APP_TIME_SCALE_OFFSET, &raw_scale_bits, sizeof(raw_scale_bits))) {
        *u32_out = H1_TS_RES_INCOMPATIBLE;
        return failure(output, capacity, INSTALL_FAILURE, "Cannot inspect sgg::App fixed-step or TimeScale memory");
    }
    if (no_fixed_step > 1u || use_fixed_step > 1u) {
        *u32_out = H1_TS_RES_INCOMPATIBLE;
        return failure(output, capacity, INSTALL_FAILURE, "Unexpected sgg::App fixed-step flag byte");
    }
    float current_scale = 0.0f;
    memcpy(&current_scale, &raw_scale_bits, sizeof(current_scale));
    current_scale = normalizeH1Speed(current_scale);

    uint8_t baseline_step = (no_fixed_step == 1u) ? 0u : 1u;
    if (subop == MGT_H1_TS_CURRENT) {
        if (!isfinite(current_scale) || current_scale < 0.0f || current_scale > 10.0f) {
            *u32_out = H1_TS_RES_VERIFY_FAILED;
            *f64_out = isfinite(current_scale) ? (double)current_scale : 0.0;
            return failure(output, capacity, INSTALL_FAILURE, "Observed sgg::App::TimeScale is invalid");
        }
        uint8_t exp_fixed_step = (current_scale == 0.0f || current_scale > H1_FIXED_STEP_MAXIMUM) ? 0u : baseline_step;
        uint8_t exp_auto_reset = (current_scale == 1.0f) ? 0u : 1u;
        if (auto_reset != exp_auto_reset || use_fixed_step != exp_fixed_step) {
            *u32_out = H1_TS_RES_VERIFY_FAILED;
            *f64_out = (double)current_scale;
            if (output != NULL && capacity != 0) {
                snprintf(
                    output,
                    capacity,
                    "sgg::App::TimeScale=%g has inconsistent engine clock control flags: expected autoReset=%u, fixedStep=%u, observed autoReset=%u, fixedStep=%u",
                    (double)current_scale,
                    (unsigned)exp_auto_reset,
                    (unsigned)exp_fixed_step,
                    (unsigned)auto_reset,
                    (unsigned)use_fixed_step);
                output[capacity - 1] = 0;
            }
            return INSTALL_FAILURE;
        }
        *u32_out = H1_TS_RES_OK;
        *f64_out = (double)current_scale;
        return 0;
    }

    float target_speed = 1.0f;
    if (subop == MGT_H1_TS_SET) {
        if (payload_len != sizeof(float)) {
            *u32_out = H1_TS_RES_INVALID_VALUE;
            return failure(output, capacity, INSTALL_FAILURE, "Hades TimeScale set requires a float32 speed");
        }
        float requested = 0.0f;
        memcpy(&requested, payload, sizeof(requested));
        if (!isfinite(requested) || requested < 0.0f || requested > 10.0f) {
            *u32_out = H1_TS_RES_INVALID_VALUE;
            return failure(output, capacity, INSTALL_FAILURE, "TimeScale speed out of range");
        }
        target_speed = normalizeH1Speed(requested);
    }

    if (!isfinite(current_scale) || current_scale < 0.0f) {
        *u32_out = H1_TS_RES_VERIFY_FAILED;
        *f64_out = (double)target_speed;
        return failure(output, capacity, INSTALL_FAILURE, "Observed sgg::App::TimeScale before mutation is invalid");
    }

    uint32_t packed_speed_bits = 0;
    memcpy(&packed_speed_bits, &target_speed, sizeof(packed_speed_bits));
    if (skip_if_clean && raw_scale_bits == packed_speed_bits && auto_reset == 0u && use_fixed_step == baseline_step) {
        releaseH1ClockOwner();
        *u32_out = H1_TS_RES_OK;
        *f64_out = 1.0;
        return 0;
    }

    uint8_t target_fixed_step = (target_speed == 0.0f || target_speed > H1_FIXED_STEP_MAXIMUM) ? 0u : baseline_step;
    uint8_t target_auto_reset = (target_speed == 1.0f) ? 0u : 1u;
    int switch_step_mode = (use_fixed_step != target_fixed_step);
    int clear_accumulator = switch_step_mode || target_speed == 0.0f || target_speed == 1.0f;
    uint32_t zero_f32 = 0u;
    uintptr_t acc_addr = app_ptr + APP_ACCUMULATOR_OFFSET;
    uintptr_t fixed_step_addr = app_ptr + APP_USE_FIXED_STEP_OFFSET;
    uintptr_t scale_addr = app_ptr + APP_TIME_SCALE_OFFSET;

    // A new write retires the previous acknowledgement before touching the clock.
    if (target_speed == 1.0f) releaseH1ClockOwner();
    else {
        prepareH1ClockOwner();
        h1_clock_owner.acknowledged = 0;
        h1_clock_owner.pending_receipt = 0;
    }
    int write_ok = 1;
    if (target_speed == 1.0f) {
        if (clear_accumulator && !writeSelfChecked(acc_addr, &zero_f32, sizeof(zero_f32))) write_ok = 0;
        if (write_ok && switch_step_mode && !writeSelfChecked(fixed_step_addr, &target_fixed_step, 1)) write_ok = 0;
        if (write_ok && !writeSelfChecked(scale_addr, &packed_speed_bits, sizeof(packed_speed_bits))) write_ok = 0;
        if (write_ok && !writeSelfChecked(auto_reset_addr, &target_auto_reset, 1)) write_ok = 0;
    } else {
        if (!writeSelfChecked(auto_reset_addr, &target_auto_reset, 1)) write_ok = 0;
        if (write_ok && !writeSelfChecked(scale_addr, &packed_speed_bits, sizeof(packed_speed_bits))) write_ok = 0;
        if (write_ok && clear_accumulator && !writeSelfChecked(acc_addr, &zero_f32, sizeof(zero_f32))) write_ok = 0;
        if (write_ok && switch_step_mode && !writeSelfChecked(fixed_step_addr, &target_fixed_step, 1)) write_ok = 0;
    }
    if (!write_ok) {
        process_tainted = 1;
        *u32_out = H1_TS_RES_OUTCOME_UNKNOWN;
        return failure(output, capacity, INSTALL_RESTART_REQUIRED, "Cannot write Hades App TimeScale state");
    }

    uint8_t obs_auto_reset = 0xffu;
    uint8_t obs_fixed_step = 0xffu;
    uint32_t obs_scale_bits = 0;
    uint32_t obs_acc_bits = 0;
    if (!readSelf(auto_reset_addr, &obs_auto_reset, 1)
        || !readSelf(fixed_step_addr, &obs_fixed_step, 1)
        || !readSelf(scale_addr, &obs_scale_bits, sizeof(obs_scale_bits))
        || obs_auto_reset != target_auto_reset
        || obs_fixed_step != target_fixed_step
        || obs_scale_bits != packed_speed_bits) {
        process_tainted = 1;
        *u32_out = H1_TS_RES_OUTCOME_UNKNOWN;
        return failure(output, capacity, INSTALL_RESTART_REQUIRED,
                       "Hades App clock readback did not match written TimeScale state");
    }
    if (clear_accumulator && (!readSelf(acc_addr, &obs_acc_bits, sizeof(obs_acc_bits)) || obs_acc_bits != zero_f32)) {
        process_tainted = 1;
        *u32_out = H1_TS_RES_OUTCOME_UNKNOWN;
        return failure(output, capacity, INSTALL_RESTART_REQUIRED,
                       "Hades App accumulator readback did not clear to zero");
    }

    float observed_speed = 0.0f;
    memcpy(&observed_speed, &obs_scale_bits, sizeof(observed_speed));
    if (target_speed == 1.0f) *u32_out = H1_TS_RES_OK;
    else {
        if (++h1_clock_receipt == 0) ++h1_clock_receipt;
        h1_clock_owner.pending_receipt = h1_clock_receipt;
        *u32_out = h1_clock_receipt;
    }
    *f64_out = (double)normalizeH1Speed(observed_speed);
    return 0;
}

static void mgtHadesCheckExitedClockOwner(void) {
    if (h1_clock_owner.pid == 0 || in_pump || installing) return;
    if (!currentH1ClockOwner() || process_tainted
        || (mgt_mailbox_flags(active_lease.slot) & MGT_MAILBOX_POISONED_FLAG)) {
        releaseH1ClockOwner();
        return;
    }
    uint64_t now = mgt_mailbox_monotonic_ns();
    if (now < h1_clock_owner.next_check) return;
    h1_clock_owner.next_check = now + UINT64_C(50000000);
    if (h1_clock_owner.exit_watch >= 0) {
        struct kevent event;
        const struct timespec immediate = {0};
        int changed = kevent(h1_clock_owner.exit_watch, NULL, 0, &event, 1, &immediate);
        if (changed == 0 || (changed < 0 && errno == EINTR)) return;
        if (changed != 1 || event.filter != EVFILT_PROC
            || (event.flags & EV_ERROR) || !(event.fflags & NOTE_EXIT)) {
            close(h1_clock_owner.exit_watch);
            h1_clock_owner.exit_watch = -1;
        }
    }
    // If the kernel watch is unavailable, only a confirmed absent PID is
    // enough. A reused PID then delays cleanup; it does not authorize a write.
    if (h1_clock_owner.exit_watch < 0 && producerAlive(h1_clock_owner.pid)) return;
    int can_reset = h1_clock_owner.acknowledged
        && mgt_mailbox_state(active_lease.slot) == MGT_MAILBOX_IDLE;
    releaseH1ClockOwner();
    if (can_reset) {
        uint32_t result = 0;
        double speed = 0;
        // The same verified native setter checks and reads back the clock.
        // There is no retry if cleanup cannot be confirmed.
        (void)mgtMailboxRendezvousControl(MGT_H1_TS_RESET, 0, NULL, 0, &result, &speed, NULL, 0);
    }
}

#include "MailboxRendezvous.h"

EXPORT int MGTCommandMailboxInstall(void *state_pointer, uintptr_t base, const char *path,
                                    uint64_t hi, uint64_t lo, volatile unsigned char *phase,
                                    char *output, size_t capacity) {
    int result = mgtMailboxBeginInstall(output, capacity);
    if (result != 0) return result;
    result = mgtMailboxRefuseUnresolvableInstall(output, capacity);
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
    result = mgtMailboxRefuseUnresolvableInstall(output, capacity);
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
