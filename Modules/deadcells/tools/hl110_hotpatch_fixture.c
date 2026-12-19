/* Real HashLink 1.10 (bcbaadd) hot-patch stand-in for Dead Cells Route C (#1722).
 *
 * Links upstream HashLink 1.10 (code.c, module.c, jit.c, libhl) together with
 * the production Modules/deadcells/native/CommandMailbox.c and drives the real
 * in-process loader against a real hl_module/hl_code loaded from the pinned
 * hlboot.dat plus its slim Direct overlay.
 *
 * Unlike hl110_jit_smoke.c (which compiles a fresh module before any prototype
 * exists), this fixture reproduces the live hot-patch conditions that caused
 * development crashes:
 *   - object prototypes are populated via hl_get_obj_proto, so rt->compareFun
 *     holds a native code pointer instead of an integer findex (jit.c:2126);
 *   - call_jit_c2hl / call_jit_hl2c in the linked jit.c already hold the old
 *     module's trampolines, so hl_jit_code must be forced through its
 *     initialization branch (jit.c:4161);
 *   - a class with runtime object but unpopulated methods table exists, so an
 *     unguarded hl_flush_proto would touch uninitialized bindings (obj.c:390);
 *   - classes with no instance yet at install, as on the title screen, so their
 *     method tables are created afterwards by stock or by overlay code.
 *
 * Usage:
 *   hl110_hotpatch_fixture <stock_hlboot.dat> <slim_overlay.hl> [patchedCount] [rootCount]
 */
#if defined(__APPLE__)
#define _DARWIN_C_SOURCE 1
#else
#define _POSIX_C_SOURCE 200809L
#define _DEFAULT_SOURCE 1
#endif
#include <errno.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int fixture_main_thread = 1;
static int fixtureMainThread(void) { return fixture_main_thread; }
#define pthread_main_np fixtureMainThread
#define MGT_MAILBOX_RUNTIME_TEST 1
/* Stand-in identities for the fixture's SDL images. */
#define DC_SDL_HDLL_UUID_BYTES 0x5d, 0x11, 0xfa, 0xce, 0, 0, 0x40, 0, 0x80, 0, 0, 0, 0, 0, 0, 0x01
#define DC_LIBSDL2_UUID_BYTES 0x5d, 0x12, 0xfa, 0xce, 0, 0, 0x40, 0, 0x80, 0, 0, 0, 0, 0, 0, 0x02
#include "../native/CommandMailbox.c"

/* Real HashLink 1.10 entry points (types come from HashLinkABI.h). */
extern void hl_global_init(void);
extern void hl_register_thread(void *stack_top);
extern hl_code *hl_code_read(const unsigned char *data, int size, char **error_msg);
extern void hl_code_free(hl_code *c);
extern void hl_free(hl_alloc *a);
extern hl_module *hl_module_alloc(hl_code *code);
extern jit_ctx *hl_jit_alloc(void);
extern void hl_jit_init(jit_ctx *ctx, hl_module *m);
extern int hl_jit_function(jit_ctx *ctx, hl_module *m, hl_function *f);
extern void *hl_jit_code(jit_ctx *ctx, hl_module *m, int *codesize, hl_debug_infos **debug,
                         hl_module *previous);
extern void hl_jit_patch_method(void *old_fun, void **new_fun_table);
extern void hl_jit_free(jit_ctx *ctx, unsigned char can_reset);
extern int hl_type_size(hl_type *t);
extern void hl_add_root(void *pointer);
extern void hl_flush_proto(hl_type *ot);
extern hl_runtime_obj *hl_get_obj_rt(hl_type *ot);
extern hl_runtime_obj *hl_get_obj_proto(hl_type *ot);
extern void hl_init_enum(hl_type *et, hl_module_context *m);
extern void hl_init_virtual(hl_type *vt, hl_module_context *ctx);
extern hl_object *hl_alloc_obj(hl_type *t);
extern void *hl_get_thread(void);
extern void hl_throw(void *exception);

/* -------------------- Stand-in Mach-O images -------------------- */

enum {
    IMAGE_SIZE = 0x4000, DATA_VM = 0x1000, GOT_VM = 0x1100, VARIABLES_VM = 0x1800,
    LINKEDIT_VM = 0x3000, LINKEDIT_FILE = 0x2000
};

typedef struct { const char *name; uint8_t type; uint64_t value; } FakeSymbol;
typedef struct { const char *name; uint8_t *memory; int loaded; } FakeImage;
enum { EXECUTABLE, LIBHL, SDL_HDLL, LIBSDL2, IMAGE_COUNT };
static FakeImage images[IMAGE_COUNT];

static void put32(uint8_t *at, uint32_t value) { memcpy(at, &value, sizeof(value)); }
static void put64(uint8_t *at, uint64_t value) { memcpy(at, &value, sizeof(value)); }

static uint8_t *segment(uint8_t *at, const char *name, uint64_t vmaddr, uint64_t fileoff, uint32_t nsects) {
    put32(at, DC_LC_SEGMENT_64);
    put32(at + 4, 72 + 80 * nsects);
    strncpy((char *)at + 8, name, 16);
    put64(at + 24, vmaddr);
    put64(at + 32, 0x1000);
    put64(at + 40, fileoff);
    put64(at + 48, 0x1000);
    put32(at + 64, nsects);
    return at + 72;
}

