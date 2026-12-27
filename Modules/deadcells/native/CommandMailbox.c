/* Dead Cells Route C command transport (#1722): the x86_64 game-side consumer
 * around Core's shared-memory mailbox (Native/CommandMailbox).
 *
 * Protocol entry points compile for both arm64 (producer) and x86_64 (target
 * consumer under Rosetta 2) so every shared-memory transition uses one C11
 * ABI. On x86_64 macOS inside Dead Cells:
 *   1. Verifies the four supported Mach-O images (deadcells, libhl.dylib,
 *      sdl.hdll, libSDL2-2.0.0.dylib), resolves verified HL 1.10 exports and
 *      Mach-O LC_SYMTAB locals (_cur_modules, _modules_count, _call_jit_c2hl,
 *      _call_jit_hl2c), and checks live hl_code/hl_module layout fail-closed.
 *   2. Loads the slim Direct overlay derived from the installed hlboot.dat,
 *      allocates the appended globals block within +/-2 GiB of m1->globals_data
 *      via near-address mmap probing, atomically compiles all modified
 *      functions (Boot.update + R-hooks), registers every appended pointer
 *      global as a GC root via hl_add_root, and commits 12-byte entry jumps
 *      with Rosetta-safe cache invalidation (Variant B: hl_jit_patch_method +
 *      sys_icache_invalidate(old, 12)) + hl_flush_proto. Saved 12-byte
 *      prologues are retained for clean revert on disconnect or failure.
 *   3. Rebinds sdl.hdll's SDL_GL_SwapWindow import to a thin bridge that
 *      submits claimed Core mailbox packets into the 8-global DirectOverlayABI
 *      handshake, collects Boot.update's 82-token receipts on the next frame,
 *      and fences MGT_MAILBOX_UNKNOWN (Hard Rule 2) if startedSequence ever
 *      advances without a confirmed receipt. */
#if !defined(__APPLE__)
#if !defined(_POSIX_C_SOURCE)
#define _POSIX_C_SOURCE 200809L
#endif
#if !defined(_DEFAULT_SOURCE)
#define _DEFAULT_SOURCE 1
#endif
#elif !defined(_DARWIN_C_SOURCE)
#define _DARWIN_C_SOURCE 1
#endif
#include "MailboxExports.h"
#include "SupportedBuildIdentity.h"

#if defined(MGT_MAILBOX_RUNTIME_TEST) || (defined(__APPLE__) && defined(__x86_64__) && !defined(MGT_MAILBOX_PORTABLE_TEST))
#if !defined(MGT_MAILBOX_RUNTIME_TEST)
#include <dlfcn.h>
#include <mach-o/dyld.h>
#define MGT_MAILBOX_RENDEZVOUS_ENABLED 1
#define MGT_MAILBOX_HAS_CONTROL 1
#endif
#include "DirectOverlayABI.h"
#include "SupportedRuntimeImages.h"

typedef struct {
    MGTMailboxSlot *slot;
    uint64_t hi, lo;
} MailboxLease;

#define MGT_MAILBOX_IMAGE_NAME "Dead Cells"
/* A successful Bridge receipt can be proven by a new worker's journal. */
#define MGT_MAILBOX_RETAINS_RECEIPT 1
#include "MailboxConsumer.h"
#if !defined(MGT_MAILBOX_RUNTIME_TEST)
#include "MailboxPatch.h"
#endif

#if !defined(MAP_ANON) && defined(MAP_ANONYMOUS)
#define MAP_ANON MAP_ANONYMOUS
#endif

/* Expected stock HashLink 1.10 bytecode counts (pinned to DirectOverlayABI.h
 * for Steam build 23762174; stand-in HL 1.10 tests may override at compile
 * time). */
#ifndef DC_EXPECTED_HL_VERSION
#define DC_EXPECTED_HL_VERSION DC_STOCK_HL_VERSION
#endif
#ifndef DC_EXPECTED_NTYPES
#define DC_EXPECTED_NTYPES DC_STOCK_NTYPES
#endif
#ifndef DC_EXPECTED_NGLOBALS
#define DC_EXPECTED_NGLOBALS DC_STOCK_NGLOBALS
#endif
#ifndef DC_EXPECTED_NNATIVES
#define DC_EXPECTED_NNATIVES DC_STOCK_NNATIVES
#endif
#ifndef DC_EXPECTED_NFUNCTIONS
#define DC_EXPECTED_NFUNCTIONS DC_STOCK_NFUNCTIONS
#endif
#ifndef DC_EXPECTED_NFLOATS
#define DC_EXPECTED_NFLOATS DC_STOCK_NFLOATS
#endif
#ifndef DC_EXPECTED_NCONSTANTS
#define DC_EXPECTED_NCONSTANTS DC_STOCK_NCONSTANTS
#endif
#ifndef DC_EXPECTED_BOOT_UPDATE_FINDEX
#define DC_EXPECTED_BOOT_UPDATE_FINDEX DC_BOOT_UPDATE_FINDEX
#endif

#define DC_REQUEST_HEADER_SIZE 20u
#define DC_MAX_OVERLAY_BYTES (64u * 1024u * 1024u)
#define DC_MAX_APPENDED_GLOBALS_BYTES (16u * 1024u * 1024u)
#define DC_MAX_APPENDED_GLOBALS 256u
#define DC_MAX_PATCHED_FUNCTIONS 128
#define DC_PATCH_PROLOGUE_BYTES 12u
/* How long a posted request may wait for Boot.update, which does not run while
 * the game loads. The worker gives up after 5 s and must then treat a claimed
 * request as unknown, so answer well before that even if frames are slow. */
#define DC_BRIDGE_TIMEOUT_NS UINT64_C(2000000000)

/* Definite refusals prove zero game changes. A completed but unreadable
 * response proves execution ended, not what it changed. An aborted or
 * inconsistent bridge remains poisoned (MGT_MAILBOX_UNKNOWN). */
enum {
    DC_NOT_IN_RUN = -1100,
    DC_MALFORMED = -1102,
    DC_LAYOUT_MISMATCH = -1104,
    DC_EXECUTION_ABORTED = -1105,
    DC_NOT_STARTED = -1106,
    DC_COMPLETED_UNREADABLE = -1107
};

/* Main-thread rendezvous control sub-operations (MGT_RDV_CONTROL). */
enum {
    DC_CTRL_REVERT = 1u,
    DC_CTRL_REAPPLY = 2u,
    DC_CTRL_STATUS = 3u
};

/* Mach-O constants, spelled out so portable builds need no Apple SDK. */
enum {
    DC_MH_MAGIC_64 = 0xfeedfacf,
    DC_CPU_TYPE_X86_64 = 0x01000007,
    DC_MH_EXECUTE = 2,
    DC_MH_DYLIB = 6,
    DC_MH_BUNDLE = 8,
    DC_LC_SYMTAB = 0x2,
    DC_LC_DYSYMTAB = 0xb,
    DC_LC_UUID = 0x1b,
    DC_LC_SEGMENT_64 = 0x19,
    DC_S_NON_LAZY_SYMBOL_POINTERS = 0x6,
    DC_S_LAZY_SYMBOL_POINTERS = 0x7,
    DC_INDIRECT_SYMBOL_LOCAL = 0x80000000u,
    DC_INDIRECT_SYMBOL_ABS = 0x40000000u,
    DC_N_STAB = 0xe0,
    DC_N_TYPE = 0x0e,
    DC_N_SECT = 0x0e
};

#define DC_MAX_IMPORT_SLOTS 4

typedef struct {
    uint32_t n_strx;
    uint8_t n_type;
    uint8_t n_sect;
    uint16_t n_desc;
    uint64_t n_value;
} DCNList;
_Static_assert(sizeof(DCNList) == 16, "nlist_64 layout");

typedef struct {
    uintptr_t base;
    uintptr_t slide;
    uint32_t filetype;
    uint8_t uuid[16];
    int has_uuid;
    int has_text;
    uint64_t linkedit_fileoff, linkedit_filesize;
    uintptr_t linkedit_address;
    int has_linkedit;
    uint32_t symoff, nsyms, stroff, strsize;
    int has_symtab;
    uint32_t indirectsymoff, nindirectsyms;
    int has_dysymtab;
    uint8_t *commands;
    uint32_t ncmds, sizeofcmds;
} DCMachO;

typedef void (*DCSwapWindowFn)(void *window);

typedef struct {
    uintptr_t executable, libhl, sdl_hdll, libsdl2;
    /* Verified launcher exports (deadcells). */
    HLCodeRead code_read;
    HLModuleAlloc module_alloc;
    HLJitAlloc jit_alloc;
    HLJitInit jit_init;
    HLJitFunction jit_function;
    HLJitCode jit_code;
    HLJitPatchMethod jit_patch_method;
    HLJitFree jit_free;
    /* Verified libhl.dylib exports. */
    HLTypeSize type_size;
    HLAddRoot add_root;
    HLFlushProto flush_proto;
    HLCodeFree code_free;
    HLFree free_alloc;
    HLGetThread get_thread;
    HLThrow throw_exc;
    /* Verified Mach-O LC_SYMTAB locals (deadcells). */
    hl_module ***cur_modules;
    int *modules_count;
    void **call_jit_c2hl;
    void **call_jit_hl2c;
    /* Verified live HashLink module and SDL swap target. */
    hl_module *m1;
    DCSwapWindowFn swap_window;
} DCRuntime;

typedef struct {
    int32_t *req_seq;
    const uint8_t **req_bytes;
    int32_t *req_len;
    int32_t *started_seq;
    int32_t *resp_seq;
    int32_t *resp_status;
    hl_string **resp_text;
    int32_t *frame_count;
} DCBridge;

typedef struct {
    int loaded;
    int patched;
    int count;
    int findex[DC_MAX_PATCHED_FUNCTIONS];
    void *old_entry[DC_MAX_PATCHED_FUNCTIONS];
    void *new_entry[DC_MAX_PATCHED_FUNCTIONS];
    uint8_t saved[DC_MAX_PATCHED_FUNCTIONS][DC_PATCH_PROLOGUE_BYTES];
    hl_code *c2;
    hl_module *m2;
    void *globals_block;
    size_t globals_map_size;
    int gc_roots_added;
} DCOverlay;

typedef struct {
    int active;
    MailboxLease lease;
    uint64_t mailbox_sequence;
    uint64_t posted_ns;
    uint64_t started_ns;
    int32_t transport_seq;
    int32_t frame_count_at_submit;
} DCInFlight;

static DCRuntime runtime;
static DCBridge bridge;
static DCOverlay overlay;
static DCInFlight in_flight;
static int32_t transport_sequence;
static DCSwapWindowFn original_swap_window;
static uintptr_t hook_slots[DC_MAX_IMPORT_SLOTS];
static int hook_slot_count;
static _Atomic int hook_installed;

/* Lightweight run-readiness watcher: armed by the two refusals the worker
 * reports as waiting, DC_NOT_IN_RUN (Boot.update answered DC_RESP_WAITING) and
 * DC_NOT_STARTED (Boot.update never took the request, as on a loading screen).
 * Sends a single 1-byte wake event once pr.$Game.ME and game.hero are both
 * non-NULL on a frame Boot.update ticked for: a read posted while it does not
 * tick is only refused again. The 500 ms monotonic cooldown runs across
 * re-arming, because ME and hero can be set while Boot.update still waits. */
#define DC_RUN_READY_COOLDOWN_NS UINT64_C(500000000)
typedef struct {
    int waiting_for_run;
    uint64_t last_probe_ns;
    int32_t last_frame_count; /* bridge.frame_count at arming or the last armed frame */
    int game_cls_resolved;
    int game_cls_global;
    int me_offset;
    int hero_offset;
} DCRunReadyProbe;
static DCRunReadyProbe run_ready_probe = { 0, 0, 0, 0, -1, -1, -1 };
/* Private C-owned request copy handed to Boot.update via DC_GLOBAL_REQ_BYTES,
 * keeping it immutable even if the producer mutates shared memory after post. */
