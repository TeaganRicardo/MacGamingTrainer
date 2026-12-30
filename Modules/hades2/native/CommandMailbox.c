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
#include <time.h>
#include "ProcessTimeWarpIdentity.h"
#define MGT_MAILBOX_RENDEZVOUS_ENABLED 1
#define MGT_MAILBOX_HAS_CONTROL 1
#define MGT_MAILBOX_CONTROL_ON_LISTENER 1
#endif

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

/* Only the two complete catalog chunks emitted by Hades2Mailbox are
 * read-only. Status can bootstrap the resident. Lua expressions, extra
 * statements, arbitrary generation strings and other limits stay journaled. */
#define MGT_LUA_OBSERVATION_SOURCE_LIMIT 128
static int mgtLuaIsObservation(const char *source, size_t length) {
    static const char start[] = "return __MacGamingTrainerV1.encodeCatalogSnapshot(\"";
    static const char page[] = "return __MacGamingTrainerV1.readCatalogPage(\"";
    static const char end[] = ",262144)";
    _Static_assert(MGT_MAILBOX_RESULT_CAPACITY == 262144, "Review the catalog wire limit");
    int paging = length >= sizeof(page) - 1 && !memcmp(source, page, sizeof(page) - 1);
    if (!paging && (length < sizeof(start) - 1 || memcmp(source, start, sizeof(start) - 1))) return 0;
    size_t pos = paging ? sizeof(page) - 1 : sizeof(start) - 1;
    if (length < pos + 32 + 1 + sizeof(end) - 1) return 0;
    for (size_t i = 0; i < 32; ++i) {
        char ch = source[pos++];
        if (!((ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f'))) return 0;
    }
    if (source[pos++] != '"') return 0;
    if (paging) {
        if (source[pos++] != ',') return 0;
        size_t first = pos;
        while (pos < length && source[pos] >= '0' && source[pos] <= '9') ++pos;
        // The Worker assembles at most 8 MiB and emits canonical decimal offsets.
        if (first == pos || pos - first > 7 || (pos - first > 1 && source[first] == '0')) return 0;
    }
    return length - pos == sizeof(end) - 1 && !memcmp(source + pos, end, sizeof(end) - 1);
}

#define MGT_MAILBOX_IMAGE_NAME "Hades"
#define MGT_LUA_CHUNK_NAME "MacGamingTrainer"
#define MGT_LUA_PREPARES_CHUNK 1
#include "LuaMailboxExecutor.h"

typedef int (*NativeQueryInstaller)(lua_State *, uintptr_t, char *, size_t);
static NativeQueryInstaller cached_query_installer;

/* Give the chunk its native queries. The game may have rebuilt its globals
 * since the last one. */
static int mgtLuaPrepareChunk(lua_State *state, char *diagnostic, size_t capacity) {
    return cached_query_installer(state, image_base, diagnostic, capacity);
}

/* The helper stays loaded for process lifetime. The trampoline uses code
 * already present in its signed text section and an ordinary data pointer;
 * it allocates no executable memory and never retains an LLDB expression. */
#if !defined(MGT_MAILBOX_RUNTIME_TEST)
#include "Arm64BootstrapArgs.h"
#include "MailboxPatch.h"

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

enum { ENTRY_PATCH_SIZE = 16 };
static void entryPatch(uint8_t bytes[ENTRY_PATCH_SIZE]) {
    mgtArm64AbsoluteJump(bytes, (uintptr_t)mgt_app_update_entry);
}

static int verifyImage(uintptr_t base, char *output, size_t capacity) {
    static const uint8_t expected_uuid[16] = { MGT_SUPPORTED_GAME_UUID_BYTES };
    int verified = mgtMailboxVerifyImage(base, UINT32_C(0x100000c), LUA_INTERFACE_RVA, expected_uuid,
                                         "Mailbox requires " MGT_SUPPORTED_GAME_DESCRIPTION, output, capacity);
    if (verified != 0) return verified;
    LuaAPI candidate;
#ifndef MGT_HADES2_DIRECT_FIXTURE
    verified = resolveLua(base, &candidate, output, capacity);
    if (verified != 0) return verified;
#else
    memset(&candidate, 0, sizeof(candidate));
#define RESOLVE_FIXTURE_API(result, name, arguments, rva, prefix) \
    candidate.name = (result (*) arguments)dlsym(RTLD_DEFAULT, "mgt_fixture_lua_" #name);
    LUA_APIS(RESOLVE_FIXTURE_API)
#undef RESOLVE_FIXTURE_API
#endif
    if (atomic_load_explicit(&hook_installed, memory_order_acquire)) {
        uint8_t expected[ENTRY_PATCH_SIZE], observed[ENTRY_PATCH_SIZE];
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

typedef struct {
    uint8_t original[ENTRY_PATCH_SIZE], patch[ENTRY_PATCH_SIZE];
} EntryPatch;

/* After verifyImage, which checked App::Update's prologue. */
static EntryPatch prepareEntryPatch(uintptr_t base) {
    EntryPatch entry;
    memcpy(entry.original, (const void *)(base + APP_UPDATE_RVA), sizeof(entry.original));
    entryPatch(entry.patch);
    mgt_app_update_resume = base + APP_UPDATE_RVA + sizeof(entry.patch);
    return entry;
}

/* Every other thread is stopped here. */
static int commitEntryPatch(uintptr_t base, const EntryPatch *entry) {
    int result = mgtPatchCode(base + APP_UPDATE_RVA, entry->patch, entry->original, sizeof(entry->patch));
    if (result != 0) return result;
    image_base = base;
    atomic_store_explicit(&hook_installed, 1, memory_order_release);
    return 0;
}

static int reportEntryPatch(int result, char *output, size_t capacity) {
    if (result == 0) return 0;
    return failure(output, capacity, result,
                   result == INSTALL_FAILURE ? "Cannot patch App::Update in executable memory"
                                             : "Cannot restore App::Update's executable protection");
}

/* Installation is called only at a verified main-thread debugger boundary,
 * with a disabled rendezvous breakpoint beyond these 16 bytes and other
 * threads stopped. The debugger retains its stop-reason lease during eval. */
static int installHook(uintptr_t base, char *output, size_t capacity) {
    if (atomic_load_explicit(&hook_installed, memory_order_acquire)) return 0;
    EntryPatch entry = prepareEntryPatch(base);
    return reportEntryPatch(commitEntryPatch(base, &entry), output, capacity);
}

static int verifyQueryInstaller(uintptr_t query_installer, char *output, size_t capacity) {
    Dl_info query_info;
    if (query_installer == 0 || !dladdr((void *)query_installer, &query_info)
        || query_info.dli_saddr != (void *)query_installer || query_info.dli_sname == NULL
        || strcmp(query_info.dli_sname, "MGTNativeEffectQueryInstall") != 0)
        return failure(output, capacity, INSTALL_FAILURE, "Native query installer is unavailable");
    cached_query_installer = (NativeQueryInstaller)query_installer;
    return 0;
}

static int mgtMailboxRendezvousInstallSlot(int slot_fd, int wake_fd, uint64_t hi, uint64_t lo,
                                           uint32_t producer_pid, char *output, size_t capacity) {
    int locked __attribute__((cleanup(mgtMailboxUnlockControl))) = 0;
    int result = mgtMailboxBeginInstallWithControlGuard(&locked, output, capacity);
    if (result == 0) result = verifyImage(image_base, output, capacity);
    if (result == 0 && cached_query_installer == NULL)
        result = failure(output, capacity, INSTALL_FAILURE, "Native query installer is unavailable");
    if (result == 0) return installLuaSlot(slot_fd, wake_fd, hi, lo, producer_pid, output, capacity);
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
    MailboxLease candidate = { slot, current, hi, lo };
    result = beginLuaLease(&candidate, output, capacity);
    if (result == 0) result = installHook(base, output, capacity);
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

#define SAFE_POINT_SEARCH_NS UINT64_C(3000000000)

typedef struct {
    MGTArm64BootstrapHeader header;
    uint8_t expected_query_uuid[16];
    char query_library_path[1024];
    char socket_path[MGT_ARM64_BOOTSTRAP_SOCKET_CAPACITY];
    char output[MGT_ARM64_BOOTSTRAP_OUTPUT_CAPACITY];
} MGTDirectBootstrapArgs;

/* Hades2Direct.swift writes this layout for Core's Arm64MachBootstrap. */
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
    MGTPatchPages pages;
    if (!mgtPatchPages(base + APP_UPDATE_RVA, ENTRY_PATCH_SIZE, &pages))
        return failure(output, capacity, INSTALL_FAILURE, "Cannot identify executable App::Update memory");
    EntryPatch entry = prepareEntryPatch(base);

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
            uintptr_t pc = read == KERN_SUCCESS ? (uintptr_t)arm_thread_state64_get_pc(state) : (uintptr_t)pages.start;
            safe = pc < pages.start || pc >= pages.start + pages.size;
        }

        int result = safe ? commitEntryPatch(base, &entry) : 0;

        for (mach_msg_type_number_t i = 0; i < suspended_count; ++i) {
            (void)thread_resume(suspended[i]);
            (void)mach_port_deallocate(mach_task_self(), suspended[i]);
        }
        (void)mach_port_deallocate(mach_task_self(), self);

        if (overflow)
            return failure(output, capacity, INSTALL_FAILURE, "Too many threads for safe-point installation");
        if (safe) return reportEntryPatch(result, output, capacity);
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
        || memcmp(mgt_rdv_self_uuid, args->header.expected_mailbox_uuid, sizeof(mgt_rdv_self_uuid)) != 0)
        return failure(output, capacity, INSTALL_FAILURE, "Loaded mailbox library UUID does not match the package");
    int result = verifyImage((uintptr_t)args->header.image_base, output, capacity);
    if (result != 0) return result;
    /* An App in another folder must not add a second copy of the library in use. */
    void *installer = (void *)cached_query_installer;
    void *query = NULL;
    if (installer == NULL) {
        query = dlopen(args->query_library_path, RTLD_NOW | RTLD_LOCAL);
        if (query == NULL) {
            const char *detail = dlerror();
            return failure(output, capacity, INSTALL_FAILURE, detail != NULL ? detail : "Cannot load native query library");
        }
        installer = dlsym(query, "MGTNativeEffectQueryInstall");
    }
    Dl_info info;
    if (installer == NULL || !dladdr(installer, &info) || info.dli_saddr != installer || info.dli_fbase == NULL)
        result = failure(output, capacity, INSTALL_FAILURE, "Native query installer is unavailable");
    else
        result = verifyDylibUuid(info.dli_fbase, args->expected_query_uuid, output, capacity);
    if (result == 0) result = verifyQueryInstaller((uintptr_t)installer, output, capacity);
    if (result != 0) {
        // Only the new acquisition belongs to this attempt. Once verified,
        // the cached installer needs its image even if a later step refuses.
        if (query != NULL) dlclose(query);
        return result;
    }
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
    result = installHookAtSafePoint((uintptr_t)args->header.image_base, args->header.deadline_ns, output, capacity);
    return result != 0 ? result : mgtRdvStartDirect(args->socket_path, output, capacity);
}

/* Thread entry for the worker's loader stub. The worker owns `args` again as
 * soon as `done` is set, so nothing touches them after that store. The lock is
 * free by then: the worker's next request may follow at once. */
EXPORT void *MGTCommandMailboxDirectEntry(void *raw_arg) {
    MGTDirectBootstrapArgs *args = (MGTDirectBootstrapArgs *)raw_arg;
    (void)pthread_detach(pthread_self());
    if (args == NULL) return NULL;
    args->header.status = args->header.version == MGT_ARM64_BOOTSTRAP_VERSION
        ? directBootstrap(args, args->output, sizeof(args->output)) : INSTALL_FAILURE;
    atomic_store_explicit(&args->header.done, 1u, memory_order_release);
    return NULL;
}

#endif
#endif