static uint8_t *section(uint8_t *at, const char *name, uint64_t address, uint64_t size, uint32_t type,
                        uint32_t first) {
    strncpy((char *)at, name, 16);
    strncpy((char *)at + 16, "__DATA", 16);
    put64(at + 32, address);
    put64(at + 40, size);
    put32(at + 64, type);
    put32(at + 68, first);
    return at + 80;
}

static void buildImage(FakeImage *image, const char *name, uint32_t filetype, const uint8_t uuid[16],
                       const FakeSymbol *symbols, uint32_t nsyms,
                       const uint32_t *lazy, uint32_t nlazy, const uint32_t *got, uint32_t ngot) {
    image->name = name;
    image->loaded = 1;
    image->memory = calloc(1, IMAGE_SIZE);
    uint8_t *memory = image->memory, *cursor = memory + 32;
    put32(memory, DC_MH_MAGIC_64);
    put32(memory + 4, DC_CPU_TYPE_X86_64);
    put32(memory + 12, filetype);
    uint32_t ncmds = 0;
    cursor = segment(cursor, "__TEXT", 0, 0, 0), ++ncmds;
    cursor = segment(cursor, "__DATA", DATA_VM, DATA_VM, 2), ++ncmds;
    cursor = section(cursor, "__la_symbol_ptr", DATA_VM, 8u * nlazy, DC_S_LAZY_SYMBOL_POINTERS, 0);
    cursor = section(cursor, "__got", GOT_VM, 8u * ngot, DC_S_NON_LAZY_SYMBOL_POINTERS, nlazy);
    cursor = segment(cursor, "__LINKEDIT", LINKEDIT_VM, LINKEDIT_FILE, 0), ++ncmds;

    uint8_t *table = memory + LINKEDIT_VM;
    uint32_t symoff = LINKEDIT_FILE, indirectoff = symoff + 16u * nsyms;
    uint32_t stroff = indirectoff + 4u * (nlazy + ngot), strsize = 1;
    uint8_t *strings = memory + LINKEDIT_VM + (stroff - LINKEDIT_FILE);
    for (uint32_t index = 0; index < nsyms; ++index) {
        DCNList symbol = { strsize, symbols[index].type, 1, 0, symbols[index].value };
        memcpy(table + 16u * index, &symbol, sizeof(symbol));
        size_t length = strlen(symbols[index].name) + 1;
        memcpy(strings + strsize, symbols[index].name, length);
        strsize += (uint32_t)length;
    }
    for (uint32_t index = 0; index < nlazy + ngot; ++index)
        put32(memory + LINKEDIT_VM + (indirectoff - LINKEDIT_FILE) + 4u * index,
              index < nlazy ? lazy[index] : got[index - nlazy]);
    put32(cursor, DC_LC_SYMTAB);
    put32(cursor + 4, 24);
    put32(cursor + 8, symoff);
    put32(cursor + 12, nsyms);
    put32(cursor + 16, stroff);
    put32(cursor + 20, strsize);
    cursor += 24, ++ncmds;
    put32(cursor, DC_LC_DYSYMTAB);
    put32(cursor + 4, 80);
    put32(cursor + 56, indirectoff);
    put32(cursor + 60, nlazy + ngot);
    cursor += 80, ++ncmds;
    put32(cursor, DC_LC_UUID);
    put32(cursor + 4, 24);
    memcpy(cursor + 8, uuid, 16);
    cursor += 24, ++ncmds;
    put32(memory + 16, ncmds);
    put32(memory + 20, (uint32_t)(cursor - memory - 32));
}

/* Redirect one defined symbol in a fake image to an arbitrary address while
 * keeping the image's own __TEXT slide (base). n_value wraps modulo 2^64. */
static void retargetSymbol(FakeImage *image, const char *name, uintptr_t target) {
    uint8_t *memory = image->memory;
    uint32_t symoff = LINKEDIT_FILE;
    uint32_t offset = 32;
    for (uint32_t index = 0; index < 32; ++index) {
        uint32_t command[2];
        memcpy(command, memory + offset, sizeof(command));
        if (command[0] == DC_LC_SYMTAB) {
            memcpy(&symoff, memory + offset + 8, 4);
            uint32_t nsyms = 0, stroff = 0;
            memcpy(&nsyms, memory + offset + 12, 4);
            memcpy(&stroff, memory + offset + 16, 4);
            uint8_t *table = memory + LINKEDIT_VM + (symoff - LINKEDIT_FILE);
            uint8_t *strings = memory + LINKEDIT_VM + (stroff - LINKEDIT_FILE);
            for (uint32_t i = 0; i < nsyms; ++i) {
                DCNList symbol;
                memcpy(&symbol, table + 16u * i, sizeof(symbol));
                if (strcmp((const char *)strings + symbol.n_strx, name) == 0) {
                    symbol.n_value = (uint64_t)target - (uint64_t)(uintptr_t)memory;
                    memcpy(table + 16u * i, &symbol, sizeof(symbol));
                }
            }
            return;
        }
        offset += command[1];
    }
}

