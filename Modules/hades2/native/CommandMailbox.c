/* Hades II command transport: the arm64 game-side hook and Lua payload around
 * the Core mailbox (Native/CommandMailbox). The protocol entry points are also
 * loaded in the producer process so every shared-memory transition uses the
 * same C11 ABI. */
#if !defined(__APPLE__) && !defined(_POSIX_C_SOURCE)
#define _POSIX_C_SOURCE 200809L
#endif
#include "MailboxExports.h"
#if defined(MGT_HADES2_DIRECT_FIXTURE) && defined(MGT_SUPPORTED_GAME_UUID_BYTES)
#ifndef MGT_SUPPORTED_GAME_DESCRIPTION
#define MGT_SUPPORTED_GAME_DESCRIPTION "OwnedHades2"
#endif
#else
#include "SupportedBuildIdentity.h"
#endif

#if defined(MGT_MAILBOX_RUNTIME_TEST) || (defined(__APPLE__) && (defined(__aarch64__) || defined(__arm64__)) && !defined(MGT_MAILBOX_PORTABLE_TEST))
#if !defined(MGT_MAILBOX_RUNTIME_TEST) && defined(__APPLE__) && (defined(__aarch64__) || defined(__arm64__)) && !defined(MGT_MAILBOX_PORTABLE_TEST)
#include <dlfcn.h>
#include <mach-o/loader.h>
#include <libkern/OSCacheControl.h>
#include <time.h>
#include "ProcessTimeWarpIdentity.h"
#define MGT_MAILBOX_RENDEZVOUS_ENABLED 1
#define MGT_MAILBOX_HAS_CONTROL 1
#define MGT_MAILBOX_CONTROL_ON_LISTENER 1
#endif

typedef struct lua_State lua_State;
typedef int (*LuaCFunction)(lua_State *);
typedef int (*NativeQueryInstaller)(lua_State *, uintptr_t, char *, size_t);

/* Exact Lua 5.2 API and supported arm64 image. The entry trampoline below is
 * deliberately a pinned prologue, never a general instruction relocator. */
#define LUA_APIS(X) \
    X(int, gettop, (lua_State *), 0x14248, "080840f9091040f9290140f9080109cb") \
    X(void, settop, (lua_State *, int), 0x14264, "c101f837081040f9080140f90851218b") \
    X(int, checkstack, (lua_State *, int), 0x140dc, "ffc300d1f44f01a9fd7b02a9fd830091") \
    X(int, type, (lua_State *, int), 0x14538, "fd7bbfa9fd03009171ffff97481c00d0") \
    X(const char *, tolstring, (lua_State *, int, size_t *), 0x148dc, "f657bda9f44f01a9fd7b02a9fd830091") \
    X(const char *, pushlstring, (lua_State *, const char *, size_t), 0x14b58, "f657bda9f44f01a9fd7b02a9fd830091") \
    X(void, pushcclosure, (lua_State *, LuaCFunction, int), 0x14cfc, "f657bda9f44f01a9fd7b02a9fd830091") \
    X(void, pushlightuserdata, (lua_State *, void *), 0x14dec, "080840f9010100f949008052090900b9") \
    X(void, rawget, (lua_State *, int), 0x14f4c, "f44fbea9fd7b01a9fd430091f30300aa") \
    X(void, rawset, (lua_State *, int), 0x15290, "f657bda9f44f01a9fd7b02a9fd830091") \
    X(int, loadbufferx, (lua_State *, const char *, size_t, const char *, const char *), 0x2c478, "ff8300d1fd7b01a9fd430091e10b00a9") \
    X(int, pcallk, (lua_State *, int, int, int, int, LuaCFunction), 0x155b4, "ff4301d1f85f01a9f65702a9f44f03a9")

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
#ifdef MGT_HADES2_DIRECT_FIXTURE
#ifndef APP_UPDATE_RVA
#define APP_UPDATE_RVA ((uintptr_t)UINT64_C(0x320428))
#endif
#ifndef LUA_INTERFACE_RVA
#define LUA_INTERFACE_RVA ((uintptr_t)UINT64_C(0x602b648))
#endif
#else
#define APP_UPDATE_RVA ((uintptr_t)UINT64_C(0x320428))
#define LUA_INTERFACE_RVA ((uintptr_t)UINT64_C(0x602b648))
#endif

