/* Dead Cells command transport: the x86_64 game-side consumer around the Core
 * mailbox (Native/CommandMailbox). Protocol entry points are compiled for both
 * arm64 (producer) and x86_64 (target consumer under Rosetta 2), so every
 * shared-memory transition uses the same C11 ABI.
 *
 * The frame boundary is sdl.hdll's import pointer for SDL_GL_SwapWindow: the
 * consumer rebinds that data pointer to a wrapper that pumps the mailbox and
 * then calls libSDL2. Nothing in __TEXT or the HashLink JIT is patched.
 * Payloads keep the module's request packet (fields.py REQUEST_HEADER) and
 * reach game state only by HashLink field hash through libhl. */
#if !defined(__APPLE__) && !defined(_POSIX_C_SOURCE)
#define _POSIX_C_SOURCE 200809L
#endif
#include "MailboxExports.h"
#include "SupportedBuildIdentity.h"

#if defined(MGT_MAILBOX_RUNTIME_TEST) || (defined(__APPLE__) && defined(__x86_64__) && !defined(MGT_MAILBOX_PORTABLE_TEST))
#if !defined(MGT_MAILBOX_RUNTIME_TEST)
#include <dlfcn.h>
#include <mach-o/dyld.h>
#define MGT_MAILBOX_RENDEZVOUS_ENABLED 1
#endif
#include <math.h>
#include "HashLinkABI.h"
#include "SupportedRuntimeImages.h"

typedef struct {
    MGTMailboxSlot *slot;
    uint64_t hi, lo;
} MailboxLease;

#define MGT_MAILBOX_IMAGE_NAME "Dead Cells"
#include "MailboxConsumer.h"

/* Request packets and receipts. The layout belongs to
 * backend/runtime/fields.py; test_deadcells_direct_consumer.py pins these
 * copies to it. A receipt keeps the overlay's token order, with "-" for every
 * value this consumer does not observe yet. */
#define DC_REQUEST_HEADER_SIZE 20
#define DC_FIELD_COUNT 60
#define DC_FIELD_MONEY 0
#define DC_FIELD_CELLS 1
#define DC_FIELD_DEBT 2
#define DC_FIELD_LIFE 3
#define DC_FIELD_MAX_LIFE 4
#define DC_FIELD_CURSE_COUNTER 9
#define DC_FIELD_GAME_TIME 11
#define DC_FIELD_STOP_GAME_TIME 12
#define DC_FIELD_PROFILE_GENERATION 33
#define DC_TRAILING_TOKENS 20
#define DC_TRAILING_OUTCOME 2
#define DC_TRAILING_LEVEL 4
#define DC_TRAILING_SCENE 5
#define DC_TRAILING_MAP_REVEALED 8
#define DC_OPERATION_STATUS 0
/* Writable fields: the overlay's live_set operation (EDITABLE) and its range.
 * Each is one the overlay itself writes as a plain field, except gold, whose
 * overlay path goes through the game's add and remove methods (#1664). Game
 * time travels in hundredths (fields.py DECIMAL_SCALE). */
#define DC_OPERATION_MONEY 1
#define DC_MONEY_MINIMUM 0
#define DC_MONEY_MAXIMUM 99999999
#define DC_OPERATION_GAME_TIME 12
#define DC_GAME_TIME_MINIMUM 0
#define DC_GAME_TIME_MAXIMUM 60480000
#define DC_OPERATION_STOP_GAME_TIME 13
#define DC_DECIMAL_SCALE 100

/* Definite refusals: each proves the request changed nothing. */
enum {
    DC_NOT_IN_RUN = -1100,
    DC_UNSUPPORTED = -1101,
    DC_MALFORMED = -1102,
    DC_INVALID_VALUE = -1103,
    DC_LAYOUT_MISMATCH = -1104,
    /* A write whose readback differs: reported as an unknown outcome. */
    DC_WRITE_UNCONFIRMED = -1105
};

/* Mach-O constants, spelled out so the portable test build needs no SDK. */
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
    /* __LINKEDIT file range and the address where its first byte is mapped. */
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
    HLHashUTF8 hash;
    HLGetObjRT get_rt;
    HLDynGetI geti;
    HLDynSetI seti;
    HLDynGetP getp;
    HLDynGetD getd;
    HLDynSetD setd;
    HLAddRoot add_root;
    DCSwapWindowFn swap_window;
    hl_type *game_type;
    int h_ME, h_hero, h_data, h_user, h_itemMeta, h_curRunId, h_money, h_cells, h_life, h_maxLife;
    int h_level, h_uniqId, h_map, h_id, h_bytes, h_length;
    int h_debt, h_curseCounter, h_gameTimeS, h_stopGameTime, h_assistMapRevealed;
} DCRuntime;