static uintptr_t imageBase(int which) { return (uintptr_t)images[which].memory; }

/* -------------------- Stand-in SDL -------------------- */

static int swaps, slot_writes;
static void *last_window;
static void fakeSwapWindow(void *window) { ++swaps; last_window = window; }

enum { SWAP_LAZY_SLOT = DATA_VM + 8, SWAP_GOT_SLOT = GOT_VM + 8 };
static uintptr_t *swapSlot(int got) {
    return (uintptr_t *)(imageBase(SDL_HDLL) + (got ? SWAP_GOT_SLOT : SWAP_LAZY_SLOT));
}

/* -------------------- Real HL 1.10 runtime state -------------------- */

static hl_code *real_c1;
static hl_module *real_m1;
static hl_module *real_cur_modules[1];
static uint8_t *slot_memory;
static int total_slots;
static void *const old_c2hl_sentinel = (void *)(uintptr_t)0xdeadc201;
static void *const old_hl2c_sentinel = (void *)(uintptr_t)0xdead2c02;
static uintptr_t real_c2hl_addr, real_hl2c_addr;
static int real_trampoline_symbols;
static uint8_t *original_slots;
static void **original_entries;

typedef struct { hl_runtime_obj *rt; int findex; void *original; } CompareType;
static CompareType compare_types[32];
static int compare_type_count;
static int unproto_type_index = -1;

static char failure_message[512];
static int failed;
static int telemetry_jit_function;
static int telemetry_jit_code;
static int telemetry_flush_proto;
static int telemetry_add_root;
static int telemetry_patch_method;
static int telemetry_saw_null_c2hl;
static int telemetry_code_free;
static int telemetry_free_alloc;

static void fail(const char *message) {
    if (failed) return;
    failed = 1;
    snprintf(failure_message, sizeof(failure_message), "%s", message);
}

static int proto_named(const hl_type_obj *o, const char *ascii) {
    if (o == NULL || o->proto == NULL) return 0;
    for (int i = 0; i < o->nproto; ++i) {
        const hl_uchar *name = o->proto[i].name;
        if (name == NULL) continue;
        size_t k = 0;
        while (ascii[k] != 0 && name[k] == (unsigned char)ascii[k]) ++k;
        if (ascii[k] == 0 && name[k] == 0) return 1;
    }
    return 0;
}

#if defined(MGT_HOTPATCH_SYNTHETIC)
static hl_type *stock_class(const char *ascii) {
    for (int i = 0; i < real_c1->ntypes; ++i) {
        hl_type *t = real_c1->types + i;
        if (t->kind == HL_HOBJ && t->obj != NULL && dcNameEquals(t->obj->name, ascii)) return t;
    }
    return NULL;
}

/* A stock object whose method table dispatches to the class's first method. */
static int stock_object_dispatches(const char *class_name) {
    hl_type *t = stock_class(class_name);
    if (t == NULL) return 0;
    hl_object *object = hl_alloc_obj(t);
    return object != NULL && object->t->vobj_proto != NULL
        && object->t->vobj_proto[0] == real_m1->functions_ptrs[t->obj->proto[0].findex];
}
#endif

static int wrapped_jit_function(jit_ctx *ctx, hl_module *m, hl_function *f) {
    for (int i = 0; i < compare_type_count; ++i) {
        if (compare_types[i].rt->compareFun != (void *)(intptr_t)compare_types[i].findex) {
            fail("jit_function called while rt->compareFun was not substituted to an integer findex");
            return -1;
        }
    }
    ++telemetry_jit_function;
    return hl_jit_function(ctx, m, f);
}

static void *wrapped_jit_code(jit_ctx *ctx, hl_module *m, int *codesize, hl_debug_infos **debug,
                              hl_module *previous) {
    void *current = real_trampoline_symbols ? *(void **)real_c2hl_addr : NULL;
    if (current != NULL) {
        fail("hl_jit_code called while call_jit_c2hl was not reset to NULL");
    } else {
        telemetry_saw_null_c2hl = 1;
    }
    ++telemetry_jit_code;
    return hl_jit_code(ctx, m, codesize, debug, previous);
}

static void wrapped_jit_patch_method(void *old_fun, void **new_fun_table) {
    ++telemetry_patch_method;
    hl_jit_patch_method(old_fun, new_fun_table);
}

static void wrapped_jit_free(jit_ctx *ctx, unsigned char can_reset) {
    hl_jit_free(ctx, can_reset);
}

static void wrapped_flush_proto(hl_type *ot) {
    if (ot == NULL || (ot->kind != HL_HOBJ && ot->kind != HL_HSTRUCT) || ot->obj == NULL
        || ot->obj->rt == NULL) {
        fail("hl_flush_proto called on a type without a runtime object");
        return;
    }
    if (ot->obj->rt->methods == NULL) {
        fail("hl_flush_proto called on a class whose proto methods table was never populated");
        return;
    }
    ++telemetry_flush_proto;
    hl_flush_proto(ot);
}

static void wrapped_add_root(void *pointer) {
    ++telemetry_add_root;
    hl_add_root(pointer);
}

static void wrapped_code_free(hl_code *c) {
    ++telemetry_code_free;
    hl_code_free(c);
}