static uint8_t bridge_request_buffer[MGT_MAILBOX_SOURCE_CAPACITY];
static char bridge_receipt_buffer[MGT_MAILBOX_RESULT_CAPACITY];

/* Platform shims. Runtime tests supply fake images, exports, slot writer,
 * icache flush observer, and optional near-mmap fault injection; the target
 * uses dyld, dlsym, Mach VM, sys_icache_invalidate, and POSIX mmap. */
static int dcPlatformImage(const char *file_name, uintptr_t *base);
static void *dcPlatformExport(uintptr_t image, const char *symbol);
static int dcPlatformWriteSlot(uintptr_t slot, uintptr_t expected, uintptr_t value);
static void dcPlatformFlushICache(void *address, size_t size);
static int dcPlatformAllocNearGlobals(uintptr_t anchor, size_t need, void **out_block,
                                      size_t *out_map_size, int32_t *out_delta);

/* Signed 32-bit offset check for hl_module.globals_indexes: every byte of
 * [block, block + need) must be reachable via int32_t offset from anchor. */
static int dcDeltaInRange(uintptr_t block, uintptr_t anchor, size_t need, int32_t *out_delta) {
    if (need > (size_t)INT32_MAX) return 0;
    if (block >= anchor) {
        uintptr_t diff = block - anchor;
        if (diff > (uintptr_t)INT32_MAX || need > (uintptr_t)INT32_MAX - diff) return 0;
        *out_delta = (int32_t)diff;
        return 1;
    }
    uintptr_t diff = anchor - block;
    if (diff > (uintptr_t)INT32_MAX + 1u) return 0;
    *out_delta = (int32_t)(-(int64_t)diff);
    return 1;
}

/* +/-2 GiB near-address mmap probe around m1->globals_data (proven 50/50 on
 * attempt 1 under macOS ASLR + Rosetta 2 in #1719). Never uses MAP_FIXED. */
static int dcDefaultAllocNearGlobals(uintptr_t anchor, size_t need, void **out_block,
                                     size_t *out_map_size, int32_t *out_delta) {
    long page_raw = sysconf(_SC_PAGESIZE);
    size_t page_size = page_raw > 0 ? (size_t)page_raw : 4096u;
    size_t map_size = need == 0 ? page_size : ((need + page_size - 1u) & ~(page_size - 1u));
    if (map_size == 0 || map_size < need) return 0;

    static const size_t initial_strides[] = {
        1u << 20, 2u << 20, 4u << 20, 8u << 20
    };
    const uintptr_t min_hint = (uintptr_t)UINT64_C(0x100000000);
    const uintptr_t page_mask = ~(uintptr_t)(page_size - 1u);

    for (size_t step = 0; step < sizeof(initial_strides) / sizeof(initial_strides[0]) + 124u; ++step) {
        size_t stride = step < 4u ? initial_strides[step] : (step - 3u) * (16u << 20);
        for (int sign = 0; sign < 2; ++sign) {
            uintptr_t hint = 0;
            if (sign == 0) {
                if (anchor > UINTPTR_MAX - stride) continue;
                hint = (anchor + stride) & page_mask;
            } else {
                if (anchor <= stride) continue;
                hint = (anchor - stride) & page_mask;
            }
            if (hint < min_hint) continue;
            void *mapped = mmap((void *)hint, map_size, PROT_READ | PROT_WRITE,
                                MAP_PRIVATE | MAP_ANON, -1, 0);
            if (mapped == MAP_FAILED) continue;
            int32_t delta = 0;
            if (dcDeltaInRange((uintptr_t)mapped, anchor, need, &delta)) {
                *out_block = mapped;
                *out_map_size = map_size;
                *out_delta = delta;
                return 1;
            }
            munmap(mapped, map_size);
        }
    }
    return 0;
}

#if defined(MGT_MAILBOX_RUNTIME_TEST)
/* The test owns every address it hands the consumer. */
static int dcRead(uintptr_t address, void *destination, size_t size) {
    if (address == 0 || address > UINTPTR_MAX - size) return 0;
    memcpy(destination, (const void *)address, size);
    return 1;
}
#else
static int dcRead(uintptr_t address, void *destination, size_t size) {
    return readSelf(address, destination, size);
}

static int dcPlatformImage(const char *file_name, uintptr_t *base) {
    int found = 0;
    uint32_t count = _dyld_image_count();
    for (uint32_t index = 0; index < count; ++index) {
        const char *path = _dyld_get_image_name(index);
        const struct mach_header *header = _dyld_get_image_header(index);
        if (path == NULL || header == NULL) continue;
        const char *slash = strrchr(path, '/');
        if (strcmp(slash != NULL ? slash + 1 : path, file_name) != 0) continue;
        if (found++ == 0) *base = (uintptr_t)header;
    }
    return found;
}

/* An export of exactly this loaded image, never one interposed from another.
 * Uses RTLD_MAIN_ONLY for MH_EXECUTE (dlopen(..., RTLD_NOLOAD) can fail on the
 * main executable under macOS/Rosetta) and dlopen(RTLD_NOLOAD) for dylibs. */
static void *dcPlatformExport(uintptr_t image, const char *symbol) {
    Dl_info info;
    void *address = NULL;
    if (image == (uintptr_t)_dyld_get_image_header(0)) {
        address = dlsym(RTLD_MAIN_ONLY, symbol);
    } else {
        if (!dladdr((const void *)image, &info) || (uintptr_t)info.dli_fbase != image || info.dli_fname == NULL)
            return NULL;
        void *handle = dlopen(info.dli_fname, RTLD_LAZY | RTLD_LOCAL | RTLD_NOLOAD);
        if (handle == NULL) return NULL;
        address = dlsym(handle, symbol);
        dlclose(handle);
    }
    if (address == NULL || !dladdr(address, &info) || (uintptr_t)info.dli_fbase != image) return NULL;
    return address;
}

/* Replace one import pointer in non-executable data memory. Only the game
 * main thread, which runs this, calls through sdl.hdll's pointer. */
static int dcPlatformWriteSlot(uintptr_t slot, uintptr_t expected, uintptr_t value) {
    return mgtPatchDataSlot(slot, expected, value);
}

/* #1719 Variant B: Rosetta 2 instruction-cache invalidation for 12-byte entry
 * jumps on RWX JIT pages (avoids removing PROT_EXEC across shared pages). */
static void dcPlatformFlushICache(void *address, size_t size) {
    sys_icache_invalidate(address, size);
}

static int dcPlatformAllocNearGlobals(uintptr_t anchor, size_t need, void **out_block,
                                      size_t *out_map_size, int32_t *out_delta) {
    return dcDefaultAllocNearGlobals(anchor, need, out_block, out_map_size, out_delta);
}
#endif

/* -------------------- Mach-O image & symbol parsing -------------------- */

static void dcReleaseMachO(DCMachO *image) {
    free(image->commands);
    image->commands = NULL;
}

static int dcParseMachO(uintptr_t base, DCMachO *image) {
    memset(image, 0, sizeof(*image));
    uint32_t header[8];
    if (base == 0 || !dcRead(base, header, sizeof(header)) || header[0] != DC_MH_MAGIC_64
        || header[1] != DC_CPU_TYPE_X86_64 || header[5] > 65536 || header[4] > header[5] / 8)
        return 0;
    image->base = base;
    image->filetype = header[3];
    image->ncmds = header[4];
    image->sizeofcmds = header[5];
    image->commands = malloc(header[5] == 0 ? 1 : header[5]);
    if (image->commands == NULL || !dcRead(base + sizeof(header), image->commands, header[5])) {
        dcReleaseMachO(image);
        return 0;
    }
    uint32_t offset = 0;
    uint64_t text_vmaddr = 0, linkedit_vmaddr = 0;
    for (uint32_t index = 0; index < image->ncmds; ++index) {
        uint32_t command[2];
        if (image->sizeofcmds - offset < sizeof(command)) goto invalid;
        memcpy(command, image->commands + offset, sizeof(command));
        if (command[1] < sizeof(command) || command[1] > image->sizeofcmds - offset) goto invalid;
        const uint8_t *body = image->commands + offset;
        if (command[0] == DC_LC_UUID) {
            if (command[1] != 24 || image->has_uuid) goto invalid;
            memcpy(image->uuid, body + 8, 16);
            image->has_uuid = 1;
        } else if (command[0] == DC_LC_SEGMENT_64) {
            if (command[1] < 72) goto invalid;
            char name[17] = {0};
            uint64_t vmaddr, fileoff, filesize;
            memcpy(name, body + 8, 16);
            memcpy(&vmaddr, body + 24, sizeof(vmaddr));
            memcpy(&fileoff, body + 40, sizeof(fileoff));
            memcpy(&filesize, body + 48, sizeof(filesize));
            if (strcmp(name, "__TEXT") == 0) {
                if (image->has_text || fileoff != 0) goto invalid;
                text_vmaddr = vmaddr;
                image->has_text = 1;
            } else if (strcmp(name, "__LINKEDIT") == 0) {
                if (image->has_linkedit) goto invalid;
                linkedit_vmaddr = vmaddr;
                image->linkedit_fileoff = fileoff;
                image->linkedit_filesize = filesize;
                image->has_linkedit = 1;
            }
        } else if (command[0] == DC_LC_SYMTAB) {
            if (command[1] < 24 || image->has_symtab) goto invalid;
            memcpy(&image->symoff, body + 8, 4);
            memcpy(&image->nsyms, body + 12, 4);
            memcpy(&image->stroff, body + 16, 4);
            memcpy(&image->strsize, body + 20, 4);
            image->has_symtab = 1;
        } else if (command[0] == DC_LC_DYSYMTAB) {
            if (command[1] < 80 || image->has_dysymtab) goto invalid;
            memcpy(&image->indirectsymoff, body + 56, 4);
            memcpy(&image->nindirectsyms, body + 60, 4);
            image->has_dysymtab = 1;
        }
        offset += command[1];
    }
    if (!image->has_text || base < text_vmaddr) goto invalid;
    image->slide = base - (uintptr_t)text_vmaddr;
    if (image->has_linkedit) {
        image->linkedit_address = image->slide + (uintptr_t)linkedit_vmaddr;
    }
    return 1;
invalid:
    dcReleaseMachO(image);
    return 0;
}

static const uint8_t *dcLinkedit(const DCMachO *image, uint64_t offset, uint64_t size) {
    if (!image->has_linkedit || size == 0 || offset < image->linkedit_fileoff
        || offset - image->linkedit_fileoff > image->linkedit_filesize
        || size > image->linkedit_filesize - (offset - image->linkedit_fileoff))
        return NULL;
    uintptr_t address = image->linkedit_address + (uintptr_t)(offset - image->linkedit_fileoff);
    uint8_t probe;
    if (!dcRead(address, &probe, 1) || !dcRead(address + (uintptr_t)size - 1, &probe, 1)) return NULL;
    return (const uint8_t *)address;
}

static int dcSymbolNamed(const DCMachO *image, const uint8_t *strings, uint32_t strx, const char *name) {
    size_t length = strlen(name);
    return strx < image->strsize && image->strsize - strx > length
        && memcmp(strings + strx, name, length + 1) == 0;
}

static int dcFindDefinedSymbol(const DCMachO *image, const char *name, uintptr_t *address) {
    if (!image->has_symtab || image->nsyms == 0) return 0;
    const DCNList *symbols = (const DCNList *)dcLinkedit(image, image->symoff, (uint64_t)image->nsyms * sizeof(DCNList));
    const uint8_t *strings = dcLinkedit(image, image->stroff, image->strsize);
    if (symbols == NULL || strings == NULL) return 0;
    int found = 0;
    for (uint32_t index = 0; index < image->nsyms; ++index) {
        DCNList symbol;
        memcpy(&symbol, symbols + index, sizeof(symbol));
        if ((symbol.n_type & DC_N_STAB) || (symbol.n_type & DC_N_TYPE) != DC_N_SECT) continue;
        if (!dcSymbolNamed(image, strings, symbol.n_strx, name)) continue;
        if (found++) return 0;
        *address = image->slide + (uintptr_t)symbol.n_value;
    }
    return found == 1;
}