static DCRuntime runtime;
static DCSwapWindowFn original_swap_window;
static uintptr_t hook_slots[DC_MAX_IMPORT_SLOTS];
static int hook_slot_count;
static _Atomic int hook_installed;
/* The last profile object stays a HashLink GC root, as the overlay's global
 * did, so a new profile can never reuse its address. */
static void *last_profile;
static int profile_rooted;
static int32_t profile_generation;

/* Platform shims. The runtime test supplies its own fake images, exports and
 * slot writer; the target uses dyld, dlsym and Mach VM. */
static int dcPlatformImage(const char *file_name, uintptr_t *base);
static void *dcPlatformExport(uintptr_t image, const char *symbol);
static int dcPlatformWriteSlot(uintptr_t slot, uintptr_t expected, uintptr_t value);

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

/* An export of exactly this loaded image, never one interposed from another. */
static void *dcPlatformExport(uintptr_t image, const char *symbol) {
    Dl_info info;
    if (!dladdr((const void *)image, &info) || (uintptr_t)info.dli_fbase != image || info.dli_fname == NULL)
        return NULL;
    void *handle = dlopen(info.dli_fname, RTLD_LAZY | RTLD_LOCAL | RTLD_NOLOAD);
    if (handle == NULL) return NULL;
    void *address = dlsym(handle, symbol);
    dlclose(handle);
    if (address == NULL || !dladdr(address, &info) || (uintptr_t)info.dli_fbase != image) return NULL;
    return address;
}

/* Replace one import pointer in non-executable data memory. Only the game
 * main thread, which runs this, calls through sdl.hdll's pointer. */
static int dcPlatformWriteSlot(uintptr_t slot, uintptr_t expected, uintptr_t value) {
    if ((slot % sizeof(uintptr_t)) != 0) return INSTALL_FAILURE;
    mach_vm_address_t region = slot;
    mach_vm_size_t region_size = 0;
    vm_region_basic_info_data_64_t info;
    mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t object = MACH_PORT_NULL;
    kern_return_t result = mach_vm_region(mach_task_self(), &region, &region_size,
        VM_REGION_BASIC_INFO_64, (vm_region_info_t)&info, &count, &object);
    if (object != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), object);
    if (result != KERN_SUCCESS || region > slot || region_size < sizeof(uintptr_t)
        || slot - region > region_size - sizeof(uintptr_t) || (info.protection & VM_PROT_EXECUTE))
        return INSTALL_FAILURE;
    mach_vm_address_t page = slot & ~((mach_vm_address_t)vm_page_size - 1);
    if (slot + sizeof(uintptr_t) > page + vm_page_size) return INSTALL_FAILURE;
    int changed_protection = 0;
    if (!(info.protection & VM_PROT_WRITE)) {
        if (mach_vm_protect(mach_task_self(), page, vm_page_size, FALSE, info.protection | VM_PROT_WRITE)
            != KERN_SUCCESS)
            return INSTALL_FAILURE;
        changed_protection = 1;
    }
    uintptr_t current = expected;
    int swapped = atomic_compare_exchange_strong_explicit((_Atomic uintptr_t *)slot, &current, value,
                                                          memory_order_acq_rel, memory_order_acquire);
    if (changed_protection
        && mach_vm_protect(mach_task_self(), page, vm_page_size, FALSE, info.protection) != KERN_SUCCESS)
        return INSTALL_RESTART_REQUIRED;
    /* Someone else changed the pointer since it was checked. */
    return swapped ? 0 : INSTALL_RESTART_REQUIRED;
}
#endif

static void dcReleaseMachO(DCMachO *image) {
    free(image->commands);
    image->commands = NULL;
}

/* Read a loaded 64-bit x86_64 image's load commands and the tables this file
 * uses. Addresses come from the image itself, never from the request. */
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

/* A __LINKEDIT table, after checking that it lies inside the mapped segment
 * and that both ends of it are readable. */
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

/* Symbol names are compared within the string table, never past it. */
static int dcSymbolNamed(const DCMachO *image, const uint8_t *strings, uint32_t strx, const char *name) {
    size_t length = strlen(name);
    return strx < image->strsize && image->strsize - strx > length
        && memcmp(strings + strx, name, length + 1) == 0;
}

/* The one defined local or external data symbol of that name in the image. */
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