static void wrapped_free(hl_alloc *a) {
    ++telemetry_free_alloc;
    hl_free(a);
}

static DCHLThreadInfo *wrapped_get_thread(void) {
    return (DCHLThreadInfo *)hl_get_thread();
}

static void wrapped_throw_exc(void *exception) {
    hl_throw(exception);
}

/* -------------------- Platform shims for CommandMailbox.c -------------------- */

static int dcPlatformImage(const char *file_name, uintptr_t *base) {
    for (int index = 0; index < IMAGE_COUNT; ++index) {
        if (strcmp(images[index].name, file_name) != 0) continue;
        if (images[index].loaded) *base = imageBase(index);
        return images[index].loaded;
    }
    return 0;
}

static void *dcPlatformExport(uintptr_t image, const char *symbol) {
    if (image == imageBase(EXECUTABLE)) {
        if (strcmp(symbol, "hl_code_read") == 0) return (void *)hl_code_read;
        if (strcmp(symbol, "hl_module_alloc") == 0) return (void *)hl_module_alloc;
        if (strcmp(symbol, "hl_jit_alloc") == 0) return (void *)hl_jit_alloc;
        if (strcmp(symbol, "hl_jit_init") == 0) return (void *)hl_jit_init;
        if (strcmp(symbol, "hl_jit_function") == 0) return (void *)wrapped_jit_function;
        if (strcmp(symbol, "hl_jit_code") == 0) return (void *)wrapped_jit_code;
        if (strcmp(symbol, "hl_jit_patch_method") == 0) return (void *)wrapped_jit_patch_method;
        if (strcmp(symbol, "hl_jit_free") == 0) return (void *)wrapped_jit_free;
        if (strcmp(symbol, "hl_code_free") == 0) return (void *)wrapped_code_free;
    }
    if (image == imageBase(LIBHL)) {
        if (strcmp(symbol, "hl_type_size") == 0) return (void *)hl_type_size;
        if (strcmp(symbol, "hl_add_root") == 0) return (void *)wrapped_add_root;
        if (strcmp(symbol, "hl_flush_proto") == 0) return (void *)wrapped_flush_proto;
        if (strcmp(symbol, "hl_free") == 0) return (void *)wrapped_free;
        if (strcmp(symbol, "hl_get_thread") == 0) return (void *)wrapped_get_thread;
        if (strcmp(symbol, "hl_throw") == 0) return (void *)wrapped_throw_exc;
    }
    if (image == imageBase(LIBSDL2) && strcmp(symbol, "SDL_GL_SwapWindow") == 0)
        return (void *)fakeSwapWindow;
    return NULL;
}

static int dcPlatformWriteSlot(uintptr_t slot, uintptr_t expected, uintptr_t value) {
    ++slot_writes;
    uintptr_t *pointer = (uintptr_t *)slot;
    if (*pointer != expected) return INSTALL_RESTART_REQUIRED;
    *pointer = value;
    return 0;
}

static void dcPlatformFlushICache(void *address, size_t size) {
    __builtin___clear_cache((char *)address, (char *)address + size);
}

static int dcPlatformAllocNearGlobals(uintptr_t anchor, size_t need, void **out_block,
                                      size_t *out_map_size, int32_t *out_delta) {
    return dcDefaultAllocNearGlobals(anchor, need, out_block, out_map_size, out_delta);
}

/* -------------------- Own executable symbol lookup (macOS) -------------------- */

#if defined(__APPLE__)
#include <mach-o/dyld.h>

static int self_symbol(const char *wanted, uintptr_t *out) {
    const struct mach_header *header = _dyld_get_image_header(0);
    if (header == NULL) return 0;
    const uint8_t *base = (const uint8_t *)header;
    uint32_t ncmds = 0, sizeofcmds = 0;
    memcpy(&ncmds, base + 16, 4);
    memcpy(&sizeofcmds, base + 20, 4);
    (void)sizeofcmds;
    uint64_t text_vmaddr = 0, linkedit_vmaddr = 0, linkedit_fileoff = 0, linkedit_filesize = 0;
    uint32_t symoff = 0, nsyms = 0, stroff = 0, strsize = 0;
    int has_symtab = 0, has_linkedit = 0;
    uint32_t offset = 32;
    for (uint32_t index = 0; index < ncmds; ++index) {
        uint32_t command[2];
        memcpy(command, base + offset, sizeof(command));
        const uint8_t *body = base + offset;
        if (command[0] == DC_LC_SEGMENT_64) {
            char name[17] = {0};
            memcpy(name, body + 8, 16);
            if (strcmp(name, "__TEXT") == 0) {
                memcpy(&text_vmaddr, body + 24, 8);
            } else if (strcmp(name, "__LINKEDIT") == 0) {
                memcpy(&linkedit_vmaddr, body + 24, 8);
                memcpy(&linkedit_fileoff, body + 40, 8);
                memcpy(&linkedit_filesize, body + 48, 8);
                has_linkedit = 1;
            }
        } else if (command[0] == DC_LC_SYMTAB) {
            memcpy(&symoff, body + 8, 4);
            memcpy(&nsyms, body + 12, 4);
            memcpy(&stroff, body + 16, 4);
            memcpy(&strsize, body + 20, 4);
            has_symtab = 1;
        }
        offset += command[1];
    }
    if (!has_symtab || !has_linkedit || symoff < linkedit_fileoff || stroff < linkedit_fileoff) return 0;
    if (symoff - linkedit_fileoff + (uint64_t)nsyms * 16 > linkedit_filesize
        || stroff - linkedit_fileoff + strsize > linkedit_filesize)
        return 0;
    uintptr_t slide = (uintptr_t)base - (uintptr_t)text_vmaddr;
    const DCNList *symbols = (const DCNList *)(slide + linkedit_vmaddr + (symoff - linkedit_fileoff));
    const uint8_t *strings = (const uint8_t *)(slide + linkedit_vmaddr + (stroff - linkedit_fileoff));
    for (uint32_t i = 0; i < nsyms; ++i) {
        DCNList symbol;
        memcpy(&symbol, symbols + i, sizeof(symbol));
        if (symbol.n_strx >= strsize) continue;
        const char *name = (const char *)strings + symbol.n_strx;
        if (strcmp(name, wanted) == 0) {
            *out = slide + (uintptr_t)symbol.n_value;
            return 1;
        }
    }
    return 0;
}
#else
static int self_symbol(const char *wanted, uintptr_t *out) {
    (void)wanted;
    (void)out;
    return 0;
}
#endif