static int dcFindImportSlots(const DCMachO *image, const char *name, uintptr_t *slots, int capacity) {
    if (!image->has_symtab || !image->has_dysymtab || image->nsyms == 0 || image->nindirectsyms == 0) return -1;
    const DCNList *symbols = (const DCNList *)dcLinkedit(image, image->symoff, (uint64_t)image->nsyms * sizeof(DCNList));
    const uint8_t *strings = dcLinkedit(image, image->stroff, image->strsize);
    const uint8_t *indirect = dcLinkedit(image, image->indirectsymoff, (uint64_t)image->nindirectsyms * 4u);
    if (symbols == NULL || strings == NULL || indirect == NULL) return -1;
    int found = 0;
    uint32_t offset = 0;
    for (uint32_t index = 0; index < image->ncmds; ++index) {
        uint32_t command[2];
        memcpy(command, image->commands + offset, sizeof(command));
        const uint8_t *body = image->commands + offset;
        offset += command[1];
        if (command[0] != DC_LC_SEGMENT_64) continue;
        uint32_t nsects;
        memcpy(&nsects, body + 64, sizeof(nsects));
        if (nsects > (command[1] - 72) / 80) return -1;
        for (uint32_t section = 0; section < nsects; ++section) {
            const uint8_t *row = body + 72 + section * 80;
            uint64_t address, size;
            uint32_t flags, first;
            memcpy(&address, row + 32, sizeof(address));
            memcpy(&size, row + 40, sizeof(size));
            memcpy(&flags, row + 64, sizeof(flags));
            memcpy(&first, row + 68, sizeof(first));
            uint32_t type = flags & 0xff;
            if (type != DC_S_LAZY_SYMBOL_POINTERS && type != DC_S_NON_LAZY_SYMBOL_POINTERS) continue;
            uint64_t count = size / sizeof(uintptr_t);
            if (size % sizeof(uintptr_t) || first > image->nindirectsyms || count > image->nindirectsyms - first)
                return -1;
            for (uint64_t entry = 0; entry < count; ++entry) {
                uint32_t symbol_index;
                memcpy(&symbol_index, indirect + 4u * (first + entry), sizeof(symbol_index));
                if (symbol_index & (DC_INDIRECT_SYMBOL_LOCAL | DC_INDIRECT_SYMBOL_ABS)) continue;
                if (symbol_index >= image->nsyms) return -1;
                DCNList symbol;
                memcpy(&symbol, symbols + symbol_index, sizeof(symbol));
                if (!dcSymbolNamed(image, strings, symbol.n_strx, name)) continue;
                if (found == capacity) return -1;
                slots[found++] = image->slide + (uintptr_t)(address + entry * sizeof(uintptr_t));
            }
        }
    }
    return found;
}

static int dcVerifyImage(const char *file_name, uintptr_t base, const uint8_t expected[16], int executable,
                         DCMachO *image, char *output, size_t capacity) {
    char message[160];
    if (!executable) {
        int loaded = dcPlatformImage(file_name, &base);
        if (loaded != 1) {
            snprintf(message, sizeof(message), "Dead Cells requires exactly one loaded %s", file_name);
            return failure(output, capacity, INSTALL_FAILURE, message);
        }
    }
    if (!dcParseMachO(base, image)) {
        snprintf(message, sizeof(message), "Unsupported or unreadable %s image header", file_name);
        return failure(output, capacity, INSTALL_FAILURE, message);
    }
    int kind_matches = executable ? image->filetype == DC_MH_EXECUTE
                                  : image->filetype == DC_MH_DYLIB || image->filetype == DC_MH_BUNDLE;
    if (!kind_matches || !image->has_uuid || memcmp(image->uuid, expected, 16) != 0) {
        dcReleaseMachO(image);
        snprintf(message, sizeof(message), "Mailbox requires the supported %s of " MGT_SUPPORTED_GAME_DESCRIPTION,
                 file_name);
        return failure(output, capacity, INSTALL_FAILURE, message);
    }
    return 0;
}

/* -------------------- HashLink 1.10 verification & JIT -------------------- */

static int dcNameEquals(const hl_uchar *name, const char *ascii) {
    if (name == NULL) return 0;
    size_t index = 0;
    for (; ascii[index] != 0; ++index)
        if (name[index] != (unsigned char)ascii[index]) return 0;
    return name[index] == 0;
}

static int dcClassNamed(const hl_type *type, const char *name) {
    return type != NULL && type->kind == HL_HOBJ && type->obj != NULL && dcNameEquals(type->obj->name, name);
}

static int dcSameTypeIndex(const hl_code *a, const hl_type *ta, const hl_code *b, const hl_type *tb) {
    if (ta == NULL || tb == NULL) return 0;
    ptrdiff_t ia = ta - a->types;
    ptrdiff_t ib = tb - b->types;
    return ia >= 0 && ia < a->ntypes && ib >= 0 && ib < b->ntypes && ia == ib;
}

/* Resolve the launcher's LC_SYMTAB locals (_cur_modules, _modules_count,
 * _call_jit_c2hl, _call_jit_hl2c) and prove the live hl_module/hl_code
 * matches the pinned HashLink 1.10 hlboot.dat layout. Changes nothing. */
static int dcResolveModule(const DCMachO *executable, DCRuntime *candidate, char *output, size_t capacity) {
    uintptr_t cur_modules_addr = 0, modules_count_addr = 0, c2hl_addr = 0, hl2c_addr = 0;
    if (!dcFindDefinedSymbol(executable, "_cur_modules", &cur_modules_addr))
        return failure(output, capacity, INSTALL_FAILURE, "Cannot find _cur_modules in deadcells");
    if (!dcFindDefinedSymbol(executable, "_modules_count", &modules_count_addr))
        return failure(output, capacity, INSTALL_FAILURE, "Cannot find _modules_count in deadcells");
    if (!dcFindDefinedSymbol(executable, "_call_jit_c2hl", &c2hl_addr))
        return failure(output, capacity, INSTALL_FAILURE, "Cannot find _call_jit_c2hl in deadcells");
    if (!dcFindDefinedSymbol(executable, "_call_jit_hl2c", &hl2c_addr))
        return failure(output, capacity, INSTALL_FAILURE, "Cannot find _call_jit_hl2c in deadcells");

    int count = 0;
    uintptr_t modules = 0, module_ptr = 0;
    void *c2hl_val = NULL, *hl2c_val = NULL;
    if (!dcRead(modules_count_addr, &count, sizeof(count)) || count != 1)
        return failure(output, capacity, INSTALL_FAILURE, "Dead Cells must run exactly one HashLink module");
    if (!dcRead(c2hl_addr, &c2hl_val, sizeof(c2hl_val)) || !dcRead(hl2c_addr, &hl2c_val, sizeof(hl2c_val)))
        return failure(output, capacity, INSTALL_FAILURE, "Cannot read HashLink JIT trampoline locals");

    hl_module m1;
    hl_code c1;
    if (!dcRead(cur_modules_addr, &modules, sizeof(modules)) || modules == 0
        || !dcRead(modules, &module_ptr, sizeof(module_ptr)) || module_ptr == 0
        || !dcRead(module_ptr, &m1, sizeof(m1)) || m1.code == NULL
        || !dcRead((uintptr_t)m1.code, &c1, sizeof(c1)))
        return failure(output, capacity, INSTALL_FAILURE, "HashLink module is not loaded yet");

    if (m1.globals_indexes == NULL || m1.globals_data == NULL || m1.functions_ptrs == NULL
        || m1.functions_indexes == NULL)
        return failure(output, capacity, INSTALL_FAILURE, "HashLink module tables are incomplete");

    if (c1.version != DC_EXPECTED_HL_VERSION
#if !defined(DC_SKIP_PINNED_STOCK_COUNTS)
        || c1.ntypes != DC_EXPECTED_NTYPES || c1.nglobals != DC_EXPECTED_NGLOBALS
        || c1.nnatives != DC_EXPECTED_NNATIVES || c1.nfunctions != DC_EXPECTED_NFUNCTIONS
        || c1.nfloats != DC_EXPECTED_NFLOATS || c1.nconstants != DC_EXPECTED_NCONSTANTS
#endif
        || c1.ntypes <= 0 || c1.nglobals < 0 || c1.nnatives < 0 || c1.nfunctions <= 0
        || c1.types == NULL || c1.functions == NULL
        || (c1.nglobals > 0 && c1.globals == NULL)
        || (c1.nnatives > 0 && c1.natives == NULL))
        return failure(output, capacity, INSTALL_FAILURE, "Loaded HashLink bytecode is not the supported hlboot.dat");

    hl_type t_probe;
    hl_function f_probe;
    if (!dcRead((uintptr_t)c1.types, &t_probe, sizeof(t_probe))
        || !dcRead((uintptr_t)(c1.types + c1.ntypes - 1), &t_probe, sizeof(t_probe))
        || !dcRead((uintptr_t)c1.functions, &f_probe, sizeof(f_probe))
        || !dcRead((uintptr_t)(c1.functions + c1.nfunctions - 1), &f_probe, sizeof(f_probe)))
        return failure(output, capacity, INSTALL_FAILURE, "HashLink code tables are not readable");

    candidate->cur_modules = (hl_module ***)cur_modules_addr;
    candidate->modules_count = (int *)modules_count_addr;
    candidate->call_jit_c2hl = (void **)c2hl_addr;
    candidate->call_jit_hl2c = (void **)hl2c_addr;
    candidate->m1 = (hl_module *)module_ptr;
    return 0;
}

/* Prove every image, resolve all HL 1.10 launcher/libhl exports and Mach-O
 * LC_SYMTAB locals, verify m1/c1 layout, and locate sdl.hdll import slots.
 * Mutates nothing. */
