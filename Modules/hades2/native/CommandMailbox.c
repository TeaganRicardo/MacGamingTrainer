/* Hades II command transport: the arm64 game-side hook and Lua payload around
 * the Core mailbox (Native/CommandMailbox). The protocol entry points are also
 * loaded in the producer process so every shared-memory transition uses the
 * same C11 ABI. */
#if !defined(__APPLE__) && !defined(_POSIX_C_SOURCE)
#define _POSIX_C_SOURCE 200809L
#endif
#include "MailboxExports.h"
#include "SupportedBuildIdentity.h"

#if defined(MGT_MAILBOX_RUNTIME_TEST) || (defined(__APPLE__) && (defined(__aarch64__) || defined(__arm64__)) && !defined(MGT_MAILBOX_PORTABLE_TEST))
#if !defined(MGT_MAILBOX_RUNTIME_TEST) && defined(__APPLE__) && (defined(__aarch64__) || defined(__arm64__)) && !defined(MGT_MAILBOX_PORTABLE_TEST)
#include <dlfcn.h>
#include <libkern/OSCacheControl.h>
#include <mach/machine.h>
#define MGT_MAILBOX_RENDEZVOUS_ENABLED 1
#define MGT_MAILBOX_HAS_CONTROL 1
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
#define APP_UPDATE_RVA ((uintptr_t)UINT64_C(0x320428))
#define LUA_INTERFACE_RVA ((uintptr_t)UINT64_C(0x602b648))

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
#define RESOLVE_API(result, name, arguments, rva, prefix) \
    if (!prefixMatches(base + rva, prefix)) \
        return failure(output, capacity, INSTALL_FAILURE, "Hades Lua binding mismatch: " #name); \
    candidate.name = (result (*) arguments)(base + rva);
    LUA_APIS(RESOLVE_API)
#undef RESOLVE_API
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

static void mgtMailboxExpectedGameUuid(uint8_t out_uuid[16]) {
    static const uint8_t expected[16] = { MGT_SUPPORTED_GAME_UUID_BYTES };
    memcpy(out_uuid, expected, sizeof(expected));
}

static int mgtMailboxIsReady(void) {
    if (atomic_load_explicit(&hook_installed, memory_order_acquire) == 0 || image_base == 0) return 0;
    lua_State *current = *(lua_State *volatile *)(image_base + LUA_INTERFACE_RVA);
    return current != NULL;
}

static int mgtMailboxRendezvousInstallSlot(int slot_fd, int wake_fd, uint64_t hi, uint64_t lo,
                                           uint32_t producer_pid, char *output, size_t capacity) {
    int result = mgtMailboxBeginInstall(output, capacity);
    if (result != 0) {
        close(slot_fd);
        if (wake_fd >= 0) close(wake_fd);
        return result;
    }
    uintptr_t base = image_base;
    result = verifyImage(base, output, capacity);
    if (result != 0) {
        close(slot_fd);
        if (wake_fd >= 0) close(wake_fd);
        return result;
    }
    if (cached_query_installer == NULL) {
        close(slot_fd);
        if (wake_fd >= 0) close(wake_fd);
        return failure(output, capacity, INSTALL_FAILURE, "Native query installer is unavailable");
    }
    lua_State *current = *(lua_State *volatile *)(base + LUA_INTERFACE_RVA);
    if (current == NULL) {
        close(slot_fd);
        if (wake_fd >= 0) close(wake_fd);
        return failure(output, capacity, -3, "LuaInterface is not yet initialized");
    }
    MGTMailboxSlot *slot = NULL;
    result = mgtMailboxMapSlotFd(slot_fd, hi, lo, producer_pid, &slot, output, capacity);
    if (result != 0) {
        if (wake_fd >= 0) close(wake_fd);
        return result;
    }
    MailboxLease candidate = { slot, current, hi, lo, cached_query_installer };
    installing = 1;
    result = bindGeneration(&candidate);
    if (result == 0) {
        if (mgt_mailbox_monotonic_ns() == 0)
            result = failure(output, capacity, INSTALL_FAILURE, "Cannot read mailbox monotonic clock");
    } else result = failure(output, capacity, INSTALL_FAILURE, "Cannot bind mailbox Lua registry generation");
    return mgtMailboxFinishInstallWithWake(&candidate, wake_fd, result);
}

enum {
    MGT_H2_TW_CURRENT = 1u,
    MGT_H2_TW_SET_SPEED = 2u,
    MGT_H2_TW_RESET = 3u
};

enum {
    TW_RES_OK = 0u,
    TW_RES_ABI_MISMATCH = 1u,
    TW_RES_INSTALL_ERR = 2u,
    TW_RES_STATE_UNKNOWN = 3u,
    TW_RES_NO_CLOCK_BINDINGS = 4u,
    TW_RES_SET_FAILED = 5u,
    TW_RES_HELPER_MISSING = 6u,
    TW_RES_LOAD_FAILED = 7u,
    TW_RES_LOADED_SYMBOLS_MISSING = 8u
};

typedef struct {
    double speed;
    uint8_t helper_uuid[16];
    uint32_t path_len;
    uint32_t images_len;
} MGTH2TimeWarpControlHeader;

_Static_assert(sizeof(MGTH2TimeWarpControlHeader) == 32, "Hades II TimeWarp control payload mismatch");

static struct {
    pthread_mutex_t lock;
    void *handle;
    uint32_t (*abi)(void);
    uint32_t (*hook_mask)(void);
    int (*install_state)(const char *, size_t);
    double (*get_speed)(void);
    int (*set_speed)(double);
    int (*install)(const char *, size_t, double);
    uint8_t uuid[16];
} tw_ctrl = { .lock = PTHREAD_MUTEX_INITIALIZER };

static int mgtRdvReadFileUuid(const char *path, uint32_t cputype, uint32_t filetype, uint8_t out_uuid[16]);
static int mgtRdvReadImageUuid(uintptr_t base, uint8_t out_uuid[16]);

static int bindTimeWarpExports(void *handle, const uint8_t expected_uuid[16]) {
    tw_ctrl.abi = (uint32_t (*)(void))dlsym(handle, "MGTTimeWarpABI");
    tw_ctrl.hook_mask = (uint32_t (*)(void))dlsym(handle, "MGTTimeWarpHookMask");
    tw_ctrl.install_state = (int (*)(const char *, size_t))dlsym(handle, "MGTTimeWarpInstallState");
    tw_ctrl.get_speed = (double (*)(void))dlsym(handle, "MGTTimeWarpGetSpeed");
    tw_ctrl.set_speed = (int (*)(double))dlsym(handle, "MGTTimeWarpSetSpeed");
    tw_ctrl.install = (int (*)(const char *, size_t, double))dlsym(handle, "MGTTimeWarpInstall");
    if (!tw_ctrl.abi || !tw_ctrl.hook_mask || !tw_ctrl.install_state
        || !tw_ctrl.get_speed || !tw_ctrl.set_speed || !tw_ctrl.install)
        return -1;
    Dl_info loaded_info;
    uint8_t loaded_uuid[16];
    if (!dladdr((const void *)tw_ctrl.abi, &loaded_info) || loaded_info.dli_fbase == NULL
        || !mgtRdvReadImageUuid((uintptr_t)loaded_info.dli_fbase, loaded_uuid)
        || memcmp(loaded_uuid, expected_uuid, 16) != 0)
        return -2;
    return 0;
}

static int mgtMailboxRendezvousControl(uint32_t subop, uint32_t flags, const uint8_t *payload,
                                       uint32_t payload_len, uint32_t *u32_out, double *f64_out,
                                       char *output, size_t capacity) {
    (void)flags;
    if (subop != MGT_H2_TW_CURRENT && subop != MGT_H2_TW_SET_SPEED && subop != MGT_H2_TW_RESET) {
        return failure(output, capacity, -5, "Unsupported Hades II control sub-operation");
    }
    if (payload_len < sizeof(MGTH2TimeWarpControlHeader))
        return failure(output, capacity, INSTALL_FAILURE, "Time Warp control payload is truncated");
    MGTH2TimeWarpControlHeader header;
    memcpy(&header, payload, sizeof(header));
    if (header.path_len == 0 || header.path_len >= PATH_MAX
        || header.images_len == 0 || header.images_len >= 1024u
        || header.path_len + header.images_len != payload_len - sizeof(header)) {
        return failure(output, capacity, INSTALL_FAILURE, "Time Warp control payload bounds are invalid");
    }
    char helper_path[PATH_MAX];
    char image_names[1024];
    memcpy(helper_path, payload + sizeof(header), header.path_len);
    helper_path[header.path_len] = 0;
    memcpy(image_names, payload + sizeof(header) + header.path_len, header.images_len);
    image_names[header.images_len] = 0;
    size_t images_len = header.images_len;

    pthread_mutex_lock(&tw_ctrl.lock);
    if (tw_ctrl.handle == NULL) {
        uint8_t disk_uuid[16];
        void *existing = dlopen(helper_path, RTLD_NOLOAD);
        if (existing == NULL) {
            if (subop == MGT_H2_TW_CURRENT || subop == MGT_H2_TW_RESET) {
                *u32_out = TW_RES_OK;
                *f64_out = 1.0;
                pthread_mutex_unlock(&tw_ctrl.lock);
                return 0;
            }
            struct stat helper_stat;
            if (lstat(helper_path, &helper_stat) != 0 || !S_ISREG(helper_stat.st_mode)) {
                *u32_out = TW_RES_HELPER_MISSING;
                pthread_mutex_unlock(&tw_ctrl.lock);
                return failure(output, capacity, INSTALL_FAILURE, helper_path);
            }
            if (!mgtRdvReadFileUuid(helper_path, CPU_TYPE_ARM64, 6u, disk_uuid)
                || memcmp(disk_uuid, header.helper_uuid, 16) != 0) {
                *u32_out = TW_RES_LOAD_FAILED;
                pthread_mutex_unlock(&tw_ctrl.lock);
                return failure(output, capacity, INSTALL_FAILURE,
                               "Packaged Time Warp helper UUID does not match expected image");
            }
            void *loaded = dlopen(helper_path, RTLD_NOW | RTLD_LOCAL);
            if (loaded == NULL) {
                const char *dl_err = dlerror();
                *u32_out = TW_RES_LOAD_FAILED;
                pthread_mutex_unlock(&tw_ctrl.lock);
                return failure(output, capacity, INSTALL_FAILURE,
                               dl_err != NULL ? dl_err : "dlopen failed for Time Warp helper");
            }
            int bind_rc = bindTimeWarpExports(loaded, header.helper_uuid);
            if (bind_rc != 0) {
                *u32_out = (bind_rc == -2) ? TW_RES_LOAD_FAILED : TW_RES_LOADED_SYMBOLS_MISSING;
                pthread_mutex_unlock(&tw_ctrl.lock);
                return failure(output, capacity, INSTALL_FAILURE,
                               bind_rc == -2
                                   ? "Loaded Time Warp helper UUID does not match packaged image"
                                   : "Time Warp helper loaded without required exports");
            }
            tw_ctrl.handle = loaded;
            memcpy(tw_ctrl.uuid, header.helper_uuid, 16);
        } else {
            int bind_rc = bindTimeWarpExports(existing, header.helper_uuid);
            if (bind_rc != 0) {
                *u32_out = (bind_rc == -2) ? TW_RES_LOAD_FAILED : TW_RES_LOADED_SYMBOLS_MISSING;
                pthread_mutex_unlock(&tw_ctrl.lock);
                return failure(output, capacity, INSTALL_FAILURE,
                               bind_rc == -2
                                   ? "Loaded Time Warp helper differs from packaged image"
                                   : "Loaded Time Warp helper lacks required exports");
            }
            tw_ctrl.handle = existing;
            memcpy(tw_ctrl.uuid, header.helper_uuid, 16);
        }
    } else if (memcmp(tw_ctrl.uuid, header.helper_uuid, 16) != 0) {
        *u32_out = TW_RES_LOAD_FAILED;
        pthread_mutex_unlock(&tw_ctrl.lock);
        return failure(output, capacity, INSTALL_FAILURE,
                       "Loaded Time Warp helper differs from packaged image");
    }

    uint32_t abi = tw_ctrl.abi();
    if (abi != 2u) {
        *u32_out = TW_RES_ABI_MISMATCH;
        *f64_out = (double)abi;
        pthread_mutex_unlock(&tw_ctrl.lock);
        return failure(output, capacity, INSTALL_FAILURE, "Time Warp ABI mismatch");
    }

    int state = tw_ctrl.install_state(image_names, images_len);
    if (state == -4) {
        *u32_out = TW_RES_INSTALL_ERR;
        *f64_out = (double)state;
        pthread_mutex_unlock(&tw_ctrl.lock);
        return failure(output, capacity, INSTALL_FAILURE, "Time Warp image allowlist mismatch");
    }
    if (state == 2) {
        *u32_out = TW_RES_INSTALL_ERR;
        *f64_out = -7.0;
        pthread_mutex_unlock(&tw_ctrl.lock);
        return failure(output, capacity, INSTALL_RESTART_REQUIRED, "Partial Time Warp installation");
    }
    if (state != 0 && state != 1) {
        *u32_out = TW_RES_STATE_UNKNOWN;
        *f64_out = (double)state;
        pthread_mutex_unlock(&tw_ctrl.lock);
        return failure(output, capacity, INSTALL_RESTART_REQUIRED, "Time Warp install state is unusable");
    }

    if (subop == MGT_H2_TW_CURRENT) {
        *u32_out = TW_RES_OK;
        *f64_out = state == 1 ? tw_ctrl.get_speed() : 1.0;
        pthread_mutex_unlock(&tw_ctrl.lock);
        return 0;
    }

    if (subop == MGT_H2_TW_RESET) {
        if (state == 0) {
            *u32_out = TW_RES_OK;
            *f64_out = 1.0;
            pthread_mutex_unlock(&tw_ctrl.lock);
            return 0;
        }
        int rc = tw_ctrl.set_speed(1.0);
        if (rc != 0) {
            *u32_out = (rc == -7) ? TW_RES_INSTALL_ERR : TW_RES_SET_FAILED;
            *f64_out = (double)rc;
            pthread_mutex_unlock(&tw_ctrl.lock);
            return failure(output, capacity, rc == -7 ? INSTALL_RESTART_REQUIRED : INSTALL_FAILURE,
                           "Time Warp reset failed");
        }
        *u32_out = TW_RES_OK;
        *f64_out = tw_ctrl.get_speed();
        pthread_mutex_unlock(&tw_ctrl.lock);
        return 0;
    }

    double target_speed = header.speed;
    if (state == 0) {
        int rc = tw_ctrl.install(image_names, images_len, target_speed);
        if (rc != 0) {
            *u32_out = TW_RES_INSTALL_ERR;
            *f64_out = (double)rc;
            pthread_mutex_unlock(&tw_ctrl.lock);
            return failure(output, capacity, rc == -7 ? INSTALL_RESTART_REQUIRED : INSTALL_FAILURE,
                           "Time Warp install failed");
        }
        if (tw_ctrl.hook_mask() == 0u) {
            *u32_out = TW_RES_NO_CLOCK_BINDINGS;
            pthread_mutex_unlock(&tw_ctrl.lock);
            return failure(output, capacity, INSTALL_FAILURE, "Time Warp found no clock bindings");
        }
    } else {
        int rc = tw_ctrl.set_speed(target_speed);
        if (rc != 0) {
            *u32_out = (rc == -7) ? TW_RES_INSTALL_ERR : TW_RES_SET_FAILED;
            *f64_out = (double)rc;
            pthread_mutex_unlock(&tw_ctrl.lock);
            return failure(output, capacity, rc == -7 ? INSTALL_RESTART_REQUIRED : INSTALL_FAILURE,
                           "Time Warp set_speed failed");
        }
    }
    *u32_out = TW_RES_OK;
    *f64_out = tw_ctrl.get_speed();
    pthread_mutex_unlock(&tw_ctrl.lock);
    return 0;
}

#include "MailboxRendezvous.h"

EXPORT int MGTCommandMailboxInstall(void *state_pointer, uintptr_t base, const char *path,
                                    uint64_t hi, uint64_t lo, uintptr_t query_installer,
                                    char *output, size_t capacity) {
    int result = mgtMailboxBeginInstall(output, capacity);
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
    int result = mgtMailboxBeginInstall(output, capacity);
    if (result != 0) return result;
    result = verifyImage(base, output, capacity);
    if (result != 0) return result;
    result = verifyQueryInstaller(query_installer, output, capacity);
    if (result != 0) return result;
    if (mgt_mailbox_monotonic_ns() == 0)
        return failure(output, capacity, INSTALL_FAILURE, "Cannot read mailbox monotonic clock");
    result = installHook(base, output, capacity);
    if (result != 0) return result;
    if (socket_path != NULL && socket_path[0] != 0) {
        return mgtRdvStart(socket_path, output, capacity);
    }
    return 0;
}

EXPORT int MGTCommandMailboxStartRendezvous(const char *socket_path, char *output, size_t capacity) {
    if (output != NULL && capacity != 0) output[0] = 0;
    if (atomic_load_explicit(&hook_installed, memory_order_acquire) == 0)
        return failure(output, capacity, INSTALL_FAILURE, "Mailbox hook must be installed before starting rendezvous");
    return mgtRdvStart(socket_path, output, capacity);
}
#endif
#endif