/* -------------------- Fixture setup -------------------- */

static unsigned char *read_file_all(const char *path, int *out_size) {
    FILE *fp = fopen(path, "rb");
    if (!fp) return NULL;
    if (fseek(fp, 0, SEEK_END) != 0) { fclose(fp); return NULL; }
    long len = ftell(fp);
    if (len <= 0 || len > 512L * 1024L * 1024L) { fclose(fp); return NULL; }
    rewind(fp);
    unsigned char *buf = malloc((size_t)len);
    if (!buf) { fclose(fp); return NULL; }
    if (fread(buf, 1, (size_t)len, fp) != (size_t)len) {
        free(buf);
        fclose(fp);
        return NULL;
    }
    fclose(fp);
    *out_size = (int)len;
    return buf;
}

static int setup_images(void) {
    const uint8_t uuids[IMAGE_COUNT][16] = {
        { MGT_SUPPORTED_GAME_UUID_BYTES }, { DC_LIBHL_UUID_BYTES },
        { DC_SDL_HDLL_UUID_BYTES }, { DC_LIBSDL2_UUID_BYTES },
    };
    const FakeSymbol executable_symbols[] = {
        { "_main", DC_N_SECT | 0x01, 0x100 },
        { "_cur_modules", DC_N_SECT, VARIABLES_VM },
        { "_modules_count", DC_N_SECT, VARIABLES_VM + 8 },
        { "_call_jit_c2hl", DC_N_SECT, VARIABLES_VM + 16 },
        { "_call_jit_hl2c", DC_N_SECT, VARIABLES_VM + 24 },
    };
    buildImage(&images[EXECUTABLE], "deadcells", DC_MH_EXECUTE, uuids[EXECUTABLE],
               executable_symbols, 5, NULL, 0, NULL, 0);
    buildImage(&images[LIBHL], DC_LIBHL_NAME, DC_MH_DYLIB, uuids[LIBHL], NULL, 0, NULL, 0, NULL, 0);
    const FakeSymbol sdl_symbols[] = {
        { "_SDL_Delay", 0x01, 0 },
        { "_SDL_GL_SwapWindow", 0x01, 0 },
        { "_hl_win_swap_window", DC_N_SECT, 0x200 },
    };
    const uint32_t lazy[] = { 0, 1 };
    const uint32_t got[] = { DC_INDIRECT_SYMBOL_LOCAL, 1 };
    buildImage(&images[SDL_HDLL], DC_SDL_HDLL_NAME, DC_MH_BUNDLE, uuids[SDL_HDLL],
               sdl_symbols, 3, lazy, 2, got, 2);
    buildImage(&images[LIBSDL2], DC_LIBSDL2_NAME, DC_MH_DYLIB, uuids[LIBSDL2], NULL, 0, NULL, 0, NULL, 0);
    *swapSlot(0) = (uintptr_t)fakeSwapWindow;
    *swapSlot(1) = (uintptr_t)fakeSwapWindow;
    return 0;
}