static int dcVerify(uintptr_t base, DCRuntime *candidate, uintptr_t *slots, int *slot_count,
                    char *output, size_t capacity) {
    static const uint8_t executable_uuid[16] = { MGT_SUPPORTED_GAME_UUID_BYTES };
    static const uint8_t libhl_uuid[16] = { DC_LIBHL_UUID_BYTES };
    static const uint8_t sdl_hdll_uuid[16] = { DC_SDL_HDLL_UUID_BYTES };
    static const uint8_t libsdl2_uuid[16] = { DC_LIBSDL2_UUID_BYTES };
    memset(candidate, 0, sizeof(*candidate));
    DCMachO executable, libhl, sdl_hdll, libsdl2;
    int result = dcVerifyImage("deadcells", base, executable_uuid, 1, &executable, output, capacity);
    if (result != 0) return result;
    result = dcVerifyImage(DC_LIBHL_NAME, 0, libhl_uuid, 0, &libhl, output, capacity);
    if (result != 0) goto release_executable;
    result = dcVerifyImage(DC_SDL_HDLL_NAME, 0, sdl_hdll_uuid, 0, &sdl_hdll, output, capacity);
    if (result != 0) goto release_libhl;
    result = dcVerifyImage(DC_LIBSDL2_NAME, 0, libsdl2_uuid, 0, &libsdl2, output, capacity);
    if (result != 0) goto release_sdl_hdll;
    candidate->executable = executable.base;
    candidate->libhl = libhl.base;
    candidate->sdl_hdll = sdl_hdll.base;
    candidate->libsdl2 = libsdl2.base;

#define RESOLVE_EXE(field, type, symbol) \
    if ((candidate->field = (type)dcPlatformExport(executable.base, symbol)) == NULL) { \
        result = failure(output, capacity, INSTALL_FAILURE, "deadcells does not export " symbol); \
        goto release_all; \
    }
    RESOLVE_EXE(code_read, HLCodeRead, "hl_code_read")
    RESOLVE_EXE(module_alloc, HLModuleAlloc, "hl_module_alloc")
    RESOLVE_EXE(jit_alloc, HLJitAlloc, "hl_jit_alloc")
    RESOLVE_EXE(jit_init, HLJitInit, "hl_jit_init")
    RESOLVE_EXE(jit_function, HLJitFunction, "hl_jit_function")
    RESOLVE_EXE(jit_code, HLJitCode, "hl_jit_code")
    RESOLVE_EXE(jit_patch_method, HLJitPatchMethod, "hl_jit_patch_method")
    RESOLVE_EXE(jit_free, HLJitFree, "hl_jit_free")
    RESOLVE_EXE(code_free, HLCodeFree, "hl_code_free")
#undef RESOLVE_EXE

#define RESOLVE_LIBHL(field, type, symbol) \
    if ((candidate->field = (type)dcPlatformExport(libhl.base, symbol)) == NULL) { \
        result = failure(output, capacity, INSTALL_FAILURE, "libhl does not export " symbol); \
        goto release_all; \
    }
    RESOLVE_LIBHL(type_size, HLTypeSize, "hl_type_size")
    RESOLVE_LIBHL(add_root, HLAddRoot, "hl_add_root")
    RESOLVE_LIBHL(flush_proto, HLFlushProto, "hl_flush_proto")
    RESOLVE_LIBHL(free_alloc, HLFree, "hl_free")
    RESOLVE_LIBHL(get_thread, HLGetThread, "hl_get_thread")
    RESOLVE_LIBHL(throw_exc, HLThrow, "hl_throw")
#undef RESOLVE_LIBHL

    candidate->swap_window = (DCSwapWindowFn)dcPlatformExport(libsdl2.base, "SDL_GL_SwapWindow");
    if (candidate->swap_window == NULL) {
        result = failure(output, capacity, INSTALL_FAILURE, "libSDL2 does not export SDL_GL_SwapWindow");
        goto release_all;
    }
    *slot_count = dcFindImportSlots(&sdl_hdll, "_SDL_GL_SwapWindow", slots, DC_MAX_IMPORT_SLOTS);
    if (*slot_count <= 0) {
        result = failure(output, capacity, INSTALL_FAILURE, "sdl.hdll has no readable SDL_GL_SwapWindow import");
        goto release_all;
    }
    result = dcResolveModule(&executable, candidate, output, capacity);

release_all:
    dcReleaseMachO(&libsdl2);
release_sdl_hdll:
    dcReleaseMachO(&sdl_hdll);
release_libhl:
    dcReleaseMachO(&libhl);
release_executable:
    dcReleaseMachO(&executable);
    return result;
}

/* Verify that parsed slim overlay c2 matches live stock c1 byte-for-byte in
 * every invariant required for in-process HL 1.10 hot patching, validates the
 * 8 DirectOverlayABI bridge globals, and extracts the list of modified
 * functions (every function with nops > 0). Changes nothing. */
static int dcVerifyOverlayParity(const hl_code *c1, const hl_code *c2, int *out_findexes, int *out_count,
                                 char *output, size_t capacity) {
    if (c2->version != c1->version || c2->ntypes != c1->ntypes || c2->nnatives != c1->nnatives
        || c2->nfunctions != c1->nfunctions || c2->nfloats != c1->nfloats
        || c2->nconstants != c1->nconstants || c2->entrypoint != c1->entrypoint)
        return failure(output, capacity, INSTALL_FAILURE, "Direct overlay header counts do not match stock hlboot.dat");

    if (c2->nints < c1->nints || c2->nstrings < c1->nstrings
        || c2->nglobals < c1->nglobals + DC_DIRECT_BRIDGE_GLOBAL_COUNT)
        return failure(output, capacity, INSTALL_FAILURE,
                       "Direct overlay is missing appended ints, strings, or bridge globals");
    if (c2->nglobals > c1->nglobals + (int)DC_MAX_APPENDED_GLOBALS)
        return failure(output, capacity, INSTALL_FAILURE,
                       "Direct overlay has too many appended globals");

    for (int i = 0; i < c1->ntypes; ++i) {
        const hl_type *t1 = c1->types + i;
        const hl_type *t2 = c2->types + i;
        if (t1->kind != t2->kind)
            return failure(output, capacity, INSTALL_FAILURE, "Direct overlay altered a HashLink type kind");
        if (t1->kind == HL_HFUN || t1->kind == HL_HMETHOD) {
            if (t1->fun == NULL || t2->fun == NULL || t1->fun->nargs != t2->fun->nargs
                || !dcSameTypeIndex(c1, t1->fun->ret, c2, t2->fun->ret))
                return failure(output, capacity, INSTALL_FAILURE, "Direct overlay altered a function type signature");
            for (int a = 0; a < t1->fun->nargs; ++a) {
                if (!dcSameTypeIndex(c1, t1->fun->args[a], c2, t2->fun->args[a]))
                    return failure(output, capacity, INSTALL_FAILURE,
                                   "Direct overlay altered a function type argument");
            }
        } else if (t1->kind == HL_HENUM) {
            if (t1->tenum == NULL || t2->tenum == NULL || t1->tenum->nconstructs != t2->tenum->nconstructs)
                return failure(output, capacity, INSTALL_FAILURE, "Direct overlay altered an enum construct count");
            for (int k = 0; k < t1->tenum->nconstructs; ++k) {
                const hl_enum_construct *k1 = t1->tenum->constructs + k;
                const hl_enum_construct *k2 = t2->tenum->constructs + k;
                if (k1->nparams != k2->nparams)
                    return failure(output, capacity, INSTALL_FAILURE, "Direct overlay altered an enum construct arity");
                for (int p = 0; p < k1->nparams; ++p) {
                    if (!dcSameTypeIndex(c1, k1->params[p], c2, k2->params[p]))
                        return failure(output, capacity, INSTALL_FAILURE,
                                       "Direct overlay altered an enum construct parameter type");
                }
            }
        } else if (t1->kind == HL_HOBJ || t1->kind == HL_HSTRUCT) {
            if (t1->obj == NULL || t2->obj == NULL || t1->obj->nfields != t2->obj->nfields
                || t1->obj->nproto != t2->obj->nproto || t1->obj->nbindings != t2->obj->nbindings)
                return failure(output, capacity, INSTALL_FAILURE, "Direct overlay altered an object type layout");
        }
    }

    for (int i = 0; i < c1->nglobals; ++i) {
        if (!dcSameTypeIndex(c1, c1->globals[i], c2, c2->globals[i]))
            return failure(output, capacity, INSTALL_FAILURE, "Direct overlay altered a stock global type");
    }

    static const hl_type_kind expected_bridge[DC_DIRECT_BRIDGE_GLOBAL_COUNT] = {
        HL_HI32, HL_HBYTES, HL_HI32, HL_HI32, HL_HI32, HL_HI32, HL_HOBJ, HL_HI32
    };
    for (int b = 0; b < DC_DIRECT_BRIDGE_GLOBAL_COUNT; ++b) {
        const hl_type *gt = c2->globals[c1->nglobals + b];
        if (gt == NULL || gt->kind != expected_bridge[b])
            return failure(output, capacity, INSTALL_FAILURE, "Direct overlay bridge global ABI mismatch");
        if (b == DC_GLOBAL_RESP_TEXT) {
            ptrdiff_t idx = gt - c2->types;
            if (idx < 0 || idx >= c1->ntypes || !dcClassNamed(c1->types + idx, "String"))
                return failure(output, capacity, INSTALL_FAILURE,
                               "Direct overlay responseText bridge global is not String");
        }
    }
    for (int i = c1->nglobals; i < c2->nglobals; ++i) {
        if (c2->globals[i] == NULL || c2->globals[i]->kind == HL_HFUN)
            return failure(output, capacity, INSTALL_FAILURE,
                           "Direct overlay contains an unsupported appended HFUN global");
    }

    int count = 0;
    int has_boot_update = 0;
    int total_slots = c1->nfunctions + c1->nnatives;
    for (int i = 0; i < c1->nfunctions; ++i) {
        const hl_function *f1 = c1->functions + i;
        const hl_function *f2 = c2->functions + i;
        if (f1->findex != f2->findex || f2->findex < 0 || f2->findex >= total_slots
            || !dcSameTypeIndex(c1, f1->type, c2, f2->type))
            return failure(output, capacity, INSTALL_FAILURE,
                           "Direct overlay altered function order, findex, or signature");
        if (f2->nops > 0) {
            if (count >= DC_MAX_PATCHED_FUNCTIONS)
                return failure(output, capacity, INSTALL_FAILURE, "Direct overlay exceeds maximum patched functions");
            out_findexes[count++] = f2->findex;
            if (f2->findex == DC_EXPECTED_BOOT_UPDATE_FINDEX) has_boot_update = 1;
        }
    }
    if (count == 0)
        return failure(output, capacity, INSTALL_FAILURE, "Direct overlay contains no patched functions");
#if !defined(DC_SKIP_PINNED_STOCK_COUNTS)
    if (!has_boot_update)
        return failure(output, capacity, INSTALL_FAILURE, "Direct overlay is missing Boot.update (fn 6130)");
#else
    (void)has_boot_update;
#endif
    *out_count = count;
    return 0;
}

static void dcFlushAllProtos(const DCRuntime *rt) {
    hl_code *c1 = rt->m1->code;
    for (int i = 0; i < c1->ntypes; ++i) {
        hl_type *t = c1->types + i;
        /* Only call hl_flush_proto when hl_get_obj_proto has already populated
         * rt->methods/bindings (HashLink 1.10 obj.c:395 checks !rt, not !rt->methods,
         * so calling hl_flush_proto on a class that ran hl_get_obj_rt without
         * hl_get_obj_proto dereferences NULL rt->bindings[i].ptr). */
        if ((t->kind == HL_HOBJ || t->kind == HL_HSTRUCT) && t->obj != NULL
            && t->obj->rt != NULL && t->obj->rt->methods != NULL)
            rt->flush_proto(t);
    }
}

/* Commit 12-byte entry jumps (Variant B: hl_jit_patch_method +
 * sys_icache_invalidate(old, 12)) followed by hl_flush_proto.
 * Callers must run on the game main thread at a stopped frame boundary; the
 * 12-byte writes are not atomic against another thread executing a target. */
static void dcCommitOverlayEntries(const DCRuntime *rt) {
    hl_module *m1 = rt->m1;
    for (int k = 0; k < overlay.count; ++k) {
        int fi = overlay.findex[k];
        m1->functions_ptrs[fi] = overlay.new_entry[k];
        rt->jit_patch_method(overlay.old_entry[k], m1->functions_ptrs + fi);
        dcPlatformFlushICache(overlay.old_entry[k], DC_PATCH_PROLOGUE_BYTES);
    }
    dcFlushAllProtos(rt);
    overlay.patched = 1;
}

/* Restore all saved 12-byte prologues + m1->functions_ptrs + hl_flush_proto.
 * Same main-thread stopped-boundary requirement as dcCommitOverlayEntries.
 * Never frees c2, m2, jit_code, or the GC-rooted globals block. */
static int dcRevertOverlay(const DCRuntime *rt) {
    if (!overlay.loaded || !overlay.patched || rt->m1 == NULL) return 0;
    hl_module *m1 = rt->m1;
    if (bridge.req_bytes != NULL) *bridge.req_bytes = NULL;
    if (bridge.req_len != NULL) *bridge.req_len = 0;
    for (int k = overlay.count - 1; k >= 0; --k) {
        int fi = overlay.findex[k];
        memcpy(overlay.old_entry[k], overlay.saved[k], DC_PATCH_PROLOGUE_BYTES);
        dcPlatformFlushICache(overlay.old_entry[k], DC_PATCH_PROLOGUE_BYTES);
        m1->functions_ptrs[fi] = overlay.old_entry[k];
    }
    dcFlushAllProtos(rt);
    overlay.patched = 0;
    run_ready_probe.waiting_for_run = 0;
    run_ready_probe.last_probe_ns = 0;
    return overlay.count;
}