typedef struct {
    MGTMailboxSlot *slot;
    lua_State *state;
    uint64_t hi, lo;
    NativeQueryInstaller install_queries;
} MailboxLease;

static LuaAPI lua;
static uintptr_t image_base;
static MailboxLease *installing_lease;
#if !defined(MGT_MAILBOX_RUNTIME_TEST)
static _Atomic int hook_installed;
static NativeQueryInstaller cached_query_installer;
#endif
static char registry_key;

#define MGT_MAILBOX_IMAGE_NAME "Hades"
/* A successful Lua receipt can be proven by a new worker's journal. */
#define MGT_MAILBOX_RETAINS_RECEIPT 1
#include "MailboxConsumer.h"

/* The helper stays loaded for process lifetime. The trampoline uses code
 * already present in its signed text section and an ordinary data pointer;
 * it allocates no executable memory and never retains an LLDB expression. */
#if !defined(MGT_MAILBOX_RUNTIME_TEST)
__attribute__((used)) static uintptr_t mgt_app_update_resume;

__attribute__((used, naked, noinline)) static void mgt_app_update_trampoline(void) {
    __asm__ volatile(
        ".long 0x6db82beb\n" /* stp d11, d10, [sp, #-128]! */
        ".long 0x6d0123e9\n" /* stp d9, d8, [sp, #16] */
        ".long 0xa9026ffc\n" /* stp x28, x27, [sp, #32] */
        ".long 0xa90367fa\n" /* stp x26, x25, [sp, #48] */
        "adrp x16, _mgt_app_update_resume@PAGE\n"
        "ldr x16, [x16, _mgt_app_update_resume@PAGEOFF]\n"
        "br x16\n"
    );
}

/* Preserve the complete integer/FP argument bank and the original return
 * address before calling C. The original App::Update keeps its own ABI and
 * returns directly to its caller after executing the copied prologue. */
__attribute__((used, naked, noinline)) static void mgt_app_update_entry(void) {
    __asm__ volatile(
        "sub sp, sp, #208\n"
        "stp x0, x1, [sp, #0]\n"
        "stp x2, x3, [sp, #16]\n"
        "stp x4, x5, [sp, #32]\n"
        "stp x6, x7, [sp, #48]\n"
        "stp x8, x30, [sp, #64]\n"
        "stp q0, q1, [sp, #80]\n"
        "stp q2, q3, [sp, #112]\n"
        "stp q4, q5, [sp, #144]\n"
        "stp q6, q7, [sp, #176]\n"
        "bl _mgtCommandMailboxPump\n"
        "ldp q6, q7, [sp, #176]\n"
        "ldp q4, q5, [sp, #144]\n"
        "ldp q2, q3, [sp, #112]\n"
        "ldp q0, q1, [sp, #80]\n"
        "ldp x8, x30, [sp, #64]\n"
        "ldp x6, x7, [sp, #48]\n"
        "ldp x4, x5, [sp, #32]\n"
        "ldp x2, x3, [sp, #16]\n"
        "ldp x0, x1, [sp, #0]\n"
        "add sp, sp, #208\n"
        "b _mgt_app_update_trampoline\n"
    );
}

#endif

#if !defined(MGT_MAILBOX_RUNTIME_TEST)
static void entryPatch(uint8_t bytes[16]) {
    const uint32_t instructions[2] = { UINT32_C(0x58000050), UINT32_C(0xd61f0200) };
    uintptr_t destination = (uintptr_t)mgt_app_update_entry;
    memcpy(bytes, instructions, sizeof(instructions)); /* ldr x16, #8; br x16 */
    memcpy(bytes + sizeof(instructions), &destination, sizeof(destination));
}