static int setup_real_module(const char *stock_path) {
    int stock_size = 0;
    unsigned char *stock = read_file_all(stock_path, &stock_size);
    if (!stock) return -1;
    char *err = NULL;
    real_c1 = hl_code_read(stock, stock_size, &err);
    if (!real_c1 || err) {
        fprintf(stderr, "stock hl_code_read failed: %s\n", err ? err : "unknown");
        return -1;
    }
    free(stock); /* hl_code_read copies all data into its allocator. */
    real_m1 = hl_module_alloc(real_c1);
    if (!real_m1) return -1;
    total_slots = real_c1->nfunctions + real_c1->nnatives;
    size_t slot_bytes = (size_t)total_slots * 16u;
    slot_memory = mmap(NULL, slot_bytes, PROT_READ | PROT_WRITE | PROT_EXEC,
                       MAP_PRIVATE | MAP_ANON, -1, 0);
    if (slot_memory == MAP_FAILED) return -1;
    for (int i = 0; i < total_slots; ++i) {
        uint8_t *slot = slot_memory + (size_t)i * 16u;
        slot[0] = 0xC3; /* ret */
        memset(slot + 1, 0x90, 15);
    }
    for (int i = 0; i < real_c1->nfunctions; ++i) {
        hl_function *f = real_c1->functions + i;
        real_m1->functions_indexes[f->findex] = i;
        real_m1->ctx.functions_types[f->findex] = f->type;
        real_m1->functions_ptrs[f->findex] = slot_memory + (size_t)f->findex * 16u;
    }
    for (int i = 0; i < real_c1->nnatives; ++i) {
        hl_native *n = real_c1->natives + i;
        real_m1->functions_indexes[n->findex] = i + real_c1->nfunctions;
        real_m1->ctx.functions_types[n->findex] = n->t;
        real_m1->functions_ptrs[n->findex] = slot_memory + (size_t)n->findex * 16u;
    }
    /* Mirror hl_module_init_indexes for runtime type metadata. */
    for (int i = 0; i < real_c1->ntypes; ++i) {
        hl_type *t = real_c1->types + i;
        switch (t->kind) {
        case HL_HOBJ:
        case HL_HSTRUCT:
            if (t->obj == NULL) break;
            t->obj->m = &real_m1->ctx;
            if ((intptr_t)t->obj->global_value > 0
                && (intptr_t)t->obj->global_value <= real_c1->nglobals)
                t->obj->global_value = (void **)(real_m1->globals_data
                    + real_m1->globals_indexes[(int)(intptr_t)t->obj->global_value - 1]);
            for (int j = 0; j < t->obj->nproto; ++j) {
                hl_obj_proto *p = t->obj->proto + j;
                if (p->findex < 0 || p->findex >= total_slots) continue;
                int idx = real_m1->functions_indexes[p->findex];
                if (idx >= 0 && idx < real_c1->nfunctions) {
                    hl_function *f = real_c1->functions + idx;
                    f->obj = t->obj;
                    f->field.name = p->name;
                }
            }
            break;
        case HL_HENUM:
            if (t->tenum == NULL) break;
            hl_init_enum(t, &real_m1->ctx);
            if ((intptr_t)t->tenum->global_value > 0
                && (intptr_t)t->tenum->global_value <= real_c1->nglobals)
                t->tenum->global_value = (void **)(real_m1->globals_data
                    + real_m1->globals_indexes[(int)(intptr_t)t->tenum->global_value - 1]);
            break;
        case HL_HVIRTUAL:
            if (t->virt != NULL) hl_init_virtual(t, &real_m1->ctx);
            break;
        default:
            break;
        }
    }
    /* Populate object prototypes that carry __compare so rt->compareFun holds
     * a native code pointer exactly as in the live game after startup. */
    for (int i = 0; i < real_c1->ntypes && compare_type_count < 32; ++i) {
        hl_type *t = real_c1->types + i;
        if ((t->kind != HL_HOBJ && t->kind != HL_HSTRUCT) || t->obj == NULL
            || !proto_named(t->obj, "__compare"))
            continue;
        hl_get_obj_proto(t);
        if (t->obj->rt != NULL && t->obj->rt->compareFun != NULL) {
            int fi = -1;
            for (int j = 0; j < t->obj->nproto; ++j) {
                const hl_uchar *name = t->obj->proto[j].name;
                const char *ascii = "__compare";
                size_t k = 0;
                while (ascii[k] != 0 && name != NULL && name[k] == (unsigned char)ascii[k]) ++k;
                if (ascii[k] == 0 && name != NULL && name[k] == 0) fi = t->obj->proto[j].findex;
            }
            compare_types[compare_type_count++] = (CompareType){ t->obj->rt, fi, t->obj->rt->compareFun };
        }
    }
    /* Create one runtime object without populating its methods table, with
     * bindings present, to exercise the hl_flush_proto guard (obj.c:390). */
    for (int i = 0; i < real_c1->ntypes; ++i) {
        hl_type *t = real_c1->types + i;
        if (t->kind != HL_HOBJ || t->obj == NULL || t->obj->nbindings <= 0) continue;
        if (t->obj->rt != NULL) continue;
        hl_get_obj_rt(t);
        if (t->obj->rt != NULL && t->obj->rt->methods == NULL) {
            unproto_type_index = i;
            break;
        }
    }
    real_cur_modules[0] = real_m1;
    put64(images[EXECUTABLE].memory + VARIABLES_VM, (uint64_t)(uintptr_t)real_cur_modules);
    put32(images[EXECUTABLE].memory + VARIABLES_VM + 8, 1);

    /* Make production's _call_jit_c2hl/_call_jit_hl2c symbols resolve to the
     * linked jit.c statics, so the reset/restore quirk is really exercised. */
    if (self_symbol("_call_jit_c2hl", &real_c2hl_addr)
        && self_symbol("_call_jit_hl2c", &real_hl2c_addr)) {
        real_trampoline_symbols = 1;
        retargetSymbol(&images[EXECUTABLE], "_call_jit_c2hl", real_c2hl_addr);
        retargetSymbol(&images[EXECUTABLE], "_call_jit_hl2c", real_hl2c_addr);
        /* Simulate startup: compile the stock module once so jit.c's static
         * trampolines are already non-NULL before the hot-patch install. */
        jit_ctx *startup = hl_jit_alloc();
        if (!startup) return -1;
        hl_jit_init(startup, real_m1);
        int codesize = 0;
        hl_debug_infos *debug = NULL;
        void *code = hl_jit_code(startup, real_m1, &codesize, &debug, NULL);
        hl_jit_free(startup, 0);
        if (code == NULL || codesize <= 0 || *(void **)real_c2hl_addr == NULL) return -1;
    } else {
        put64(images[EXECUTABLE].memory + VARIABLES_VM + 16, (uint64_t)(uintptr_t)old_c2hl_sentinel);
        put64(images[EXECUTABLE].memory + VARIABLES_VM + 24, (uint64_t)(uintptr_t)old_hl2c_sentinel);
    }
    return 0;
}