/* Re-apply already-compiled overlay entries after a clean revert. */
static int dcReapplyOverlay(const DCRuntime *rt, char *output, size_t capacity) {
    if (!overlay.loaded)
        return failure(output, capacity, INSTALL_FAILURE, "Direct overlay is not loaded");
    if (overlay.patched) return 0;
    hl_module *m1 = rt->m1;
    for (int k = 0; k < overlay.count; ++k) {
        uint8_t current[DC_PATCH_PROLOGUE_BYTES];
        if (m1->functions_ptrs[overlay.findex[k]] != overlay.old_entry[k]
            || !dcRead((uintptr_t)overlay.old_entry[k], current, sizeof(current))
            || memcmp(current, overlay.saved[k], sizeof(current)) != 0)
            return failure(output, capacity, INSTALL_RESTART_REQUIRED,
                           "Stock HashLink entry prologues changed since revert");
    }
    dcCommitOverlayEntries(rt);
    return 0;
}

static int dcFindCompareFindex(const hl_type *t) {
    if (t == NULL || (t->kind != HL_HOBJ && t->kind != HL_HSTRUCT) || t->obj == NULL || t->obj->proto == NULL)
        return -1;
    const hl_type_obj *o = t->obj;
    const hl_module_context *m = o->m;
    if (m == NULL || m->functions_types == NULL) return -1;
    int found = -1;
    for (int i = 0; i < o->nproto; ++i) {
        if (!dcNameEquals(o->proto[i].name, "__compare")) continue;
        int findex = o->proto[i].findex;
        if (findex < 0) continue;
        hl_type *ft = m->functions_types[findex];
        /* Mirror obj.c:265-268: only a __compare with (?, HDYN) -> HI32
         * receives compareFun and is passed to op_call_fun by jit.c. */
        if (ft == NULL || ft->kind != HL_HFUN || ft->fun == NULL || ft->fun->nargs != 2
            || ft->fun->args == NULL || ft->fun->args[1] == NULL || ft->fun->args[1]->kind != HL_HDYN
            || ft->fun->ret == NULL || ft->fun->ret->kind != HL_HI32)
            continue;
        found = findex;
    }
    return found;
}

static void dcUseStockType(const hl_code *c1, const hl_code *c2, hl_type **type) {
    *type = c1->types + (*type - c2->types);
}

/* Point every type reference in the overlay bytecode at the running module's
 * hl_type, so both sides share one hl_type per class. Copying the structs is
 * not enough: vobj_proto and mark_bits live in hl_type itself, and
 * hl_alloc_obj fills vobj_proto only for the hl_type that first instantiates
 * the class (the runtime object it checks is shared). With two copies, the
 * other side's objects keep a NULL method table and crash on their first
 * method call.
 * dcVerifyOverlayParity has already matched both type tables index by index. */
static void dcUseStockTypes(const hl_code *c1, hl_code *c2) {
    for (int i = 0; i < c2->nglobals; ++i) dcUseStockType(c1, c2, &c2->globals[i]);
    for (int i = 0; i < c2->nnatives; ++i) dcUseStockType(c1, c2, &c2->natives[i].t);
    for (int i = 0; i < c2->nfunctions; ++i) {
        hl_function *f = c2->functions + i;
        dcUseStockType(c1, c2, &f->type);
        for (int r = 0; r < f->nregs; ++r) dcUseStockType(c1, c2, &f->regs[r]);
    }
    c2->types = c1->types;
}

typedef struct {
    hl_runtime_obj *rt;
    void *saved_compare_fun;
} DCSavedCompareFun;

static void dcRestoreCompareFuns(DCSavedCompareFun *saved, int count) {
    for (int r = 0; r < count; ++r) saved[r].rt->compareFun = saved[r].saved_compare_fun;
}

static void dcFreeModuleJitDebug(hl_module *m2, const int *findexes, int nf) {
    if (m2 == NULL || m2->jit_debug == NULL) return;
    for (int k = 0; k < nf; ++k) {
        int idx = m2->functions_indexes[findexes[k]];
        if (idx >= 0 && m2->code != NULL && idx < m2->code->nfunctions)
            free(m2->jit_debug[idx].offsets);
    }
    free(m2->jit_debug);
    m2->jit_debug = NULL;
}

/* Atomically parse, verify, near-allocate appended globals, JIT-compile all
 * patched functions, register GC roots, and commit 12-byte entry jumps.
 * Every failure path restores temporary live mutations and releases partial
 * allocations before returning. */
static int dcCompileAndCommitOverlay(const DCRuntime *rt, const uint8_t *overlay_bytes, size_t overlay_size,
                                     char *output, size_t capacity) {
    if (overlay_bytes == NULL || overlay_size == 0 || overlay_size > DC_MAX_OVERLAY_BYTES
        || overlay_size > (size_t)INT32_MAX)
        return failure(output, capacity, INSTALL_FAILURE, "Direct overlay buffer is empty or exceeds size limit");

    hl_module *m1 = rt->m1;
    hl_code *c1 = m1->code;
    hl_code *c2 = NULL;
    hl_module *m2 = NULL;
    int *gidx = NULL;
    void *block = NULL;
    size_t map_size = 0;
    int block_mapped = 0;
    DCSavedCompareFun *volatile saved_cmp = NULL;
    volatile int saved_cmp_count = 0;
    int saved_cmp_cap = 0;
    jit_ctx *volatile ctx = NULL;
    int status = INSTALL_FAILURE;
    int findexes[DC_MAX_PATCHED_FUNCTIONS];
    int nf = 0;
    void *old_entries[DC_MAX_PATCHED_FUNCTIONS];
    uint8_t saved_prologues[DC_MAX_PATCHED_FUNCTIONS][DC_PATCH_PROLOGUE_BYTES];
    void *old_c2hl = *rt->call_jit_c2hl;
    void *old_hl2c = *rt->call_jit_hl2c;
    DCHLThreadInfo *thread = rt->get_thread != NULL ? rt->get_thread() : NULL;
    DCHLTrapCtx *previous_trap = thread != NULL ? thread->trap_current : NULL;
    DCHLTrapCtx trap;
    volatile int trap_installed = 0;
    int trapped = 0;

    char *err = NULL;
    c2 = rt->code_read(overlay_bytes, (int)overlay_size, &err);
    if (c2 == NULL || err != NULL) {
        status = failure(output, capacity, INSTALL_FAILURE,
                         err != NULL ? err : "hl_code_read failed on Direct overlay");
        goto cleanup;
    }
    status = dcVerifyOverlayParity(c1, c2, findexes, &nf, output, capacity);
    if (status != 0) goto cleanup;

    /* Pre-verify every target entry point is readable and distinct before
     * allocating or compiling anything. */
    for (int k = 0; k < nf; ++k) {
        int fi = findexes[k];
        void *old_fn = m1->functions_ptrs[fi];
        if (old_fn == NULL || !dcRead((uintptr_t)old_fn, saved_prologues[k], DC_PATCH_PROLOGUE_BYTES)) {
            status = failure(output, capacity, INSTALL_FAILURE,
                             "Target HashLink function entry point is null or unreadable");
            goto cleanup;
        }
        for (int prev = 0; prev < k; ++prev) {
            if (old_entries[prev] == old_fn) {
                status = failure(output, capacity, INSTALL_FAILURE,
                                 "Duplicate target HashLink function entry point");
                goto cleanup;
            }
        }
        old_entries[k] = old_fn;
    }

    m2 = rt->module_alloc(c2);
    if (m2 == NULL) {
        status = failure(output, capacity, INSTALL_FAILURE, "hl_module_alloc failed for Direct overlay");
        goto cleanup;
    }

    gidx = malloc(sizeof(int) * (size_t)c2->nglobals);
    if (gidx == NULL) {
        status = failure(output, capacity, INSTALL_FAILURE, "Out of memory allocating globals_indexes");
        goto cleanup;
    }
    if (c1->nglobals > 0)
        memcpy(gidx, m1->globals_indexes, sizeof(int) * (size_t)c1->nglobals);

    size_t extra = 0;
    for (int i = c1->nglobals; i < c2->nglobals; ++i) {
        hl_type *t = c2->globals[i];
        int sz = rt->type_size(t);
        if (sz < 0 || (size_t)sz > 64u) {
            status = failure(output, capacity, INSTALL_FAILURE, "Unexpected HashLink appended global size");
            goto cleanup;
        }
        if (t->kind != HL_HVOID && sz > 0) {
            size_t align = (size_t)sz;
            if ((align & (align - 1u)) == 0) extra = (extra + align - 1u) & ~(align - 1u);
        }
        if (extra > DC_MAX_APPENDED_GLOBALS_BYTES || (size_t)sz > DC_MAX_APPENDED_GLOBALS_BYTES - extra) {
            status = failure(output, capacity, INSTALL_FAILURE, "Appended globals block exceeds size limit");
            goto cleanup;
        }
        gidx[i] = (int)extra;
        extra += (size_t)sz;
    }

    int32_t delta = 0;
    if (!dcPlatformAllocNearGlobals((uintptr_t)m1->globals_data, extra, &block, &map_size, &delta)) {
        status = failure(output, capacity, INSTALL_FAILURE,
                         "Cannot allocate appended globals within +/-2 GiB of m1->globals_data");
        goto cleanup;
    }
    block_mapped = 1;
    for (int i = c1->nglobals; i < c2->nglobals; ++i) {
        int64_t shifted = (int64_t)gidx[i] + (int64_t)delta;
        if (shifted < INT32_MIN || shifted > INT32_MAX) {
            status = failure(output, capacity, INSTALL_FAILURE, "Appended global offset overflows signed 32-bit index");
            goto cleanup;
        }
        gidx[i] = (int)shifted;
    }

    free(m2->globals_data);
    free(m2->globals_indexes);
    m2->globals_data = m1->globals_data;
    m2->globals_indexes = gidx;
    gidx = NULL;

    dcUseStockTypes(c1, c2);

    int total_slots = c2->nfunctions + c2->nnatives;
    m2->functions_hashes = calloc((size_t)c2->nfunctions, sizeof(int));
    if (m2->functions_hashes == NULL) {
        status = failure(output, capacity, INSTALL_FAILURE, "Out of memory allocating functions_hashes");
        goto cleanup;
    }
    for (int i = 0; i < c2->nfunctions; ++i) {
        hl_function *f = c2->functions + i;
        m2->functions_indexes[f->findex] = i;
        m2->ctx.functions_types[f->findex] = f->type;
        m2->functions_hashes[i] = m1->functions_indexes[f->findex];
        m2->functions_ptrs[f->findex] = NULL;
    }
    for (int i = 0; i < c2->nnatives; ++i) {
        hl_native *n = c2->natives + i;
        if (n->findex < 0 || n->findex >= total_slots) {
            status = failure(output, capacity, INSTALL_FAILURE, "Direct overlay native findex out of range");
            goto cleanup;
        }
        m2->functions_indexes[n->findex] = i + c2->nfunctions;
        m2->ctx.functions_types[n->findex] = n->t;
        m2->functions_ptrs[n->findex] = m1->functions_ptrs[n->findex];
    }

    /* HashLink 1.10 quirk (obj.c:268 vs obj.c:382, jit.c:2141):
     * Before hl_get_obj_proto runs, rt->compareFun holds the integer findex of
     * __compare; afterwards it holds the native code pointer. jit.c's op_jump
     * (OJEq/OJNotEq on HOBJ) casts rt->compareFun directly to an int findex!
     * Temporarily substitute the integer findex during hl_jit_function, then
     * restore the exact runtime pointers immediately afterwards. Installation
     * runs alone on the main thread at a stopped frame boundary; a temporary
     * HashLink trap below catches an HL exception, restores compareFun and
     * releases allocations, then returns INSTALL_FAILURE without rethrowing
     * past the bootstrap caller's return breakpoint. */
    for (int i = 0; i < c1->ntypes; ++i) {
        hl_type *t = c1->types + i;
        if ((t->kind != HL_HOBJ && t->kind != HL_HSTRUCT) || t->obj == NULL
            || t->obj->rt == NULL || t->obj->rt->compareFun == NULL)
            continue;
        int cmp_fi = dcFindCompareFindex(t);
        if (cmp_fi < 0) continue;
        if (saved_cmp_count == saved_cmp_cap) {
            int next_cap = saved_cmp_cap == 0 ? 16 : saved_cmp_cap * 2;
            DCSavedCompareFun *grown = realloc(saved_cmp, sizeof(*saved_cmp) * (size_t)next_cap);
            if (grown == NULL) {
                status = failure(output, capacity, INSTALL_FAILURE, "Out of memory saving compareFun pointers");
                goto cleanup;
            }
            saved_cmp = grown;
            saved_cmp_cap = next_cap;
        }
        saved_cmp[saved_cmp_count++] = (DCSavedCompareFun){ t->obj->rt, t->obj->rt->compareFun };
        t->obj->rt->compareFun = (void *)(intptr_t)cmp_fi;
    }

    /* Atomic JIT compilation of all modified functions into a fresh executable
     * block. Nothing in m1 or libhl GC roots is mutated until this succeeds. */
    ctx = rt->jit_alloc();
    if (ctx == NULL) {
        status = failure(output, capacity, INSTALL_FAILURE, "hl_jit_alloc failed");
        goto cleanup;
    }
    rt->jit_init(ctx, m2);
    if (thread != NULL) {
        trap.prev = previous_trap;
        trap.tcheck = NULL;
        thread->trap_current = &trap;
        trap_installed = 1;
        if (setjmp(trap.buf) != 0) {
            trapped = 1;
            if (thread->trap_current == &trap) thread->trap_current = previous_trap;
        }
    }
    if (trapped) {
        status = failure(output, capacity, INSTALL_FAILURE,
                         "HashLink exception during Direct overlay JIT compilation");
        goto cleanup;
    }
    for (int k = 0; k < nf; ++k) {
        int fi = findexes[k];
        int idx = m2->functions_indexes[fi];
        if (idx < 0 || idx >= c2->nfunctions) {
            status = failure(output, capacity, INSTALL_FAILURE, "Direct overlay patched findex is not a function");
            goto cleanup;
        }
        int pos = rt->jit_function(ctx, m2, c2->functions + idx);
        if (pos <= 0) {
            status = failure(output, capacity, INSTALL_FAILURE, "hl_jit_function failed on Direct overlay");
            goto cleanup;
        }
        m2->functions_ptrs[fi] = (void *)(intptr_t)pos;
    }
    dcRestoreCompareFuns((DCSavedCompareFun *)saved_cmp, saved_cmp_count);
    free((void *)saved_cmp);
    saved_cmp = NULL;
    saved_cmp_count = 0;

    /* Fresh JIT context quirk (HashLink 1.10 jit.c:4161): reset call_jit_c2hl
     * to NULL across hl_jit_code so the new context's static trampolines are
     * rebased to the new code block, then restore both pointers immediately. */
    *rt->call_jit_c2hl = NULL;
    void *jit_code = rt->jit_code(ctx, m2, &m2->codesize, &m2->jit_debug, m1);
    *rt->call_jit_c2hl = old_c2hl;
    *rt->call_jit_hl2c = old_hl2c;
    if (trap_installed) {
        if (thread != NULL && thread->trap_current == &trap) thread->trap_current = previous_trap;
        trap_installed = 0;
    }
    rt->jit_free(ctx, 0);
    ctx = NULL;

    /* m2->jit_debug is never read after installation; free its per-function
     * offsets for the functions we compiled plus the array itself. */
    dcFreeModuleJitDebug(m2, findexes, nf);

    if (jit_code == NULL || m2->codesize <= 0) {
        status = failure(output, capacity, INSTALL_FAILURE, "hl_jit_code failed on Direct overlay");
        goto cleanup;
    }
    m2->jit_code = jit_code;

    /* Register every pointer-typed appended global with hl_add_root BEFORE any
     * patched code can execute. */
    int gc_roots = 0;
    for (int i = c1->nglobals; i < c2->nglobals; ++i) {
        if (hl_type_is_ptr(c2->globals[i])) {
            rt->add_root(m1->globals_data + m2->globals_indexes[i]);
            ++gc_roots;
        }
    }

    /* Bind the 8 DirectOverlayABI.h bridge globals at stock_nglobals + 0..7. */
    int base_g = c1->nglobals;
    bridge.req_seq = (int32_t *)(m1->globals_data + m2->globals_indexes[base_g + DC_GLOBAL_REQ_SEQ]);
    bridge.req_bytes = (const uint8_t **)(m1->globals_data + m2->globals_indexes[base_g + DC_GLOBAL_REQ_BYTES]);
    bridge.req_len = (int32_t *)(m1->globals_data + m2->globals_indexes[base_g + DC_GLOBAL_REQ_LEN]);
    bridge.started_seq = (int32_t *)(m1->globals_data + m2->globals_indexes[base_g + DC_GLOBAL_STARTED_SEQ]);
    bridge.resp_seq = (int32_t *)(m1->globals_data + m2->globals_indexes[base_g + DC_GLOBAL_RESP_SEQ]);
    bridge.resp_status = (int32_t *)(m1->globals_data + m2->globals_indexes[base_g + DC_GLOBAL_RESP_STATUS]);
    bridge.resp_text = (hl_string **)(m1->globals_data + m2->globals_indexes[base_g + DC_GLOBAL_RESP_TEXT]);
    bridge.frame_count = (int32_t *)(m1->globals_data + m2->globals_indexes[base_g + DC_GLOBAL_FRAME_COUNT]);

    memset(&overlay, 0, sizeof(overlay));
    overlay.loaded = 1;
    overlay.count = nf;
    overlay.c2 = c2;
    overlay.m2 = m2;
    overlay.globals_block = block;
    overlay.globals_map_size = map_size;
    overlay.gc_roots_added = gc_roots;
    for (int k = 0; k < nf; ++k) {
        int fi = findexes[k];
        overlay.findex[k] = fi;
        overlay.old_entry[k] = old_entries[k];
        overlay.new_entry[k] = (unsigned char *)jit_code + (intptr_t)m2->functions_ptrs[fi];
        memcpy(overlay.saved[k], saved_prologues[k], DC_PATCH_PROLOGUE_BYTES);
    }

    dcCommitOverlayEntries(rt);
    return 0;

cleanup:
    if (ctx != NULL) rt->jit_free(ctx, 0);
    dcRestoreCompareFuns((DCSavedCompareFun *)saved_cmp, saved_cmp_count);
    free((void *)saved_cmp);
    *rt->call_jit_c2hl = old_c2hl;
    *rt->call_jit_hl2c = old_hl2c;
    if (trap_installed && thread != NULL && thread->trap_current == &trap) thread->trap_current = previous_trap;
    trap_installed = 0;
    if (block_mapped) munmap(block, map_size);
    free(gidx);
    if (m2 != NULL) {
        dcFreeModuleJitDebug(m2, findexes, nf);
        if (m2->globals_data != NULL && m2->globals_data != m1->globals_data) free(m2->globals_data);
        if (m2->globals_indexes != NULL && m2->globals_indexes != m1->globals_indexes)
            free(m2->globals_indexes);
        free(m2->functions_hashes);
        free(m2->functions_ptrs);
        free(m2->functions_indexes);
        free(m2->ctx.functions_types);
        rt->free_alloc(&m2->ctx.alloc);
        free(m2);
    }
    if (c2 != NULL) {
        hl_alloc c2_alloc = c2->alloc;
        rt->code_free(c2);
        rt->free_alloc(&c2_alloc);
    }
    if (trapped && thread != NULL) {
        if (previous_trap != NULL && thread->trap_current == &trap) thread->trap_current = previous_trap;
        thread->exc_value = NULL;
    }
    return status;
}