/* Every symbol-pointer slot in the image that imports this symbol. */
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

/* The single loaded image with this file name, carrying the expected UUID. */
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

/* HashLink's loaded hlboot.dat module, found through the launcher's
 * module.c statics and pinned by its bytecode table sizes. */
static int dcResolveModule(const DCMachO *executable, DCRuntime *candidate, char *output, size_t capacity) {
    uintptr_t modules_address = 0, count_address = 0, modules = 0, module = 0;
    if (!dcFindDefinedSymbol(executable, "_cur_modules", &modules_address))
        return failure(output, capacity, INSTALL_FAILURE, "Cannot find the HashLink module list in deadcells");
    if (dcFindDefinedSymbol(executable, "_modules_count", &count_address)) {
        int count = 0;
        if (!dcRead(count_address, &count, sizeof(count)) || count != 1)
            return failure(output, capacity, INSTALL_FAILURE, "Dead Cells must run exactly one HashLink module");
    }
    hl_module header;
    hl_code code;
    if (!dcRead(modules_address, &modules, sizeof(modules)) || modules == 0
        || !dcRead(modules, &module, sizeof(module)) || module == 0
        || !dcRead(module, &header, sizeof(header)) || header.code == NULL
        || !dcRead((uintptr_t)header.code, &code, sizeof(code)))
        return failure(output, capacity, INSTALL_FAILURE, "HashLink module is not loaded yet");
    hl_type probe;
    if (code.version != DC_HL_CODE_VERSION || code.ntypes != DC_HL_CODE_TYPES
        || code.nglobals != DC_HL_CODE_GLOBALS || code.nnatives != DC_HL_CODE_NATIVES
        || code.nfunctions != DC_HL_CODE_FUNCTIONS || code.types == NULL
        || !dcRead((uintptr_t)code.types, &probe, sizeof(probe))
        || !dcRead((uintptr_t)(code.types + code.ntypes - 1), &probe, sizeof(probe)))
        return failure(output, capacity, INSTALL_FAILURE, "Loaded HashLink bytecode is not the supported hlboot.dat");
    hl_type *game = NULL;
    for (int index = 0; index < code.ntypes; ++index) {
        hl_type *type = code.types + index;
        if (!dcClassNamed(type, "pr.Game")) continue;
        if (game != NULL) return failure(output, capacity, INSTALL_FAILURE, "HashLink defines pr.Game twice");
        game = type;
    }
    void *class_object = NULL;
    if (game == NULL || game->obj->global_value == NULL
        || !dcRead((uintptr_t)game->obj->global_value, &class_object, sizeof(class_object)) || class_object == NULL)
        return failure(output, capacity, INSTALL_FAILURE, "HashLink class pr.Game is unavailable");
    candidate->game_type = game;
    return 0;
}

/* Prove every image, resolve the HashLink runtime and find the import slots.
 * Changes nothing. */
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

#define RESOLVE_LIBHL(field, type, symbol) \
    if ((candidate->field = (type)dcPlatformExport(libhl.base, symbol)) == NULL) { \
        result = failure(output, capacity, INSTALL_FAILURE, "libhl does not export " symbol); \
        goto release_all; \
    }
    RESOLVE_LIBHL(hash, HLHashUTF8, "hl_hash_utf8")
    RESOLVE_LIBHL(get_rt, HLGetObjRT, "hl_get_obj_rt")
    RESOLVE_LIBHL(geti, HLDynGetI, "hl_dyn_geti")
    RESOLVE_LIBHL(seti, HLDynSetI, "hl_dyn_seti")
    RESOLVE_LIBHL(getp, HLDynGetP, "hl_dyn_getp")
    RESOLVE_LIBHL(getd, HLDynGetD, "hl_dyn_getd")
    RESOLVE_LIBHL(setd, HLDynSetD, "hl_dyn_setd")
    RESOLVE_LIBHL(add_root, HLAddRoot, "hl_add_root")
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
    if (result != 0) goto release_all;
#define HASH(field, name) candidate->field = candidate->hash(name);
    HASH(h_ME, "ME") HASH(h_hero, "hero") HASH(h_data, "data") HASH(h_user, "user")
    HASH(h_itemMeta, "itemMeta") HASH(h_curRunId, "curRunId") HASH(h_money, "money") HASH(h_cells, "cells")
    HASH(h_life, "life") HASH(h_maxLife, "maxLife") HASH(h_level, "_level") HASH(h_uniqId, "uniqId")
    HASH(h_map, "map") HASH(h_id, "id") HASH(h_bytes, "bytes") HASH(h_length, "length")
    HASH(h_debt, "debt") HASH(h_curseCounter, "curseCounter") HASH(h_gameTimeS, "gameTimeS")
    HASH(h_stopGameTime, "stopGameTime") HASH(h_assistMapRevealed, "assistMapRevealed")