int main(int argc, char **argv) {
    if (argc < 3 || argc > 5) {
        fprintf(stderr, "usage: %s <stock_hlboot.dat> <slim_overlay.hl> [patchedCount] [rootCount]\n", argv[0]);
        return 64;
    }
    int expected_patched = argc >= 4 ? atoi(argv[3]) : 0;
    int expected_roots = argc >= 5 ? atoi(argv[4]) : 0;
    int stack_top = 0;
    hl_global_init();
    hl_register_thread(&stack_top);
    if (setup_images() != 0 || setup_real_module(argv[1]) != 0) {
        fprintf(stderr, "fixture setup failed\n");
        return 1;
    }
    int overlay_size = 0;
    unsigned char *overlay_bytes = read_file_all(argv[2], &overlay_size);
    if (!overlay_bytes) {
        fprintf(stderr, "cannot read overlay %s\n", argv[2]);
        return 1;
    }
    original_slots = malloc((size_t)total_slots * 12u);
    original_entries = malloc(sizeof(void *) * (size_t)total_slots);
    if (!original_slots || !original_entries) return 1;
    for (int i = 0; i < total_slots; ++i) {
        memcpy(original_slots + (size_t)i * 12u, slot_memory + (size_t)i * 16u, 12);
        original_entries[i] = real_m1->functions_ptrs[i];
    }
    void *old_c2hl_before = real_trampoline_symbols ? *(void **)real_c2hl_addr : old_c2hl_sentinel;
    void *old_hl2c_before = real_trampoline_symbols ? *(void **)real_hl2c_addr : old_hl2c_sentinel;

    DCHLThreadInfo *thread = (DCHLThreadInfo *)hl_get_thread();
    DCHLTrapCtx *trap_before = thread != NULL ? thread->trap_current : NULL;
    char diagnostic[512] = {0};
    int status = dcInstall(imageBase(EXECUTABLE), overlay_bytes, (size_t)overlay_size,
                           diagnostic, sizeof(diagnostic));
    if (thread != NULL && thread->trap_current != trap_before) {
        printf("{\"ok\":false,\"stage\":\"trapRestore\"}\n");
        return 1;
    }
    if (status != 0) {
        printf("{\"ok\":false,\"stage\":\"install\",\"status\":%d,\"diagnostic\":\"%s\",\"fixture\":\"%s\"}\n",
               status, diagnostic, failure_message);
        return 1;
    }
    if (failed) {
        printf("{\"ok\":false,\"stage\":\"telemetry\",\"fixture\":\"%s\"}\n", failure_message);
        return 1;
    }
    if (!overlay.patched || overlay.count <= 0 || (expected_patched > 0 && overlay.count != expected_patched)) {
        printf("{\"ok\":false,\"stage\":\"patch\",\"count\":%d,\"expected\":%d}\n",
               overlay.count, expected_patched);
        return 1;
    }
    if (expected_roots > 0 && telemetry_add_root != expected_roots) {
        printf("{\"ok\":false,\"stage\":\"roots\",\"roots\":%d,\"expected\":%d}\n",
               telemetry_add_root, expected_roots);
        return 1;
    }
    if (real_trampoline_symbols) {
        if (*(void **)real_c2hl_addr != old_c2hl_before || *(void **)real_hl2c_addr != old_hl2c_before) {
            printf("{\"ok\":false,\"stage\":\"trampolines\"}\n");
            return 1;
        }
    }
    for (int i = 0; i < compare_type_count; ++i) {
        if (compare_types[i].rt->compareFun != compare_types[i].original) {
            printf("{\"ok\":false,\"stage\":\"compareFunRestore\",\"index\":%d}\n", i);
            return 1;
        }
    }
    int patched_entries = 0;
    for (int i = 0; i < total_slots; ++i) {
        const uint8_t *now = slot_memory + (size_t)i * 16u;
        const uint8_t *was = original_slots + (size_t)i * 12u;
        if (memcmp(now, was, 12) == 0) continue;
        if (now[0] != 0x48 || now[1] != 0xB8 || now[10] != 0xFF || now[11] != 0x20) {
            printf("{\"ok\":false,\"stage\":\"prologue\",\"findex\":%d}\n", i);
            return 1;
        }
        ++patched_entries;
    }
    if (patched_entries != overlay.count) {
        printf("{\"ok\":false,\"stage\":\"prologueCount\",\"patched\":%d,\"count\":%d}\n",
               patched_entries, overlay.count);
        return 1;
    }
    int executed_boot = 0, shared_class_tables = 0;
#if defined(MGT_HOTPATCH_SYNTHETIC)
    {
        /* Stock code creates the first StockFirst, overlay code the first
         * OverlayFirst. Each side must then be able to call methods on the
         * class the other side created first. */
        if (!stock_object_dispatches("StockFirst")) {
            printf("{\"ok\":false,\"stage\":\"stockFirstClass\"}\n");
            return 1;
        }
        typedef int (*SyntheticBootFn)(void *, void *);
        SyntheticBootFn boot = (SyntheticBootFn)real_m1->functions_ptrs[DC_EXPECTED_BOOT_UPDATE_FINDEX];
        static int dummy_a, dummy_b;
        if (boot == NULL || boot(NULL, NULL) != 0 || boot(&dummy_a, &dummy_b) != 0) {
            printf("{\"ok\":false,\"stage\":\"executeBoot\"}\n");
            return 1;
        }
        executed_boot = 1;
        if (!stock_object_dispatches("OverlayFirst")) {
            printf("{\"ok\":false,\"stage\":\"overlayFirstClass\"}\n");
            return 1;
        }
        shared_class_tables = 1;
    }
#endif
    int reverted = dcRevertOverlay(&runtime);
    if (reverted != overlay.count) {
        printf("{\"ok\":false,\"stage\":\"revert\",\"reverted\":%d}\n", reverted);
        return 1;
    }
    for (int i = 0; i < total_slots; ++i) {
        if (memcmp(slot_memory + (size_t)i * 16u, original_slots + (size_t)i * 12u, 12) != 0
            || real_m1->functions_ptrs[i] != original_entries[i]) {
            printf("{\"ok\":false,\"stage\":\"revertSlot\",\"findex\":%d}\n", i);
            return 1;
        }
    }
    if (dcReapplyOverlay(&runtime, diagnostic, sizeof(diagnostic)) != 0 || !overlay.patched) {
        printf("{\"ok\":false,\"stage\":\"reapply\",\"diagnostic\":\"%s\"}\n", diagnostic);
        return 1;
    }
    if (dcRevertOverlay(&runtime) != overlay.count) {
        printf("{\"ok\":false,\"stage\":\"secondRevert\"}\n");
        return 1;
    }
    for (int i = 0; i < total_slots; ++i) {
        if (memcmp(slot_memory + (size_t)i * 16u, original_slots + (size_t)i * 12u, 12) != 0) {
            printf("{\"ok\":false,\"stage\":\"secondRevertSlot\",\"findex\":%d}\n", i);
            return 1;
        }
    }
    int bad_overlay_refused = 0;
    const char *bad_path = getenv("MGT_HOTPATCH_BAD_OVERLAY");
    if (bad_path != NULL && bad_path[0] != 0) {
        int bad_size = 0;
        unsigned char *bad_bytes = read_file_all(bad_path, &bad_size);
        if (!bad_bytes) {
            printf("{\"ok\":false,\"stage\":\"badOverlayRead\"}\n");
            return 1;
        }
        char bad_diag[512] = {0};
        int bad_status = dcCompileAndCommitOverlay(&runtime, bad_bytes, (size_t)bad_size,
                                                   bad_diag, sizeof(bad_diag));
        free(bad_bytes);
        if (bad_status == 0 || overlay.patched) {
            printf("{\"ok\":false,\"stage\":\"badOverlayAccepted\"}\n");
            return 1;
        }
        for (int i = 0; i < total_slots; ++i) {
            if (memcmp(slot_memory + (size_t)i * 16u, original_slots + (size_t)i * 12u, 12) != 0) {
                printf("{\"ok\":false,\"stage\":\"badOverlayMutated\",\"findex\":%d}\n", i);
                return 1;
            }
        }
        for (int i = 0; i < compare_type_count; ++i) {
            if (compare_types[i].rt->compareFun != compare_types[i].original) {
                printf("{\"ok\":false,\"stage\":\"badOverlayCompareFun\"}\n");
                return 1;
            }
        }
        bad_overlay_refused = 1;
    }
    printf("{\"ok\":true,\"patchedCount\":%d,\"roots\":%d,\"jitFunctions\":%d,\"jitCode\":%d,"
           "\"flushProtos\":%d,\"compareTypes\":%d,\"realTrampolines\":%s,"
           "\"sawNullC2hl\":%s,\"unprotoType\":%d,\"badOverlayRefused\":%s,\"executedBoot\":%s,"
           "\"sharedClassTables\":%s}\n",
           overlay.count, telemetry_add_root, telemetry_jit_function, telemetry_jit_code,
           telemetry_flush_proto, compare_type_count, real_trampoline_symbols ? "true" : "false",
           telemetry_saw_null_c2hl ? "true" : "false", unproto_type_index,
           bad_overlay_refused ? "true" : "false", executed_boot ? "true" : "false",
           shared_class_tables ? "true" : "false");
    return 0;
}