/* -------------------- Thin SwapWindow <-> Boot.update bridge -------------------- */

static int mgtMailboxStatusProvesUnevaluated(int32_t status) {
    return status == DC_NOT_IN_RUN || status == DC_MALFORMED || status == DC_LAYOUT_MISMATCH
        || status == DC_NOT_STARTED;
}

/* Only a clean, nonempty UTF-8 SUCCESS receipt without unknown/abort/restart
 * markers is definite for reconnect proof. */
static int mgtMailboxReceiptIsDefinite(uint32_t outcome, int32_t status,
                                       const unsigned char *result, size_t length) {
    return outcome == MGT_MAILBOX_SUCCESS && status == 0
        && result != NULL && length > 0 && mgtMailboxIsStrictUtf8(result, length)
        && !mgtMailboxContainsMarker(result, length, "MGT_OUTCOME_UNKNOWN:")
        && !mgtMailboxContainsMarker(result, length, "MGT_RESIDENT_RESTART_REQUIRED:")
        && !mgtMailboxContainsMarker(result, length, "outcome_unknown")
        && !mgtMailboxContainsMarker(result, length, "restart_required")
        && !mgtMailboxContainsMarker(result, length, "aborted");
}

static void dcRefuse(MailboxLease *lease, const MGTMailboxRequest *request, int status, const char *message,
                     uint64_t started) {
    finishRequest(lease, request, MGT_MAILBOX_ERROR, status, message, strlen(message), started);
}

static void dcFenceUnknown(MailboxLease *lease, const MGTMailboxRequest *request, const char *message,
                           uint64_t started) {
    finishRequest(lease, request, MGT_MAILBOX_UNKNOWN, DC_EXECUTION_ABORTED, message, strlen(message), started);
}

static int dcEncodeUtf8(uint32_t cp, char *out, size_t capacity, size_t *used) {
    size_t need = cp < 0x80 ? 1 : cp < 0x800 ? 2 : cp < 0x10000 ? 3 : 4;
    if (*used > capacity || capacity - *used < need) return 0;
    char *p = out + *used;
    if (need == 1) {
        p[0] = (char)cp;
    } else if (need == 2) {
        p[0] = (char)(0xc0 | (cp >> 6));
        p[1] = (char)(0x80 | (cp & 0x3f));
    } else if (need == 3) {
        p[0] = (char)(0xe0 | (cp >> 12));
        p[1] = (char)(0x80 | ((cp >> 6) & 0x3f));
        p[2] = (char)(0x80 | (cp & 0x3f));
    } else {
        p[0] = (char)(0xf0 | (cp >> 18));
        p[1] = (char)(0x80 | ((cp >> 12) & 0x3f));
        p[2] = (char)(0x80 | ((cp >> 6) & 0x3f));
        p[3] = (char)(0x80 | (cp & 0x3f));
    }
    *used += need;
    return 1;
}

/* Decode a HashLink UTF-16LE String into UTF-8 receipt bytes. Tokens are
 * separated by DC_RECEIPT_SEPARATOR; printable Unicode, including spaces, is
 * preserved. Other control characters, DEL, and unpaired surrogates fail. */
static int dcDecodeReceiptString(const hl_string *str, char *out, size_t capacity, size_t *out_length) {
    if (str == NULL || str->bytes == NULL || str->length <= 0) return 0;
    int32_t len = str->length;
    size_t used = 0;
    for (int32_t i = 0; i < len; ++i) {
        uint32_t cp = str->bytes[i];
        if (cp >= 0xd800 && cp <= 0xdbff) {
            if (i + 1 >= len) return 0;
            uint32_t low = str->bytes[++i];
            if (low < 0xdc00 || low > 0xdfff) return 0;
            cp = 0x10000 + ((cp - 0xd800) << 10) + (low - 0xdc00);
        } else if (cp >= 0xdc00 && cp <= 0xdfff) {
            return 0;
        }
        if ((cp < 0x20 && cp != DC_RECEIPT_SEPARATOR) || cp == 0x7f) return 0;
        if (!dcEncodeUtf8(cp, out, capacity, &used)) return 0;
    }
    *out_length = used;
    return 1;
}

static void dcArmRunReady(int32_t frame_count) {
    run_ready_probe.waiting_for_run = 1;
    run_ready_probe.last_frame_count = frame_count;
}

/* Complete any in-flight request submitted to Boot.update on a prior frame.
 * Runs on the game main thread at SDL_GL_SwapWindow BEFORE claiming a new
 * Core mailbox request. */