#undef HASH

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

static int dcSlotsHold(const uintptr_t *slots, int count, uintptr_t value) {
    for (int index = 0; index < count; ++index) {
        uintptr_t current = 0;
        if (!dcRead(slots[index], &current, sizeof(current)) || current != value) return 0;
    }
    return 1;
}

static void dcSwapWindowHook(void *window) {
    mgtCommandMailboxPump();
    DCSwapWindowFn original = original_swap_window;
    if (original != NULL) original(window);
}

/* Installation runs on the game main thread at a frame boundary. A second
 * call with the same verified hook in place is a no-op. */
static int dcInstall(uintptr_t base, char *output, size_t capacity) {
    DCRuntime candidate;
    uintptr_t slots[DC_MAX_IMPORT_SLOTS];
    int slot_count = 0;
    int result = dcVerify(base, &candidate, slots, &slot_count, output, capacity);
    if (result != 0) return result;
    uintptr_t hook = (uintptr_t)dcSwapWindowHook;
    if (atomic_load_explicit(&hook_installed, memory_order_acquire)) {
        if (candidate.executable != runtime.executable || candidate.libhl != runtime.libhl
            || candidate.sdl_hdll != runtime.sdl_hdll || candidate.libsdl2 != runtime.libsdl2
            || slot_count != hook_slot_count || memcmp(slots, hook_slots, sizeof(uintptr_t) * (size_t)slot_count) != 0
            || !dcSlotsHold(slots, slot_count, hook))
            return failure(output, capacity, INSTALL_RESTART_REQUIRED, "Existing mailbox hook has changed");
        return 0;
    }
    if (!dcSlotsHold(slots, slot_count, (uintptr_t)candidate.swap_window))
        return failure(output, capacity, INSTALL_RESTART_REQUIRED,
                       "sdl.hdll's SDL_GL_SwapWindow import is already modified or incompatible with this mailbox");
    runtime = candidate;
    original_swap_window = candidate.swap_window;
    for (int index = 0; index < slot_count; ++index) {
        result = dcPlatformWriteSlot(slots[index], (uintptr_t)candidate.swap_window, hook);
        if (result == 0) continue;
        if (index == 0 && result == INSTALL_FAILURE)
            return failure(output, capacity, INSTALL_FAILURE, "Cannot write sdl.hdll's SDL_GL_SwapWindow import");
        process_tainted = 1;
        return failure(output, capacity, INSTALL_RESTART_REQUIRED,
                       "sdl.hdll's SDL_GL_SwapWindow import is only partly or uncertainly rebound");
    }
    if (!profile_rooted) {
        candidate.add_root(&last_profile);
        profile_rooted = 1;
    }
    memcpy(hook_slots, slots, sizeof(uintptr_t) * (size_t)slot_count);
    hook_slot_count = slot_count;
    atomic_store_explicit(&hook_installed, 1, memory_order_release);
    return 0;
}

/* A reconnect reuses the hook. Its images and import pointers must be the
 * ones verified at installation. */