static int verifyImage(uintptr_t base, char *output, size_t capacity) {
    static const uint8_t expected_uuid[16] = { MGT_SUPPORTED_GAME_UUID_BYTES };
    int verified = mgtMailboxVerifyImage(base, UINT32_C(0x100000c), LUA_INTERFACE_RVA, expected_uuid,
                                         "Mailbox requires " MGT_SUPPORTED_GAME_DESCRIPTION, output, capacity);
    if (verified != 0) return verified;
    LuaAPI candidate;
#ifndef MGT_HADES2_DIRECT_FIXTURE
#define RESOLVE_API(result, name, arguments, rva, prefix) \
    if (!prefixMatches(base + rva, prefix)) \
        return failure(output, capacity, INSTALL_FAILURE, "Hades Lua binding mismatch: " #name); \
    candidate.name = (result (*) arguments)(base + rva);
    LUA_APIS(RESOLVE_API)
#undef RESOLVE_API
#else
    memset(&candidate, 0, sizeof(candidate));
#define RESOLVE_FIXTURE_API(result, name, arguments, rva, prefix) \
    candidate.name = (result (*) arguments)dlsym(RTLD_DEFAULT, "mgt_fixture_lua_" #name);
    LUA_APIS(RESOLVE_FIXTURE_API)
#undef RESOLVE_FIXTURE_API
#endif
    if (atomic_load_explicit(&hook_installed, memory_order_acquire)) {
        uint8_t expected[16], observed[16];
        entryPatch(expected);
        if (base != image_base || !readSelf(base + APP_UPDATE_RVA, observed, sizeof(observed))
            || memcmp(expected, observed, sizeof(expected)) != 0)
            return failure(output, capacity, INSTALL_RESTART_REQUIRED, "Existing mailbox hook has changed");
    } else if (!prefixMatches(base + APP_UPDATE_RVA, "eb2bb86de923016dfc6f02a9fa6703a9")) {
        return failure(output, capacity, INSTALL_RESTART_REQUIRED,
                       "App::Update is already modified or incompatible with this mailbox");
    }
    lua = candidate;
    return 0;
}

/* Installation is called only at a verified main-thread debugger boundary,
 * with a disabled rendezvous breakpoint beyond these 16 bytes and other
 * threads stopped. The debugger retains its stop-reason lease during eval. */
static int installHook(uintptr_t base, char *output, size_t capacity) {
    if (atomic_load_explicit(&hook_installed, memory_order_acquire)) return 0;
    uintptr_t entry = base + APP_UPDATE_RVA;
    mach_vm_address_t region = entry;
    mach_vm_size_t region_size = 0;
    vm_region_basic_info_data_64_t info;
    mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t object = MACH_PORT_NULL;
    kern_return_t result = mach_vm_region(mach_task_self(), &region, &region_size,
        VM_REGION_BASIC_INFO_64, (vm_region_info_t)&info, &count, &object);
    if (object != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), object);
    if (result != KERN_SUCCESS || region > entry || region_size < 16
        || entry - region > region_size - 16 || !(info.protection & VM_PROT_EXECUTE))
        return failure(output, capacity, INSTALL_FAILURE, "Cannot identify executable App::Update memory");
    mach_vm_address_t page = entry & ~((mach_vm_address_t)vm_page_size - 1);
    if (entry + 16 > page + vm_page_size)
        return failure(output, capacity, INSTALL_FAILURE, "Unsupported App::Update page boundary");
    result = mach_vm_protect(mach_task_self(), page, vm_page_size, FALSE,
                            VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
    if (result != KERN_SUCCESS)
        return failure(output, capacity, INSTALL_FAILURE, "Cannot prepare private App::Update code page");
    uint8_t patch[16];
    entryPatch(patch);
    mgt_app_update_resume = entry + sizeof(patch);
    memcpy((void *)entry, patch, sizeof(patch));
    sys_icache_invalidate((void *)entry, sizeof(patch));
    result = mach_vm_protect(mach_task_self(), page, vm_page_size, FALSE, info.protection);
    if (result != KERN_SUCCESS) {
        process_tainted = 1;
        return failure(output, capacity, INSTALL_RESTART_REQUIRED,
                       "Cannot restore executable protection after installing mailbox hook");
    }
    image_base = base;
    atomic_store_explicit(&hook_installed, 1, memory_order_release);
    return 0;
}
#endif

/* Only a changed Lua generation proves that a Hades II request never ran. */
static int mgtMailboxStatusProvesUnevaluated(int32_t status) {
    return status == GENERATION_CHANGED;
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

/* Only a clean, nonempty Lua string receipt is definite; the worker treats
 * invalid UTF-8 as unknown. Hades II reports an unknown or restart-required
 * outcome anywhere in the text: error() prefixes the chunk position, and some
 * handlers return the marker as a value. */
static int mgtMailboxReceiptIsDefinite(uint32_t outcome, int32_t status,
                                       const unsigned char *result, size_t length) {
    return outcome == MGT_MAILBOX_SUCCESS && status == 0
        && result != NULL && length > 0 && isStrictUtf8(result, length)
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
    char diagnostic[512] = {0};
    int status = lease->install_queries(current, image_base, diagnostic, sizeof(diagnostic));
    if (status == 0)
        status = lua.loadbufferx(current, (const char *)request->source, request->length,
                                "MacGamingTrainer", NULL);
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
static int verifyQueryInstaller(uintptr_t query_installer, char *output, size_t capacity) {
    Dl_info query_info;
    if (query_installer == 0 || !dladdr((void *)query_installer, &query_info)
        || query_info.dli_saddr != (void *)query_installer || query_info.dli_sname == NULL
        || strcmp(query_info.dli_sname, "MGTNativeEffectQueryInstall") != 0)
        return failure(output, capacity, INSTALL_FAILURE, "Native query installer is unavailable");
    cached_query_installer = (NativeQueryInstaller)query_installer;
    return 0;
}

static int mgtMailboxIsReady(void) {
    if (atomic_load_explicit(&hook_installed, memory_order_acquire) == 0) return 0;
    lua_State *current = NULL;
    return readSelf(image_base + LUA_INTERFACE_RVA, &current, sizeof(current)) && current != NULL;
}

static int mgtMailboxRendezvousInstallSlot(int slot_fd, int wake_fd, uint64_t hi, uint64_t lo,
                                           uint32_t producer_pid, char *output, size_t capacity) {
    int locked __attribute__((cleanup(mgtMailboxUnlockControl))) = 0;
    int result = mgtMailboxBeginInstallWithControlGuard(&locked, output, capacity);
    if (result != 0) goto close_fds;
    uintptr_t base = image_base;
    result = verifyImage(base, output, capacity);
    if (result != 0) goto close_fds;
    if (cached_query_installer == NULL) {
        result = failure(output, capacity, INSTALL_FAILURE, "Native query installer is unavailable");
        goto close_fds;
    }
    lua_State *current = *(lua_State *volatile *)(base + LUA_INTERFACE_RVA);
    if (current == NULL) {
        result = failure(output, capacity, -3, "LuaInterface is not yet initialized");
        goto close_fds;
    }
    MGTMailboxSlot *slot = NULL;
    result = mgtMailboxMapSlotFd(slot_fd, hi, lo, producer_pid, &slot, output, capacity);
    slot_fd = -1;
    if (result != 0) goto close_fds;
    MailboxLease candidate = { slot, current, hi, lo, cached_query_installer };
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

#include "TimeWarpControl.h"
#include "MailboxRendezvous.h"

EXPORT int MGTCommandMailboxInstall(void *state_pointer, uintptr_t base, const char *path,
                                    uint64_t hi, uint64_t lo, uintptr_t query_installer,
                                    char *output, size_t capacity) {
    int locked __attribute__((cleanup(mgtMailboxUnlockControl))) = 0;
    int result = mgtMailboxBeginInstallWithControlGuard(&locked, output, capacity);
    if (result != 0) return result;
    result = verifyImage(base, output, capacity);
    if (result != 0) return result;
    lua_State *current = NULL;
    if (state_pointer == NULL || !readSelf(base + LUA_INTERFACE_RVA, &current, sizeof(current))
        || current != state_pointer)
        return failure(output, capacity, INSTALL_FAILURE, "LuaInterface changed before mailbox installation");
    result = verifyQueryInstaller(query_installer, output, capacity);
    if (result != 0) return result;
    MGTMailboxSlot *slot = NULL;
    result = mgtMailboxMapSlot(path, hi, lo, &slot, output, capacity);
    if (result != 0) return result;
    MailboxLease candidate = { slot, current, hi, lo, (NativeQueryInstaller)query_installer };
    installing = 1;
    result = bindGeneration(&candidate);
    if (result == 0) {
        if (mgt_mailbox_monotonic_ns() == 0)
            result = failure(output, capacity, INSTALL_FAILURE, "Cannot read mailbox monotonic clock");
        else result = installHook(base, output, capacity);
    } else result = failure(output, capacity, INSTALL_FAILURE, "Cannot bind mailbox Lua registry generation");
    return mgtMailboxFinishInstall(&candidate, result);
}

EXPORT int MGTCommandMailboxBootstrap(uintptr_t base, uintptr_t query_installer, const char *socket_path,
                                      char *output, size_t capacity) {
    int locked __attribute__((cleanup(mgtMailboxUnlockControl))) = 0;
    int result = mgtMailboxBeginInstallWithControlGuard(&locked, output, capacity);
    if (result != 0) return result;
    result = verifyImage(base, output, capacity);
    if (result != 0) return result;
    result = verifyQueryInstaller(query_installer, output, capacity);
    if (result != 0) return result;
    if (mgt_mailbox_monotonic_ns() == 0)
        return failure(output, capacity, INSTALL_FAILURE, "Cannot read mailbox monotonic clock");
    result = installHook(base, output, capacity);
    if (result != 0) return result;
    // The listener reports a distinct status when only socket setup failed.
    return mgtRdvStart(socket_path, output, capacity);
}

/* Nothing changed in the game; the same request may succeed later. */
enum { INSTALL_NOT_READY = -4 };
#define SAFE_POINT_SEARCH_NS UINT64_C(3000000000)

typedef struct {
    uint32_t version;
    _Atomic uint32_t done;
    int32_t status;
    uint32_t reserved;
    uint64_t image_base;
    uint64_t deadline_ns; /* CLOCK_MONOTONIC: no change to the game may start after it */
    uint8_t expected_mailbox_uuid[16];
    uint8_t expected_query_uuid[16];
    char query_library_path[1024];
    char socket_path[256];
    char output[4096];
} MGTDirectBootstrapArgs;

/* Hades2Direct.swift writes this layout for Core's Arm64MachBootstrap. */
_Static_assert(offsetof(MGTDirectBootstrapArgs, image_base) == 16, "image_base offset mismatch");
_Static_assert(offsetof(MGTDirectBootstrapArgs, deadline_ns) == 24, "deadline offset mismatch");
_Static_assert(offsetof(MGTDirectBootstrapArgs, expected_mailbox_uuid) == 32, "mailbox uuid offset mismatch");
_Static_assert(offsetof(MGTDirectBootstrapArgs, expected_query_uuid) == 48, "query uuid offset mismatch");
_Static_assert(offsetof(MGTDirectBootstrapArgs, query_library_path) == 64, "query path offset mismatch");
_Static_assert(offsetof(MGTDirectBootstrapArgs, socket_path) == 1088, "socket path offset mismatch");
_Static_assert(offsetof(MGTDirectBootstrapArgs, output) == 1344, "output offset mismatch");
_Static_assert(sizeof(MGTDirectBootstrapArgs) == 5440, "MGTDirectBootstrapArgs size mismatch");

static int verifyDylibUuid(const void *image, const uint8_t expected_uuid[16], char *output, size_t capacity) {
    uint32_t header[8];
    uintptr_t base = (uintptr_t)image;
    if (base == 0 || !readSelf(base, header, sizeof(header)) || header[0] != UINT32_C(0xfeedfacf)
        || header[1] != CPU_TYPE_ARM64 || header[3] != MH_DYLIB) {
        return failure(output, capacity, INSTALL_FAILURE, "Native query library image header mismatch");
    }
    uint8_t actual_uuid[16];
    if (!mgtRdvReadImageUuid(base, actual_uuid) || memcmp(actual_uuid, expected_uuid, sizeof(actual_uuid)) != 0) {
        return failure(output, capacity, INSTALL_FAILURE, "Native query library UUID mismatch");
    }
    return 0;
}

/* Suspend peer threads briefly and patch App::Update only when every thread's
 * PC sits outside its code page; zero allocator/dyld/stdio calls while paused. */
static int installHookAtSafePoint(uintptr_t base, uint64_t deadline, char *output, size_t capacity) {
    if (atomic_load_explicit(&hook_installed, memory_order_acquire)) return 0;
    uintptr_t entry = base + APP_UPDATE_RVA;
    mach_vm_address_t region = entry;
    mach_vm_size_t region_size = 0;
    vm_region_basic_info_data_64_t info;
    mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t object = MACH_PORT_NULL;
    kern_return_t result = mach_vm_region(mach_task_self(), &region, &region_size,
        VM_REGION_BASIC_INFO_64, (vm_region_info_t)&info, &count, &object);
    if (object != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), object);
    if (result != KERN_SUCCESS || region > entry || region_size < 16
        || entry - region > region_size - 16 || !(info.protection & VM_PROT_EXECUTE))
        return failure(output, capacity, INSTALL_FAILURE, "Cannot identify executable App::Update memory");
    mach_vm_address_t page = entry & ~((mach_vm_address_t)vm_page_size - 1);
    if (entry + 16 > page + vm_page_size)
        return failure(output, capacity, INSTALL_FAILURE, "Unsupported App::Update page boundary");

    uint8_t patch[16];
    entryPatch(patch);
    mgt_app_update_resume = entry + sizeof(patch);

    uint64_t start = mgt_mailbox_monotonic_ns();
    if (start == 0) return failure(output, capacity, INSTALL_FAILURE, "Cannot read mailbox monotonic clock");
    if (deadline > start + SAFE_POINT_SEARCH_NS) deadline = start + SAFE_POINT_SEARCH_NS;

    while (mgt_mailbox_monotonic_ns() < deadline) {
        thread_act_t self = mach_thread_self();
        thread_act_t suspended[512];
        mach_msg_type_number_t suspended_count = 0;
        int complete = 0, overflow = 0;

        /* Finished when a pass lists no thread that is not already suspended. One
         * that is exiting may refuse, and is gone from a later pass or attempt. */
        for (int pass = 0; pass < 8 && !complete && !overflow; ++pass) {
            thread_act_array_t list = NULL;
            mach_msg_type_number_t thread_count = 0;
            if (task_threads(mach_task_self(), &list, &thread_count) != KERN_SUCCESS) break;
            complete = 1;
            for (mach_msg_type_number_t i = 0; i < thread_count; ++i) {
                int known = list[i] == self;
                for (mach_msg_type_number_t j = 0; j < suspended_count && !known; ++j) known = suspended[j] == list[i];
                if (!known) {
                    complete = 0;
                    if (suspended_count == sizeof(suspended) / sizeof(suspended[0])) overflow = 1;
                    else if (thread_suspend(list[i]) == KERN_SUCCESS) {
                        suspended[suspended_count++] = list[i];
                        continue;
                    }
                }
                mach_port_deallocate(mach_task_self(), list[i]);
            }
            vm_deallocate(mach_task_self(), (vm_address_t)list, (vm_size_t)thread_count * sizeof(thread_act_t));
        }

        int safe = complete;
        for (mach_msg_type_number_t i = 0; i < suspended_count && safe; ++i) {
            arm_thread_state64_t state;
            mach_msg_type_number_t state_count = ARM_THREAD_STATE64_COUNT;
            kern_return_t read = thread_get_state(suspended[i], ARM_THREAD_STATE64,
                                                  (thread_state_t)&state, &state_count);
            if (read == KERN_TERMINATED || read == MACH_SEND_INVALID_DEST || read == KERN_INVALID_ARGUMENT) continue;
            uintptr_t pc = read == KERN_SUCCESS ? (uintptr_t)arm_thread_state64_get_pc(state) : (uintptr_t)page;
            safe = pc < (uintptr_t)page || pc >= (uintptr_t)(page + vm_page_size);
        }

        int attempted_patch = 0;
        int patch_result = 0;
        const char *patch_error = NULL;
        if (safe) {
            attempted_patch = 1;
            kern_return_t prot = mach_vm_protect(mach_task_self(), page, vm_page_size, FALSE,
                                                 VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
            if (prot != KERN_SUCCESS) {
                patch_result = INSTALL_FAILURE;
                patch_error = "Cannot prepare private App::Update code page";
            } else {
                volatile uint8_t *dst = (volatile uint8_t *)entry;
                for (size_t k = 0; k < sizeof(patch); ++k) dst[k] = patch[k];
                sys_icache_invalidate((void *)entry, sizeof(patch));
                kern_return_t restore = mach_vm_protect(mach_task_self(), page, vm_page_size, FALSE, info.protection);
                if (restore != KERN_SUCCESS) {
                    process_tainted = 1;
                    patch_result = INSTALL_RESTART_REQUIRED;
                    patch_error = "Cannot restore executable protection after installing mailbox hook";
                } else {
                    image_base = base;
                    atomic_store_explicit(&hook_installed, 1, memory_order_release);
                    patch_result = 0;
                }
            }
        }

        for (mach_msg_type_number_t i = 0; i < suspended_count; ++i) {
            (void)thread_resume(suspended[i]);
            (void)mach_port_deallocate(mach_task_self(), suspended[i]);
        }
        (void)mach_port_deallocate(mach_task_self(), self);

        if (overflow)
            return failure(output, capacity, INSTALL_FAILURE, "Too many threads for safe-point installation");
        if (attempted_patch) {
            if (patch_result != 0) return failure(output, capacity, patch_result, patch_error);
            return 0;
        }
        struct timespec pause = { 0, 500000 };
        nanosleep(&pause, NULL);
    }

    return failure(output, capacity, INSTALL_NOT_READY, "Timed out waiting for App::Update safe point");
}

static int directBootstrap(MGTDirectBootstrapArgs *args, char *output, size_t capacity) {
    int locked __attribute__((cleanup(mgtMailboxUnlockControl))) =
        pthread_mutex_trylock(&mgt_mailbox_control_lock) == 0;
    if (!locked) return failure(output, capacity, INSTALL_NOT_READY, "Another mailbox operation is running");
    if (atomic_load_explicit(&process_tainted, memory_order_acquire))
        return failure(output, capacity, INSTALL_RESTART_REQUIRED, "The game's previous command outcome is unknown");
    if (args->query_library_path[0] != '/'
        || memchr(args->query_library_path, 0, sizeof(args->query_library_path)) == NULL
        || memchr(args->socket_path, 0, sizeof(args->socket_path)) == NULL)
        return failure(output, capacity, INSTALL_FAILURE, "Direct bootstrap arguments are invalid");
    /* The file may have changed after the worker read its UUID. */
    if (!mgtRdvEnsureUuids()
        || memcmp(mgt_rdv_self_uuid, args->expected_mailbox_uuid, sizeof(mgt_rdv_self_uuid)) != 0)
        return failure(output, capacity, INSTALL_FAILURE, "Loaded mailbox library UUID does not match the package");
    int result = verifyImage((uintptr_t)args->image_base, output, capacity);
    if (result != 0) return result;
    void *query = dlopen(args->query_library_path, RTLD_NOW | RTLD_LOCAL);
    if (query == NULL) {
        const char *detail = dlerror();
        return failure(output, capacity, INSTALL_FAILURE, detail != NULL ? detail : "Cannot load native query library");
    }
    void *installer = dlsym(query, "MGTNativeEffectQueryInstall");
    Dl_info info;
    if (installer == NULL || !dladdr(installer, &info) || info.dli_saddr != installer || info.dli_fbase == NULL)
        return failure(output, capacity, INSTALL_FAILURE, "Native query installer is unavailable");
    result = verifyDylibUuid(info.dli_fbase, args->expected_query_uuid, output, capacity);
    if (result != 0) return result;
    result = verifyQueryInstaller((uintptr_t)installer, output, capacity);
    if (result != 0) return result;
#ifdef MGT_HADES2_DIRECT_FIXTURE
    if (access("refuse", F_OK) == 0)
        return failure(output, capacity, INSTALL_FAILURE, "Fixture refused direct install");
    if (access("taint", F_OK) == 0) {
        atomic_store_explicit(&process_tainted, 1, memory_order_release);
        return failure(output, capacity, INSTALL_RESTART_REQUIRED, "Fixture tainted direct install");
    }
    if (access("hang", F_OK) == 0) {
        int entered = open("entered-hang", O_WRONLY | O_CREAT | O_TRUNC, 0600);
        if (entered >= 0) close(entered);
        while (access("hang", F_OK) == 0) usleep(1000);
    }
#endif
    result = installHookAtSafePoint((uintptr_t)args->image_base, args->deadline_ns, output, capacity);
    return result != 0 ? result : mgtRdvStartDirect(args->socket_path, output, capacity);
}

/* Thread entry for the worker's loader stub. The worker owns `args` again as
 * soon as `done` is set, so nothing touches them after that store. The lock is
 * free by then: the worker's next request may follow at once. */
EXPORT void *MGTCommandMailboxDirectEntry(void *raw_arg) {
    MGTDirectBootstrapArgs *args = (MGTDirectBootstrapArgs *)raw_arg;
    (void)pthread_detach(pthread_self());
    if (args == NULL) return NULL;
    args->status = args->version == 1u
        ? directBootstrap(args, args->output, sizeof(args->output)) : INSTALL_FAILURE;
    atomic_store_explicit(&args->done, 1u, memory_order_release);
    return NULL;
}

#endif
#endif