static void dcBridgePollInFlight(void) {
    if (!in_flight.active) return;
    MGTMailboxSlot *slot = in_flight.lease.slot;
    if (slot == NULL || process_tainted) {
        if (bridge.req_bytes != NULL) *bridge.req_bytes = NULL;
        if (bridge.req_len != NULL) *bridge.req_len = 0;
        in_flight.active = 0;
        return;
    }
    uint32_t flags = mgt_mailbox_flags(slot);
    if (flags & MGT_MAILBOX_POISONED_FLAG) {
        process_tainted = 1;
        if (bridge.req_bytes != NULL) *bridge.req_bytes = NULL;
        if (bridge.req_len != NULL) *bridge.req_len = 0;
        in_flight.active = 0;
        return;
    }

    int32_t expected = in_flight.transport_seq;
    int32_t started_seq = *bridge.started_seq;
    int32_t resp_seq = *bridge.resp_seq;
    int32_t resp_status = *bridge.resp_status;
    const hl_string *resp_text = *bridge.resp_text;
    int32_t frame_count = *bridge.frame_count;

    MGTMailboxRequest req = { in_flight.mailbox_sequence, NULL, 0 };

    if (resp_seq > expected || started_seq > expected) {
        *bridge.req_bytes = NULL;
        *bridge.req_len = 0;
        in_flight.active = 0;
        dcFenceUnknown(&in_flight.lease, &req, "Dead Cells bridge sequence advanced unexpectedly", in_flight.started_ns);
        return;
    }

    if (resp_seq == expected) {
        // The overlay publishes its responseSequence last, on this same
        // thread, after committing startedSequence. A mismatched marker
        // is bridge corruption, not an authenticated terminal response.
        if (started_seq != expected) {
            *bridge.req_bytes = NULL;
            *bridge.req_len = 0;
            in_flight.active = 0;
            dcFenceUnknown(&in_flight.lease, &req, "Dead Cells bridge completed without matching start", in_flight.started_ns);
            return;
        }
        *bridge.req_bytes = NULL;
        *bridge.req_len = 0;
        in_flight.active = 0;
        if (resp_status == DC_RESP_READY) {
            size_t receipt_len = 0;
            if (!dcDecodeReceiptString(resp_text, bridge_receipt_buffer, sizeof(bridge_receipt_buffer), &receipt_len)) {
                // The exact response is terminal even if its text cannot
                // prove the effect. Allow the Worker to preserve that
                // uncertainty before acknowledging the transport ticket.
                dcRefuse(&in_flight.lease, &req, DC_COMPLETED_UNREADABLE,
                         "Dead Cells Boot.update produced an unreadable completed receipt",
                         in_flight.started_ns);
                return;
            }
            run_ready_probe.waiting_for_run = 0;
            finishRequest(&in_flight.lease, &req, MGT_MAILBOX_SUCCESS, 0, bridge_receipt_buffer, receipt_len,
                          in_flight.started_ns);
            return;
        }
        if (resp_status == DC_RESP_WAITING) {
            dcArmRunReady(frame_count);
            dcRefuse(&in_flight.lease, &req, DC_NOT_IN_RUN, "Dead Cells is not in a run", in_flight.started_ns);
            return;
        }
        if (resp_status == DC_RESP_MALFORMED) {
            dcRefuse(&in_flight.lease, &req, DC_MALFORMED, "Dead Cells request packet is malformed",
                     in_flight.started_ns);
            return;
        }
        dcFenceUnknown(&in_flight.lease, &req, "Dead Cells Boot.update returned an unrecognized bridge status",
                       in_flight.started_ns);
        return;
    }

    /* Hard Rule 2: Boot.update committed startedSequence == expected before
     * running commands, then aborted (e.g. uncaught HL exception) before
     * publishing responseSequence == expected. Because Boot.update and
     * SDL_GL_SwapWindow share the main thread, execution already unwound. */
    if (started_seq == expected) {
        *bridge.req_bytes = NULL;
        *bridge.req_len = 0;
        in_flight.active = 0;
        dcFenceUnknown(&in_flight.lease, &req,
                       "Dead Cells Boot.update aborted after committing request execution", in_flight.started_ns);
        return;
    }

    /* Boot.update ran (frame_count advanced) without reaching the request, or
     * did not run before the bridge deadline, as on a loading screen. Either
     * way startedSequence < expected proves that no command ran. Advancing it
     * here, on the thread that runs Boot.update, withdraws the request for
     * good, so this is a definite refusal and not an unknown outcome. */
    uint64_t now = mgt_mailbox_monotonic_ns();
    int timed_out = now > in_flight.posted_ns && (now - in_flight.posted_ns) >= DC_BRIDGE_TIMEOUT_NS;
    if (frame_count != in_flight.frame_count_at_submit || timed_out) {
        *bridge.req_bytes = NULL;
        *bridge.req_len = 0;
        *bridge.started_seq = expected;
        in_flight.active = 0;
        dcArmRunReady(frame_count);
        dcRefuse(&in_flight.lease, &req, DC_NOT_STARTED,
                 timed_out ? "Dead Cells Boot.update did not run before the bridge deadline"
                           : "Dead Cells Boot.update ticked without reading the bridge request",
                 in_flight.started_ns);
    }
}

/* Claimed by Core's pump on the main thread. Validates header framing, copies
 * the immutable packet bytes into private storage, and publishes them to the
 * 8-global DirectOverlayABI bridge for the next Boot.update tick. */
static void mgtMailboxExecute(MailboxLease *lease, const MGTMailboxRequest *request, uint64_t started) {
    if (!overlay.loaded || !overlay.patched || bridge.req_seq == NULL) {
        dcRefuse(lease, request, DC_LAYOUT_MISMATCH, "Dead Cells Direct overlay is not active", started);
        return;
    }
    if (in_flight.active) {
        dcFenceUnknown(lease, request, "Dead Cells bridge already has an in-flight request", started);
        return;
    }
    if (request->length < DC_REQUEST_HEADER_SIZE || request->length > sizeof(bridge_request_buffer)) {
        dcRefuse(lease, request, DC_MALFORMED, "Dead Cells request packet length is invalid", started);
        return;
    }
    int32_t header[5];
    memcpy(header, request->source, sizeof(header));
    if (header[0] <= 0 || (uint64_t)header[0] != request->sequence) {
        dcRefuse(lease, request, DC_MALFORMED, "Dead Cells packet sequence differs from the mailbox sequence", started);
        return;
    }
    if (transport_sequence >= INT32_MAX) {
        dcFenceUnknown(lease, request, "Dead Cells bridge sequence space exhausted", started);
        return;
    }

    memcpy(bridge_request_buffer, request->source, request->length);
    int32_t next_seq = ++transport_sequence;
    in_flight = (DCInFlight){
        .active = 1,
        .lease = *lease,
        .mailbox_sequence = request->sequence,
        .posted_ns = lease->slot->submitted_ns,
        .started_ns = started,
        .transport_seq = next_seq,
        .frame_count_at_submit = *bridge.frame_count,
    };
    *bridge.req_bytes = bridge_request_buffer;
    *bridge.req_len = (int32_t)request->length;
    atomic_signal_fence(memory_order_seq_cst);
    *bridge.req_seq = next_seq;
}

/* -------------------- Frame hook & lifecycle -------------------- */

static int dcSlotsHold(const uintptr_t *slots, int count, uintptr_t value) {
    for (int index = 0; index < count; ++index) {
        uintptr_t current = 0;
        if (!dcRead(slots[index], &current, sizeof(current)) || current != value) return 0;
    }
    return 1;
}

static int dcFindObjFieldOffset(const hl_type *type, const char *field_name, int *out_offset) {
    for (int depth = 0; type != NULL && depth < 16; ++depth) {
        hl_type t_copy;
        if (!dcRead((uintptr_t)type, &t_copy, sizeof(t_copy))) return 0;
        if ((t_copy.kind != HL_HOBJ && t_copy.kind != HL_HSTRUCT) || t_copy.obj == NULL) return 0;
        hl_type_obj obj;
        if (!dcRead((uintptr_t)t_copy.obj, &obj, sizeof(obj))) return 0;
        if (obj.rt == NULL) return 0;
        hl_runtime_obj rt;
        if (!dcRead((uintptr_t)obj.rt, &rt, sizeof(rt))) return 0;
        if (rt.fields_indexes != NULL && obj.fields != NULL && obj.nfields > 0 && rt.nfields >= obj.nfields) {
            int base_index = rt.nfields - obj.nfields;
            for (int i = 0; i < obj.nfields; ++i) {
                hl_obj_field field;
                if (!dcRead((uintptr_t)(obj.fields + i), &field, sizeof(field))) return 0;
                if (field.name == NULL || !dcNameEquals(field.name, field_name)) continue;
                int offset = 0;
                if (!dcRead((uintptr_t)(rt.fields_indexes + base_index + i), &offset, sizeof(offset)) || offset <= 0)
                    return 0;
                *out_offset = offset;
                return 1;
            }
        }
        type = obj.super;
    }
    return 0;
}

static int dcIsRunReady(void) {
    hl_module *m1 = runtime.m1;
    if (m1 == NULL || m1->code == NULL || m1->globals_data == NULL || m1->globals_indexes == NULL) return 0;
    hl_code *c1 = m1->code;
    if (!run_ready_probe.game_cls_resolved) {
        run_ready_probe.game_cls_resolved = 1;
        run_ready_probe.game_cls_global = -1;
        for (int i = 0; i < c1->nglobals; ++i) {
            if (dcClassNamed(c1->globals[i], "pr.$Game")) {
                run_ready_probe.game_cls_global = i;
                break;
            }
        }
    }
    int g = run_ready_probe.game_cls_global;
    if (g < 0 || g >= c1->nglobals) return 0;
    void *game_cls = NULL;
    if (!dcRead((uintptr_t)(m1->globals_data + m1->globals_indexes[g]), &game_cls, sizeof(game_cls))
        || game_cls == NULL)
        return 0;
    if (run_ready_probe.me_offset <= 0) {
        if (!dcFindObjFieldOffset(c1->globals[g], "ME", &run_ready_probe.me_offset)) return 0;
    }
    void *game = NULL;
    if (!dcRead((uintptr_t)game_cls + (uintptr_t)run_ready_probe.me_offset, &game, sizeof(game)) || game == NULL)
        return 0;
    if (run_ready_probe.hero_offset <= 0) {
        hl_type *game_type = NULL;
        if (!dcRead((uintptr_t)game, &game_type, sizeof(game_type)) || game_type == NULL) return 0;
        if (!dcFindObjFieldOffset(game_type, "hero", &run_ready_probe.hero_offset)) return 0;
    }
    void *hero = NULL;
    if (!dcRead((uintptr_t)game + (uintptr_t)run_ready_probe.hero_offset, &hero, sizeof(hero)) || hero == NULL)
        return 0;
    return 1;
}

static int dcCanPollRunReady(void) {
    return pthread_main_np() && !installing && run_ready_probe.waiting_for_run && !in_flight.active
        && active_lease.slot != NULL && !process_tainted && overlay.patched && bridge.frame_count != NULL
        && mgt_mailbox_flags(active_lease.slot) == 0;
}

static void dcPollRunReady(uint64_t now) {
    if (!dcCanPollRunReady() || now == 0) return;
    // Compare with the previous frame, not the previous probe: loading can
    // begin between two probes. A frame without a tick costs no cooldown.
    int32_t frame_count = *bridge.frame_count;
    if (frame_count == run_ready_probe.last_frame_count) return;
    run_ready_probe.last_frame_count = frame_count;
    if (run_ready_probe.last_probe_ns != 0 && (now <= run_ready_probe.last_probe_ns
        || now - run_ready_probe.last_probe_ns < DC_RUN_READY_COOLDOWN_NS)) return;
    // Bound unsuccessful checks and nonblocking wake retries too. The
    // one-shot hint must stay armed if the socket could not queue its byte.
    run_ready_probe.last_probe_ns = now;
    if (dcIsRunReady() && mgtMailboxSignalEvent(MGT_MAILBOX_WAKE_RUNTIME_READY)) {
        run_ready_probe.waiting_for_run = 0;
    }
}