static int dcCheckInstalled(char *output, size_t capacity) {
    if (!atomic_load_explicit(&hook_installed, memory_order_acquire))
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

/* -------------------- Payload runtime -------------------- */

static int mgtMailboxStatusProvesUnevaluated(int32_t status) {
    return status == DC_NOT_IN_RUN || status == DC_UNSUPPORTED || status == DC_MALFORMED
        || status == DC_INVALID_VALUE || status == DC_LAYOUT_MISMATCH;
}

/* HashLink's own resolution order (obj_resolve_field): this class, then each
 * super class. Only a data field qualifies. Checking here keeps libhl's
 * accessors away from paths where they would raise a HashLink exception. */
static const hl_field_lookup *dcField(void *object, int hash) {
    hl_object *value = object;
    if (value == NULL || value->t == NULL || value->t->kind != HL_HOBJ || value->t->obj == NULL) return NULL;
    for (hl_runtime_obj *rt = runtime.get_rt(value->t); rt != NULL; rt = rt->parent) {
        int minimum = 0, maximum = rt->nlookup;
        while (minimum < maximum) {
            int middle = (minimum + maximum) >> 1;
            int candidate = rt->lookup[middle].hashed_name;
            if (candidate < hash) minimum = middle + 1;
            else if (candidate > hash) maximum = middle;
            else return rt->lookup[middle].field_index > 0 ? &rt->lookup[middle] : NULL;
        }
    }
    return NULL;
}

/* An object field whose declared type is a class (optionally this one). */
static int dcObject(void *object, int hash, const char *class_name, void **out) {
    const hl_field_lookup *field = dcField(object, hash);
    if (field == NULL || field->t == NULL || field->t->kind != HL_HOBJ
        || (class_name != NULL && !dcClassNamed(field->t, class_name)))
        return DC_LAYOUT_MISMATCH;
    *out = runtime.getp(object, hash, field->t);
    return *out == NULL ? DC_NOT_IN_RUN : 0;
}

/* A data field of exactly this HashLink kind. */
static int dcScalar(void *object, int hash, hl_type_kind kind, const hl_field_lookup **out) {
    const hl_field_lookup *field = dcField(object, hash);
    if (field == NULL || field->t == NULL || field->t->kind != kind) return DC_LAYOUT_MISMATCH;
    *out = field;
    return 0;
}

static int dcInteger(void *object, int hash, const hl_field_lookup **out) {
    return dcScalar(object, hash, HL_HI32, out);
}

typedef struct {
    void *game, *hero, *data, *user, *profile, *level, *map, *level_id;
    const hl_field_lookup *run_id, *money, *cells, *life, *max_life, *scene, *level_id_length;
    const hl_field_lookup *level_id_bytes;
    const hl_field_lookup *debt, *curse_counter, *game_time, *stop_game_time, *map_revealed;
} DCRun;

/* The overlay's roots: pr.Game.ME, its hero and data, the user's profile and
 * the hero's level. Every step is type-checked before a value is read. */
static int dcResolveRun(DCRun *run) {
    memset(run, 0, sizeof(*run));
    void *class_object = *(void *volatile *)runtime.game_type->obj->global_value;
    if (class_object == NULL) return DC_LAYOUT_MISMATCH;
    const hl_field_lookup *me = dcField(class_object, runtime.h_ME);
    if (me == NULL || me->t == NULL || me->t != runtime.game_type) return DC_LAYOUT_MISMATCH;
    run->game = runtime.getp(class_object, runtime.h_ME, me->t);
    if (run->game == NULL) return DC_NOT_IN_RUN;
    int status;
    if ((status = dcObject(run->game, runtime.h_hero, "en.Hero", &run->hero)) != 0
        || (status = dcObject(run->game, runtime.h_data, "tool.GameData", &run->data)) != 0
        || (status = dcObject(run->game, runtime.h_user, NULL, &run->user)) != 0
        || (status = dcObject(run->user, runtime.h_itemMeta, NULL, &run->profile)) != 0
        || (status = dcObject(run->hero, runtime.h_level, NULL, &run->level)) != 0
        || (status = dcObject(run->level, runtime.h_map, NULL, &run->map)) != 0
        || (status = dcObject(run->map, runtime.h_id, "String", &run->level_id)) != 0
        || (status = dcInteger(run->data, runtime.h_curRunId, &run->run_id)) != 0
        || (status = dcInteger(run->data, runtime.h_money, &run->money)) != 0
        || (status = dcInteger(run->data, runtime.h_debt, &run->debt)) != 0
        || (status = dcScalar(run->data, runtime.h_gameTimeS, HL_HF64, &run->game_time)) != 0
        || (status = dcScalar(run->data, runtime.h_stopGameTime, HL_HBOOL, &run->stop_game_time)) != 0
        || (status = dcInteger(run->hero, runtime.h_cells, &run->cells)) != 0
        || (status = dcInteger(run->hero, runtime.h_life, &run->life)) != 0
        || (status = dcInteger(run->hero, runtime.h_maxLife, &run->max_life)) != 0
        || (status = dcInteger(run->hero, runtime.h_curseCounter, &run->curse_counter)) != 0
        || (status = dcScalar(run->hero, runtime.h_assistMapRevealed, HL_HBOOL, &run->map_revealed)) != 0
        || (status = dcInteger(run->level, runtime.h_uniqId, &run->scene)) != 0
        || (status = dcInteger(run->level_id, runtime.h_length, &run->level_id_length)) != 0)
        return status;
    run->level_id_bytes = dcField(run->level_id, runtime.h_bytes);
    if (run->level_id_bytes == NULL || run->level_id_bytes->t == NULL || run->level_id_bytes->t->kind != HL_HBYTES)
        return DC_LAYOUT_MISMATCH;
    return 0;
}

/* An HI32 field, or an HBOOL one as 0 or 1. */
static int dcGet(void *object, const hl_field_lookup *field) {
    return runtime.geti(object, field->hashed_name, field->t);
}

static double dcGetDouble(void *object, const hl_field_lookup *field) {
    return runtime.getd(object, field->hashed_name);
}

/* Level IDs are short ASCII names; anything else is reported as unobserved. */
static void dcLevelId(const DCRun *run, char *output, size_t capacity) {
    int length = dcGet(run->level_id, run->level_id_length);
    const hl_uchar *bytes = runtime.getp(run->level_id, run->level_id_bytes->hashed_name, run->level_id_bytes->t);
    snprintf(output, capacity, "-");
    if (bytes == NULL || length <= 0 || (size_t)length >= capacity) return;
    for (int index = 0; index < length; ++index)
        if (bytes[index] <= 0x20 || bytes[index] >= 0x7f) return;
    for (int index = 0; index < length; ++index)
        output[index] = (char)bytes[index];
    output[length] = 0;
}

/* A finite float in the fewest digits that read back as the same binary64;
 * anything else, or a locale's decimal comma, is reported as unobserved. */
static void dcDecimal(double value, char *output, size_t capacity) {
    char text[40];
    snprintf(output, capacity, "-");
    if (!isfinite(value)) return;
    int length = 0;
    for (int precision = 1; precision <= 17; ++precision) {
        length = snprintf(text, sizeof(text), "%.*g", precision, value);
        if (length <= 0 || (size_t)length >= sizeof(text)) return;
        if (strtod(text, NULL) == value) break;
    }
    if ((size_t)length >= capacity) return;
    for (int index = 0; index < length; ++index)
        if (strchr("0123456789.-+e", text[index]) == NULL) return;
    memcpy(output, text, (size_t)length + 1);
}

static const char *dcBoolean(int value) { return value ? "true" : "false"; }

/* The plain fields this consumer writes, by the overlay's live_set operation.
 * The overlay writes game time and the timer freeze as plain GameData fields
 * (build_live_boot.py apply_field); the values it changes through game
 * methods (cells, curse, Malaise, life, flasks, debt) are not written here. */
typedef struct {
    int32_t operation, minimum, maximum;
    const char *name;
} DCWritable;

static const DCWritable dc_writable[] = {
    { DC_OPERATION_MONEY, DC_MONEY_MINIMUM, DC_MONEY_MAXIMUM, "gold" },
    { DC_OPERATION_GAME_TIME, DC_GAME_TIME_MINIMUM, DC_GAME_TIME_MAXIMUM, "game time" },
    { DC_OPERATION_STOP_GAME_TIME, 0, 1, "timer freeze" },
};

static const DCWritable *dcWritable(int32_t operation) {
    for (size_t index = 0; index < sizeof(dc_writable) / sizeof(dc_writable[0]); ++index)
        if (dc_writable[index].operation == operation) return &dc_writable[index];
    return NULL;
}

/* Write one field of the observed run, unless it already holds the value,
 * and read it back. Zero, with a message, when the readback differs. */
static int dcWrite(const DCRun *run, const DCWritable *writable, int32_t value, char *message, size_t capacity) {
    if (writable->operation == DC_OPERATION_GAME_TIME) {
        /* The overlay's own conversion: the hundredths as a float, over 100. */
        double target = (double)value / DC_DECIMAL_SCALE;
        if (dcGetDouble(run->data, run->game_time) != target)
            runtime.setd(run->data, run->game_time->hashed_name, target);
        if (dcGetDouble(run->data, run->game_time) == target) return 1;
        snprintf(message, capacity, "Dead Cells %s readback differs from requested %d hundredths", writable->name,
                 (int)value);
        return 0;
    }
    const hl_field_lookup *field = writable->operation == DC_OPERATION_MONEY ? run->money : run->stop_game_time;
    if (dcGet(run->data, field) != value) runtime.seti(run->data, field->hashed_name, field->t, value);
    int observed = dcGet(run->data, field);
    if (observed == value) return 1;
    snprintf(message, capacity, "Dead Cells %s readback %d differs from requested %d", writable->name, observed,
             (int)value);
    return 0;
}

static void dcRefuse(MailboxLease *lease, const MGTMailboxRequest *request, int status, const char *message,
                     uint64_t started) {
    finishRequest(lease, request, MGT_MAILBOX_ERROR, status, message, strlen(message), started);
}

static int dcAppend(char *buffer, size_t capacity, size_t *used, const char *token) {
    int written = snprintf(buffer + *used, capacity - *used, "%s%s", *used ? " " : "", token);
    if (written < 0 || (size_t)written >= capacity - *used) return 0;
    *used += (size_t)written;
    return 1;
}

static int dcAppendInteger(char *buffer, size_t capacity, size_t *used, long value) {
    char token[24];
    snprintf(token, sizeof(token), "%ld", value);
    return dcAppend(buffer, capacity, used, token);
}

/* One status read or plain-field write on the game main thread. A receipt is
 * the overlay's observation line; every refusal is an ERROR that proves
 * nothing ran, and only an unconfirmed write is UNKNOWN. */
static void mgtMailboxExecute(MailboxLease *lease, const MGTMailboxRequest *request, uint64_t started) {
    int32_t header[5];
    if (request->length < DC_REQUEST_HEADER_SIZE) {
        dcRefuse(lease, request, DC_MALFORMED, "Dead Cells request packet is shorter than its header", started);
        return;
    }
    memcpy(header, request->source, sizeof(header));
    int32_t sequence = header[0], operation = header[1], value = header[2], issued_run = header[3];
    if (sequence <= 0 || (uint64_t)sequence != request->sequence) {
        dcRefuse(lease, request, DC_MALFORMED, "Dead Cells packet sequence differs from the mailbox sequence", started);
        return;
    }
    const DCWritable *writable = dcWritable(operation);
    if (operation != DC_OPERATION_STATUS && writable == NULL) {
        char message[96];
        snprintf(message, sizeof(message), "Dead Cells operation %d is not supported by the native mailbox yet",
                 (int)operation);
        dcRefuse(lease, request, DC_UNSUPPORTED, message, started);
        return;
    }
    if (request->length != DC_REQUEST_HEADER_SIZE) {
        dcRefuse(lease, request, DC_MALFORMED, "Dead Cells status and value requests carry no payload", started);
        return;
    }
    if (writable != NULL && (value < writable->minimum || value > writable->maximum)) {
        char message[64];
        snprintf(message, sizeof(message), "Dead Cells %s is out of range", writable->name);
        dcRefuse(lease, request, DC_INVALID_VALUE, message, started);
        return;
    }
    DCRun run;
    int status = dcResolveRun(&run);
    if (status == DC_NOT_IN_RUN) {
        dcRefuse(lease, request, status, "Dead Cells is not in a run", started);
        return;
    }
    if (status != 0) {
        dcRefuse(lease, request, status, "Dead Cells runtime fields differ from the verified build", started);
        return;
    }
    if (run.profile != last_profile) {
        last_profile = run.profile;
        if (profile_generation < INT32_MAX) ++profile_generation;
    }
    int32_t observed_run = dcGet(run.data, run.run_id);
    /* An action for another run is lowered to a status read, as the overlay does. */
    if (writable != NULL && issued_run == observed_run) {
        char message[112];
        if (!dcWrite(&run, writable, value, message, sizeof(message))) {
            finishRequest(lease, request, MGT_MAILBOX_UNKNOWN, DC_WRITE_UNCONFIRMED, message, strlen(message),
                          started);
            return;
        }
    }

    static char receipt[2048];
    const char *fields[DC_FIELD_COUNT];
    char money[16], cells[16], debt[16], life[16], max_life[16], curse_counter[16], game_time[40];
    char generation[16], scene[16], level_id[72];
    for (int index = 0; index < DC_FIELD_COUNT; ++index) fields[index] = "-";
    snprintf(money, sizeof(money), "%d", dcGet(run.data, run.money));
    snprintf(cells, sizeof(cells), "%d", dcGet(run.hero, run.cells));
    snprintf(debt, sizeof(debt), "%d", dcGet(run.data, run.debt));
    snprintf(life, sizeof(life), "%d", dcGet(run.hero, run.life));
    snprintf(max_life, sizeof(max_life), "%d", dcGet(run.hero, run.max_life));
    snprintf(curse_counter, sizeof(curse_counter), "%d", dcGet(run.hero, run.curse_counter));
    dcDecimal(dcGetDouble(run.data, run.game_time), game_time, sizeof(game_time));
    snprintf(generation, sizeof(generation), "%d", (int)profile_generation);
    snprintf(scene, sizeof(scene), "%d", dcGet(run.level, run.scene));
    dcLevelId(&run, level_id, sizeof(level_id));
    fields[DC_FIELD_MONEY] = money;
    fields[DC_FIELD_CELLS] = cells;
    fields[DC_FIELD_DEBT] = debt;
    fields[DC_FIELD_LIFE] = life;
    fields[DC_FIELD_MAX_LIFE] = max_life;
    fields[DC_FIELD_CURSE_COUNTER] = curse_counter;
    fields[DC_FIELD_GAME_TIME] = game_time;
    fields[DC_FIELD_STOP_GAME_TIME] = dcBoolean(dcGet(run.data, run.stop_game_time));
    fields[DC_FIELD_PROFILE_GENERATION] = generation;
    const char *trailing[DC_TRAILING_TOKENS];
    for (int index = 0; index < DC_TRAILING_TOKENS; ++index) trailing[index] = "-";
    trailing[DC_TRAILING_OUTCOME] = "blocked";
    trailing[DC_TRAILING_LEVEL] = level_id;
    trailing[DC_TRAILING_SCENE] = scene;
    trailing[DC_TRAILING_MAP_REVEALED] = dcBoolean(dcGet(run.hero, run.map_revealed));
    size_t used = 0;
    int complete = dcAppendInteger(receipt, sizeof(receipt), &used, sequence)
        && dcAppendInteger(receipt, sizeof(receipt), &used, observed_run);
    for (int index = 0; complete && index < DC_FIELD_COUNT; ++index)
        complete = dcAppend(receipt, sizeof(receipt), &used, fields[index]);
    for (int index = 0; complete && index < DC_TRAILING_TOKENS; ++index)
        complete = dcAppend(receipt, sizeof(receipt), &used, trailing[index]);
    if (!complete) {
        const char *message = "Dead Cells receipt exceeds its buffer";
        finishRequest(lease, request, MGT_MAILBOX_UNKNOWN, DC_WRITE_UNCONFIRMED, message, strlen(message), started);
        return;
    }
    finishRequest(lease, request, MGT_MAILBOX_SUCCESS, 0, receipt, used, started);
}

#if !defined(MGT_MAILBOX_RUNTIME_TEST)
static int mgtMailboxIsReady(void) {
    return atomic_load_explicit(&hook_installed, memory_order_acquire) != 0 && runtime.game_type != NULL;
}

/* Warm reconnect: a new lease for the hook already in this process. */
static int mgtMailboxRendezvousInstallSlot(int slot_fd, int wake_fd, uint64_t hi, uint64_t lo,
                                           uint32_t producer_pid, char *output, size_t capacity) {
    int result = mgtMailboxBeginInstall(output, capacity);
    if (result != 0) goto close_fds;
    result = dcCheckInstalled(output, capacity);
    if (result != 0) goto close_fds;
    MGTMailboxSlot *slot = NULL;
    result = mgtMailboxMapSlotFd(slot_fd, hi, lo, producer_pid, &slot, output, capacity);
    slot_fd = -1;
    if (result != 0) goto close_fds;
    MailboxLease candidate = { slot, hi, lo };
    installing = 1;
    if (mgt_mailbox_monotonic_ns() == 0)
        result = failure(output, capacity, INSTALL_FAILURE, "Cannot read mailbox monotonic clock");
    return mgtMailboxFinishInstallWithWake(&candidate, wake_fd, result);

close_fds:
    if (slot_fd >= 0) close(slot_fd);
    if (wake_fd >= 0) close(wake_fd);
    return result;
}

#include "MailboxRendezvous.h"

/* Called once, by the first connection, at a main-thread frame boundary such
 * as SDL_GL_SwapWindow's entry. Returns a Core install status; after the hook
 * is in place, a rendezvous that cannot start returns -3, as Hades I does. */
EXPORT int MGTCommandMailboxBootstrap(uintptr_t base, const char *socket_path, char *output, size_t capacity) {
    int result = mgtMailboxBeginInstall(output, capacity);
    if (result != 0) return result;
    if (socket_path == NULL || socket_path[0] == 0)
        return failure(output, capacity, INSTALL_FAILURE, "Dead Cells mailbox requires a rendezvous socket path");
    if (mgt_mailbox_monotonic_ns() == 0)
        return failure(output, capacity, INSTALL_FAILURE, "Cannot read mailbox monotonic clock");
    result = dcInstall(base, output, capacity);
    if (result != 0) return result;
    int started = mgtRdvStart(socket_path, output, capacity);
    // The hook is installed; only the channel is unavailable.
    return started == 0 ? 0 : -3;
}
#endif

#endif