static void dcSwapWindowHook(void *window) {
    if (pthread_main_np() && !installing) {
        dcBridgePollInFlight();
    }
    mgtCommandMailboxPump();
    if (dcCanPollRunReady()) dcPollRunReady(mgt_mailbox_monotonic_ns());
    DCSwapWindowFn original = original_swap_window;
    if (original != NULL) original(window);
}

/* Installation runs on the game main thread at a frame boundary. Verifies all
 * images and HL 1.10 layout, atomically compiles and commits the slim Direct
 * overlay, and rebinds sdl.hdll's SDL_GL_SwapWindow import pointer. */
static int dcInstall(uintptr_t base, const uint8_t *overlay_bytes, size_t overlay_size,
                     char *output, size_t capacity) {
    if (in_flight.active)
        return failure(output, capacity, INSTALL_RESTART_REQUIRED, "Dead Cells bridge has an unfinished command");
    DCRuntime candidate;
    uintptr_t slots[DC_MAX_IMPORT_SLOTS];
    int slot_count = 0;
    int result = dcVerify(base, &candidate, slots, &slot_count, output, capacity);
    if (result != 0) return result;
    uintptr_t hook = (uintptr_t)dcSwapWindowHook;
    if (atomic_load_explicit(&hook_installed, memory_order_acquire)) {
        if (candidate.executable != runtime.executable || candidate.libhl != runtime.libhl
            || candidate.sdl_hdll != runtime.sdl_hdll || candidate.libsdl2 != runtime.libsdl2
            || candidate.m1 != runtime.m1 || !overlay.loaded
            || slot_count != hook_slot_count || memcmp(slots, hook_slots, sizeof(uintptr_t) * (size_t)slot_count) != 0
            || !dcSlotsHold(slots, slot_count, hook))
            return failure(output, capacity, INSTALL_RESTART_REQUIRED, "Existing mailbox hook has changed");
        if (!overlay.patched) return dcReapplyOverlay(&runtime, output, capacity);
        return 0;
    }
    if (!dcSlotsHold(slots, slot_count, (uintptr_t)candidate.swap_window))
        return failure(output, capacity, INSTALL_RESTART_REQUIRED,
                       "sdl.hdll's SDL_GL_SwapWindow import is already modified or incompatible with this mailbox");

    result = dcCompileAndCommitOverlay(&candidate, overlay_bytes, overlay_size, output, capacity);
    if (result != 0) return result;

    runtime = candidate;
    original_swap_window = candidate.swap_window;
    for (int index = 0; index < slot_count; ++index) {
        result = dcPlatformWriteSlot(slots[index], (uintptr_t)candidate.swap_window, hook);
        if (result == 0) continue;
        dcRevertOverlay(&runtime);
        process_tainted = 1;
        return failure(output, capacity, INSTALL_RESTART_REQUIRED,
                       index == 0 && result == INSTALL_FAILURE
                           ? "Cannot write sdl.hdll's SDL_GL_SwapWindow import after committing overlay"
                           : "sdl.hdll's SDL_GL_SwapWindow import is only partly or uncertainly rebound");
    }
    memcpy(hook_slots, slots, sizeof(uintptr_t) * (size_t)slot_count);
    hook_slot_count = slot_count;
    atomic_store_explicit(&hook_installed, 1, memory_order_release);
    return 0;
}

static int dcCheckInstalled(char *output, size_t capacity) {
    if (!atomic_load_explicit(&hook_installed, memory_order_acquire) || !overlay.loaded)
        return failure(output, capacity, INSTALL_FAILURE, "Dead Cells mailbox hook is not installed");
    static const uint8_t executable_uuid[16] = { MGT_SUPPORTED_GAME_UUID_BYTES };
    static const uint8_t libhl_uuid[16] = { DC_LIBHL_UUID_BYTES };
    static const uint8_t sdl_hdll_uuid[16] = { DC_SDL_HDLL_UUID_BYTES };
    static const uint8_t libsdl2_uuid[16] = { DC_LIBSDL2_UUID_BYTES };
    const struct { const char *name; uintptr_t base; const uint8_t *uuid; int executable; } images[] = {
        { "deadcells", runtime.executable, executable_uuid, 1 },
        { DC_LIBHL_NAME, runtime.libhl, libhl_uuid, 0 },
        { DC_SDL_HDLL_NAME, runtime.sdl_hdll, sdl_hdll_uuid, 0 },
        { DC_LIBSDL2_NAME, runtime.libsdl2, libsdl2_uuid, 0 },
    };
    for (size_t index = 0; index < sizeof(images) / sizeof(images[0]); ++index) {
        DCMachO image;
        int result = dcVerifyImage(images[index].name, images[index].base, images[index].uuid,
                                   images[index].executable, &image, output, capacity);
        if (result != 0) return failure(output, capacity, INSTALL_RESTART_REQUIRED, "Existing mailbox hook has changed");
        uintptr_t loaded = image.base;
        dcReleaseMachO(&image);
        if (loaded != images[index].base)
            return failure(output, capacity, INSTALL_RESTART_REQUIRED, "Existing mailbox hook has changed");
    }
    if (!dcSlotsHold(hook_slots, hook_slot_count, (uintptr_t)dcSwapWindowHook))
        return failure(output, capacity, INSTALL_RESTART_REQUIRED, "Existing mailbox hook has changed");
    return 0;
}

#if !defined(MGT_MAILBOX_RUNTIME_TEST)
#include "MailboxRendezvousProtocol.h"

static int mgtMailboxIsReady(void) {
    return atomic_load_explicit(&hook_installed, memory_order_acquire) != 0 && overlay.loaded != 0;
}

/* Warm reconnect: installs a new Core mailbox slot and re-commits the compiled
 * overlay entries if a prior session cleanly reverted on disconnect. */
static int mgtMailboxRendezvousInstallSlot(int slot_fd, int wake_fd, uint64_t hi, uint64_t lo,
                                           uint32_t producer_pid, char *output, size_t capacity) {
    int result = mgtMailboxBeginInstall(output, capacity);
    if (result != 0) goto close_fds;
    if (in_flight.active) {
        result = failure(output, capacity, INSTALL_RESTART_REQUIRED, "Dead Cells bridge has an unfinished command");
        goto close_fds;
    }
    result = dcCheckInstalled(output, capacity);
    if (result != 0) goto close_fds;
    /* A lease that only settles a retained receipt needs no overlay. */
    if (!overlay.patched && !atomic_load_explicit(&receipt_pending, memory_order_acquire)) {
        result = dcReapplyOverlay(&runtime, output, capacity);
        if (result != 0) goto close_fds;
    }
    MGTMailboxSlot *slot = NULL;
    result = mgtMailboxMapSlotFd(slot_fd, hi, lo, producer_pid, &slot, output, capacity);
    slot_fd = -1;
    if (result != 0) goto close_fds;
    MailboxLease candidate = { slot, hi, lo };
    installing = 1;
    run_ready_probe.waiting_for_run = 0;
    run_ready_probe.last_probe_ns = 0;
    if (mgt_mailbox_monotonic_ns() == 0)
        result = failure(output, capacity, INSTALL_FAILURE, "Cannot read mailbox monotonic clock");
    return mgtMailboxFinishRendezvousInstall(&candidate, wake_fd, result, producer_pid);

close_fds:
    if (slot_fd >= 0) close(slot_fd);
    if (wake_fd >= 0) close(wake_fd);
    return result;
}

/* Main-thread rendezvous control (MGT_RDV_CONTROL): clean 12-byte revert,
 * re-apply, and patch status query. */
static int mgtMailboxRendezvousControl(uint32_t subop, uint32_t flags, const uint8_t *payload,
                                       uint32_t payload_len, uint32_t *u32_out, double *f64_out,
                                       char *output, size_t capacity) {
    (void)flags;
    (void)payload;
    if (payload_len != 0)
        return failure(output, capacity, INSTALL_FAILURE, "Dead Cells control command takes no payload");
    if (f64_out != NULL) *f64_out = 0.0;
    if (u32_out != NULL) *u32_out = 0;

    if (subop == DC_CTRL_STATUS) {
        if (u32_out != NULL) *u32_out = (overlay.loaded && overlay.patched) ? (uint32_t)overlay.count : 0u;
        return 0;
    }
    if (atomic_load_explicit(&process_tainted, memory_order_acquire) != 0)
        return failure(output, capacity, INSTALL_RESTART_REQUIRED, "Dead Cells mailbox is tainted");
    if (in_flight.active)
        return failure(output, capacity, MGT_RDV_WAITING, "Dead Cells command is currently in flight");
    if (subop == DC_CTRL_REVERT) {
        int reverted = dcRevertOverlay(&runtime);
        if (u32_out != NULL) *u32_out = (uint32_t)reverted;
        return 0;
    }
    if (subop == DC_CTRL_REAPPLY) {
        int rc = dcReapplyOverlay(&runtime, output, capacity);
        if (rc == 0 && u32_out != NULL) *u32_out = (uint32_t)overlay.count;
        return rc;
    }
    return failure(output, capacity, MGT_RDV_UNSUPPORTED, "Unsupported Dead Cells control sub-operation");
}

#include "MailboxRendezvous.h"

/* Read a private user-owned slim overlay file from disk into a temporary buffer. */
static int dcReadOverlayFile(const char *path, uint8_t **out_bytes, size_t *out_size,
                             char *output, size_t capacity) {
    if (path == NULL || path[0] != '/' || strnlen(path, PATH_MAX) == PATH_MAX)
        return failure(output, capacity, INSTALL_FAILURE, "Invalid Direct overlay path");
    int fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return failure(output, capacity, INSTALL_FAILURE, "Cannot open Direct overlay file");
    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_uid != getuid()
        || st.st_size <= 0 || (uint64_t)st.st_size > DC_MAX_OVERLAY_BYTES) {
        close(fd);
        return failure(output, capacity, INSTALL_FAILURE, "Invalid Direct overlay file ownership or size");
    }
    size_t total = (size_t)st.st_size;
    uint8_t *buffer = malloc(total);
    if (buffer == NULL) {
        close(fd);
        return failure(output, capacity, INSTALL_FAILURE, "Out of memory reading Direct overlay");
    }
    size_t received = 0;
    while (received < total) {
        ssize_t n = read(fd, buffer + received, total - received);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) {
            free(buffer);
            close(fd);
            return failure(output, capacity, INSTALL_FAILURE, "Short read from Direct overlay file");
        }
        received += (size_t)n;
    }
    close(fd);
    *out_bytes = buffer;
    *out_size = total;
    return 0;
}

/* Called once, by the first connection, at a main-thread frame boundary
 * (SDL_GL_SwapWindow entry). Loads and commits the slim Direct overlay from
 * overlay_path (derived from the installed hlboot.dat) and starts rendezvous. */
EXPORT int MGTCommandMailboxBootstrap(uintptr_t base, const char *socket_path, const char *overlay_path,
                                      char *output, size_t capacity) {
    int result = mgtMailboxBeginInstall(output, capacity);
    if (result != 0) return result;
    if (socket_path == NULL || socket_path[0] == 0)
        return failure(output, capacity, INSTALL_FAILURE, "Dead Cells mailbox requires a rendezvous socket path");
    if (mgt_mailbox_monotonic_ns() == 0)
        return failure(output, capacity, INSTALL_FAILURE, "Cannot read mailbox monotonic clock");

    uint8_t *overlay_bytes = NULL;
    size_t overlay_size = 0;
    if (!atomic_load_explicit(&hook_installed, memory_order_acquire)) {
        result = dcReadOverlayFile(overlay_path, &overlay_bytes, &overlay_size, output, capacity);
        if (result != 0) return result;
    }
    result = dcInstall(base, overlay_bytes, overlay_size, output, capacity);
    free(overlay_bytes);
    if (result != 0) return result;
    int started = mgtRdvStart(socket_path, output, capacity);
    if (started != 0) {
        dcRevertOverlay(&runtime);
        return -3;
    }
    return 0;
}
#endif

#endif
