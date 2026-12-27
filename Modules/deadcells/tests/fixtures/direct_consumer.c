/* The production Dead Cells Route C consumer (CommandMailbox.c) against
 * stand-in Mach-O images and a C model of the HashLink 1.10 JIT/module
 * runtime. No game, debugger or listener: the test drives image/symbol
 * verification, +/-2 GiB near-address globals allocation, 33 GC root
 * registrations, atomic JIT compile + _call_jit_c2hl/_call_jit_hl2c
 * reset/restore, Variant B 12-byte entry patching + icache flush + clean
 * revert, SDL_GL_SwapWindow <-> 8-global bridge <-> Boot.update round-trips,
 * and Hard Rule 2 MGT_MAILBOX_UNKNOWN fencing directly. */
#if defined(__APPLE__)
#define _DARWIN_C_SOURCE 1
#else
#define _POSIX_C_SOURCE 200809L
#define _DEFAULT_SOURCE 1
#endif
#include <math.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>

static int fixture_main_thread = 1;
static int fixtureMainThread(void) { return fixture_main_thread; }
#define pthread_main_np fixtureMainThread
#define MGT_MAILBOX_RUNTIME_TEST 1
#define MGT_MAILBOX_TEST_WAKE_SOCKET 1
/* Stand-in identities for the fixture's SDL images. */
#define DC_SDL_HDLL_UUID_BYTES 0x5d, 0x11, 0xfa, 0xce, 0, 0, 0x40, 0, 0x80, 0, 0, 0, 0, 0, 0, 0x01
#define DC_LIBSDL2_UUID_BYTES 0x5d, 0x12, 0xfa, 0xce, 0, 0, 0x40, 0, 0x80, 0, 0, 0, 0, 0, 0, 0x02
#include "CommandMailbox.c"

#define EXPORTED __attribute__((visibility("default")))

/* -------------------- Stand-in Mach-O images -------------------- */

enum {
    IMAGE_SIZE = 0x4000, DATA_VM = 0x1000, GOT_VM = 0x1100, VARIABLES_VM = 0x1800,
    LINKEDIT_VM = 0x3000, LINKEDIT_FILE = 0x2000
};

typedef struct { const char *name; uint8_t type; uint64_t value; } FakeSymbol;

typedef struct {
    const char *name;
    uint8_t *memory;
    int loaded;
} FakeImage;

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

static uintptr_t imageBase(int which) { return (uintptr_t)images[which].memory; }

/* -------------------- Stand-in SDL -------------------- */

static int swaps, delays, other_swaps;
static void *last_window;
static void fakeSwapWindow(void *window) { ++swaps; last_window = window; }
static void fakeOtherSwapWindow(void *window) { (void)window; ++other_swaps; }
static void fakeDelay(void *unused) { (void)unused; ++delays; }

enum { SWAP_LAZY_SLOT = DATA_VM + 8, SWAP_GOT_SLOT = GOT_VM + 8 };

static uintptr_t *swapSlot(int got) {
    return (uintptr_t *)(imageBase(SDL_HDLL) + (got ? SWAP_GOT_SLOT : SWAP_LAZY_SLOT));
}

/* -------------------- Stand-in HashLink 1.10 JIT runtime -------------------- */

enum {
    T_VOID = 0, T_I32 = 3, T_F64 = 6, T_BOOL = 7, T_HDYN = 9, T_STRING = 13, T_BYTES = 14,
    T_COMPARE_OBJ = 100, T_UNPROTO_OBJ = 101, T_ENUM_SHOP = 10506,
    T_FUN_BOOT = 200, T_FUN_HOOK = 201,
    FAKE_APPENDED_GLOBALS = 76,
    FAKE_APPENDED_PTR_GLOBALS = 33,
    FAKE_PATCHED_FUNCTIONS = 60
};

static hl_module fake_m1;
static hl_code fake_c1;
static hl_module *fake_modules[1];
static hl_module **fake_cur_modules;
static hl_type *c1_types;
static hl_type **c1_globals;
static hl_native *c1_natives;
static hl_function *c1_functions;
static int *c1_globals_indexes;
static unsigned char *c1_globals_data;
static void **c1_functions_ptrs;
static int *c1_functions_indexes;
static hl_type_obj c1_string_obj;
static hl_runtime_obj c1_string_rt;
static void *c1_string_methods[1];
static hl_type_obj c1_compare_obj, c1_unproto_obj;
static hl_runtime_obj c1_compare_rt, c1_unproto_rt;
static hl_obj_proto c1_compare_proto;
static hl_type c1_compare_fun_type;
static hl_type_fun c1_compare_fun;
static hl_type *c1_compare_args[2];
static hl_type **c1_functions_types;
static hl_module_context c1_ctx;
static hl_uchar compare_proto_name[] = { '_', '_', 'c', 'o', 'm', 'p', 'a', 'r', 'e', 0 };
static hl_uchar compare_class_name[] = { 'C', 'o', 'm', 'p', 'a', 'r', 'e', 'M', 'o', 'd', 'e', 'l', 0 };
static hl_uchar unproto_class_name[] = { 'U', 'n', 'p', 'r', 'o', 't', 'o', 'M', 'o', 'd', 'e', 'l', 0 };
static int jit_compare_substituted;
static void *const compare_fun_pointer = (void *)(uintptr_t)0x7f123456;
static hl_type_fun c1_fun_boot, c1_fun_hook;
static hl_type_enum c1_shop_enum;
static hl_enum_construct c1_shop_construct;
static hl_type *c1_shop_params[2];
static hl_uchar string_class_name[] = { 'S', 't', 'r', 'i', 'n', 'g', 0 };
static uint8_t stock_entries[FAKE_PATCHED_FUNCTIONS][16];
static int patched_findexes[FAKE_PATCHED_FUNCTIONS];
static void *orig_c2hl_sentinel = (void *)0xdeadc201;
static void *orig_hl2c_sentinel = (void *)0xdead2c02;

/* Telemetry & fault injection */
static int hl_errors;
static int roots_added;
static void *roots_list[128];
static int icache_flushes;
static int proto_flushes;
static int jit_functions_compiled;
static int jit_code_saw_null_c2hl;
static int jit_free_calls;
static int near_mmap_fault;
static int overlay_break;
static int jit_function_fault;
static int jit_code_fault;
static int throw_on_jit_function;
static int fake_throws;
static DCHLThreadInfo fake_thread;
static const char *hidden_export;
static int slot_write_fault;
static int slot_writes;

/* Simulated Boot.update game world state */
static int sim_in_run = 1;
static int sim_run_id = 12;
static int sim_money = 606;
static int sim_cells = 1;
static int sim_debt = 40;
static int sim_life = 90;
static int sim_max_life = 100;
static int sim_curse = 3;
static double sim_game_time = 321.25;
static int sim_stop_game_time = 0;
static int sim_invincible = 0;
static int sim_infinite_gold = 0;
static int sim_map_revealed = 0;
static int sim_scene_id = 35;
static int sim_profile_id = 1;
static int sim_last_profile_id = 0;
static int sim_profile_generation = 0;
static char sim_level_id[64] = "PrisonStart";
static int sim_abort_next = 0;
static int sim_bad_receipt_next = 0;
static int sim_skip_consume_next = 0;
static int sim_boot_executions = 0;
static hl_string sim_receipt_str;
static hl_uchar sim_receipt_utf16[4096];

struct jit_ctx {
    hl_module *m;
    int next_pos;
    int compiled;
};

static int fakeTypeSize(hl_type *t) {
    if (t == NULL) { ++hl_errors; return 0; }
    switch (t->kind) {
    case HL_HVOID: return 0;
    case HL_HUI8: case HL_HBOOL: return 1;
    case HL_HUI16: return 2;
    case HL_HI32: case HL_HF32: return 4;
    case HL_HI64: case HL_HF64: return 8;
    default: return (int)sizeof(void *);
    }
}

static void fakeAddRoot(void *pointer) {
    if (roots_added < (int)(sizeof(roots_list) / sizeof(roots_list[0])))
        roots_list[roots_added] = pointer;
    ++roots_added;
}

static void fakeFlushProto(hl_type *ot) {
    if (ot == NULL || (ot->kind != HL_HOBJ && ot->kind != HL_HSTRUCT) || ot->obj == NULL
        || ot->obj->rt == NULL || ot->obj->rt->methods == NULL) {
        ++hl_errors;
        return;
    }
    ++proto_flushes;
}

static hl_code *fakeCodeRead(const unsigned char *data, int size, char **error_msg) {
    if (data == NULL || size < 4 || memcmp(data, "HLB\x04", 4) != 0) {
        if (error_msg) *error_msg = "Invalid magic in Direct overlay";
        return NULL;
    }
    if (overlay_break == 1) {
        if (error_msg) *error_msg = "Simulated hl_code_read parse failure";
        return NULL;
    }
    hl_code *c2 = calloc(1, sizeof(hl_code));
    c2->version = fake_c1.version;
    c2->nints = fake_c1.nints + 4;
    c2->nfloats = fake_c1.nfloats;
    c2->nstrings = fake_c1.nstrings + 17;
    c2->ntypes = fake_c1.ntypes;
    c2->nglobals = fake_c1.nglobals + FAKE_APPENDED_GLOBALS;
    c2->nnatives = fake_c1.nnatives;
    c2->nfunctions = fake_c1.nfunctions;
    c2->nconstants = fake_c1.nconstants;
    c2->entrypoint = fake_c1.entrypoint;

    c2->types = calloc((size_t)c2->ntypes, sizeof(hl_type));
    memcpy(c2->types, c1_types, (size_t)c2->ntypes * sizeof(hl_type));
    /* Copy distinct fun/enum/obj descriptors pointing into c2->types. */
    hl_type_fun *f_boot = calloc(1, sizeof(hl_type_fun));
    f_boot->ret = c2->types + T_VOID;
    hl_type_fun *f_hook = calloc(1, sizeof(hl_type_fun));
    f_hook->ret = c2->types + T_I32;
    c2->types[T_FUN_BOOT].fun = f_boot;
    c2->types[T_FUN_HOOK].fun = f_hook;

    hl_type_enum *shop_enum = calloc(1, sizeof(hl_type_enum));
    hl_enum_construct *shop_k = calloc(1, sizeof(hl_enum_construct));
    hl_type **shop_params = calloc(3, sizeof(hl_type *));
    shop_params[0] = c2->types + T_STRING;
    shop_params[1] = c2->types + T_I32;
    shop_params[2] = c2->types + T_BOOL;
    shop_k->nparams = overlay_break == 3 ? 3 : 2;
    shop_k->params = shop_params;
    shop_enum->nconstructs = 1;
    shop_enum->constructs = shop_k;
    c2->types[T_ENUM_SHOP].tenum = shop_enum;

    c2->globals = calloc((size_t)c2->nglobals, sizeof(hl_type *));
    for (int i = 0; i < fake_c1.nglobals; ++i) {
        ptrdiff_t tidx = fake_c1.globals[i] - fake_c1.types;
        c2->globals[i] = c2->types + tidx;
    }
    /* First 8 appended globals = DirectOverlayABI.h bridge. */
    static const int bridge_types[8] = { T_I32, T_BYTES, T_I32, T_I32, T_I32, T_I32, T_STRING, T_I32 };
    for (int b = 0; b < 8; ++b) c2->globals[fake_c1.nglobals + b] = c2->types + bridge_types[b];
    /* Remaining 68 appended globals: 31 pointer-typed (total 33 GC roots) + 37 scalar. */
    for (int i = 8; i < FAKE_APPENDED_GLOBALS; ++i) {
        c2->globals[fake_c1.nglobals + i] = c2->types + (i < 8 + (FAKE_APPENDED_PTR_GLOBALS - 2) ? T_STRING : T_BOOL);
    }

    c2->natives = calloc((size_t)c2->nnatives, sizeof(hl_native));
    for (int i = 0; i < c2->nnatives; ++i) {
        c2->natives[i] = fake_c1.natives[i];
        c2->natives[i].t = c2->types + (fake_c1.natives[i].t - fake_c1.types);
    }

    c2->functions = calloc((size_t)c2->nfunctions, sizeof(hl_function));
    for (int i = 0; i < c2->nfunctions; ++i) {
        c2->functions[i].findex = fake_c1.functions[i].findex;
        c2->functions[i].type = c2->types + (fake_c1.functions[i].type - fake_c1.types);
        c2->functions[i].nops = 0;
    }
    for (int k = 0; k < FAKE_PATCHED_FUNCTIONS; ++k) {
        int fi = patched_findexes[k];
        int idx = c1_functions_indexes[fi];
        c2->functions[idx].nops = (k == 0 && overlay_break == 7) ? 0 : 12;
    }

    /* Fault injections for parity checks. */
    if (overlay_break == 2) c2->ntypes -= 1;
    if (overlay_break == 4) c2->globals[0] = c2->types + T_F64;
    if (overlay_break == 5) c2->globals[fake_c1.nglobals + DC_GLOBAL_REQ_BYTES] = c2->types + T_I32;
    if (overlay_break == 6) c2->functions[c1_functions_indexes[DC_BOOT_UPDATE_FINDEX]].type = c2->types + T_FUN_HOOK;
    return c2;
}

static hl_module *fakeModuleAlloc(hl_code *c) {
    hl_module *m = calloc(1, sizeof(hl_module));
    int total = c->nfunctions + c->nnatives;
    m->code = c;
    m->globals_indexes = calloc((size_t)c->nglobals, sizeof(int));
    m->globals_data = calloc(1, 64);
    m->functions_ptrs = calloc((size_t)total, sizeof(void *));
    m->functions_indexes = calloc((size_t)total, sizeof(int));
    m->ctx.functions_ptrs = m->functions_ptrs;
    m->ctx.functions_types = calloc((size_t)total, sizeof(hl_type *));
    return m;
}

static jit_ctx *fakeJitAlloc(void) {
    jit_ctx *ctx = calloc(1, sizeof(jit_ctx));
    ctx->next_pos = 64;
    return ctx;
}

static void fakeJitInit(jit_ctx *ctx, hl_module *m) {
    ctx->m = m;
}

static int fakeJitFunction(jit_ctx *ctx, hl_module *m, hl_function *f) {
    (void)m;
    if (c1_compare_rt.compareFun != (void *)(intptr_t)1000) {
        /* Models jit.c:2126/2141: a code pointer used as a findex is a crash. */
        ++hl_errors;
        return -1;
    }
    if (throw_on_jit_function && ctx->compiled == 2) {
        fake_thread.exc_value = (void *)(uintptr_t)0x1234;
        if (fake_thread.trap_current != NULL) longjmp(fake_thread.trap_current->buf, 1);
        ++hl_errors;
        return -1;
    }
    ++jit_compare_substituted;
    if (jit_function_fault && ctx->compiled == 3) return -1;
    int pos = ctx->next_pos;
    ctx->next_pos += 32;
    ctx->compiled++;
    ++jit_functions_compiled;
    (void)f;
    return pos;
}

static void *fakeJitCode(jit_ctx *ctx, hl_module *m, int *codesize, hl_debug_infos **debug, hl_module *previous) {
    (void)m;
    (void)previous;
    void *cur_c2hl = *(void **)(images[EXECUTABLE].memory + VARIABLES_VM + 16);
    jit_code_saw_null_c2hl = (cur_c2hl == NULL);
    /* Mirror HL 1.10 jit.c:4162 mutating both trampolines during hl_jit_code. */
    *(void **)(images[EXECUTABLE].memory + VARIABLES_VM + 16) = (void *)0x11111111;
    *(void **)(images[EXECUTABLE].memory + VARIABLES_VM + 24) = (void *)0x22222222;
    if (jit_code_fault) {
        *codesize = 0;
        return NULL;
    }
    *codesize = ctx->next_pos;
    if (debug) *debug = NULL;
    return calloc(1, (size_t)ctx->next_pos);
}

static void fakeJitPatchMethod(void *old_fun, void **new_fun_table) {
    unsigned char *b = (unsigned char *)old_fun;
    unsigned long long addr = (unsigned long long)(uintptr_t)new_fun_table;
    b[0] = 0x48;
    b[1] = 0xB8;
    for (int i = 0; i < 8; ++i) b[2 + i] = (unsigned char)(addr >> (8 * i));
    b[10] = 0xFF;
    b[11] = 0x20;
}

static void fakeJitFree(jit_ctx *ctx, unsigned char can_reset) {
    ++jit_free_calls;
    if (!can_reset) free(ctx);
}

static void fakeCodeFree(hl_code *c) { free(c); }
static void fakeFree(hl_alloc *a) { (void)a; }
static DCHLThreadInfo *fakeGetThread(void) { return &fake_thread; }
static void fakeThrow(void *exception) {
    ++fake_throws;
    fake_thread.exc_value = exception;
    if (fake_thread.trap_current != NULL) longjmp(fake_thread.trap_current->buf, 1);
}

/* -------------------- Simulated patched Boot.update -------------------- */

static void formatDecimal(double value, char *out, size_t cap) {
    if (!isfinite(value)) {
        snprintf(out, cap, "-");
        return;
    }
    for (int prec = 1; prec <= 17; ++prec) {
        int n = snprintf(out, cap, "%.*g", prec, value);
        if (n > 0 && (size_t)n < cap && strtod(out, NULL) == value) return;
    }
    snprintf(out, cap, "-");
}

static void setUtf16Receipt(const char *text) {
    size_t limit = sizeof(sim_receipt_utf16) / sizeof(sim_receipt_utf16[0]) - 2;
    size_t used = 0;
    const unsigned char *p = (const unsigned char *)text;
    while (*p != 0 && used < limit) {
        uint32_t cp;
        size_t extra;
        if (*p < 0x80) {
            cp = *p;
            extra = 0;
        } else if ((*p & 0xe0) == 0xc0 && p[1] != 0) {
            cp = ((uint32_t)(*p & 0x1f) << 6) | (p[1] & 0x3f);
            extra = 1;
        } else if ((*p & 0xf0) == 0xe0 && p[1] != 0 && p[2] != 0) {
            cp = ((uint32_t)(*p & 0x0f) << 12) | ((uint32_t)(p[1] & 0x3f) << 6) | (p[2] & 0x3f);
            extra = 2;
        } else if ((*p & 0xf8) == 0xf0 && p[1] != 0 && p[2] != 0 && p[3] != 0) {
            cp = ((uint32_t)(*p & 0x07) << 18) | ((uint32_t)(p[1] & 0x3f) << 12)
               | ((uint32_t)(p[2] & 0x3f) << 6) | (p[3] & 0x3f);
            extra = 3;
        } else {
            ++p;
            continue;
        }
        if (cp <= 0xffff) {
            sim_receipt_utf16[used++] = (hl_uchar)cp;
        } else if (used + 2 <= limit) {
            cp -= 0x10000;
            sim_receipt_utf16[used++] = (hl_uchar)(0xd800 + (cp >> 10));
            sim_receipt_utf16[used++] = (hl_uchar)(0xdc00 + (cp & 0x3ff));
        }
        p += 1 + extra;
    }
    sim_receipt_utf16[used] = 0;
    sim_receipt_str.t = c1_types + T_STRING;
    sim_receipt_str.bytes = sim_receipt_utf16;
    sim_receipt_str.length = (int32_t)used;
}

/* Simulates one tick of patched Boot.update (fn 6130) on the game main thread,
 * following DirectOverlayABI.h byte-for-byte. Only runs when overlay.patched. */
static void runSimulatedBootUpdate(void) {
    if (!overlay.loaded || !overlay.patched || bridge.frame_count == NULL) return;
    (*bridge.frame_count)++;
    if (sim_skip_consume_next) {
        sim_skip_consume_next = 0;
        return;
    }
    int32_t req_seq = *bridge.req_seq;
    if (req_seq <= *bridge.started_seq) return;

    const uint8_t *req_bytes = *bridge.req_bytes;
    int32_t req_len = *bridge.req_len;
    if (req_bytes == NULL || req_len < (int32_t)DC_REQUEST_HEADER_SIZE) {
        *bridge.started_seq = req_seq;
        *bridge.resp_text = NULL;
        *bridge.resp_status = DC_RESP_MALFORMED;
        *bridge.resp_seq = req_seq;
        return;
    }
    if (!sim_in_run) {
        *bridge.started_seq = req_seq;
        *bridge.resp_text = NULL;
        *bridge.resp_status = DC_RESP_WAITING;
        *bridge.resp_seq = req_seq;
        return;
    }

    /* Commit at-most-once execution BEFORE running any command (Hard Rule 2). */
    *bridge.started_seq = req_seq;
    ++sim_boot_executions;
    if (sim_abort_next) {
        sim_abort_next = 0;
        /* Simulate uncaught HL exception unwinding before responseSequence! */
        return;
    }

    int32_t header[5];
    memcpy(header, req_bytes, sizeof(header));
    int32_t seq = header[0], op = header[1], val = header[2], issued_run = header[3];
    if (sim_profile_id != sim_last_profile_id) {
        sim_last_profile_id = sim_profile_id;
        sim_profile_generation = req_seq;
    }

    const char *outcome = "blocked";
    if (op != 0 && issued_run == sim_run_id) {
        if (op == 1) { /* money via Hero.addMoney / removeMoney */
            sim_money = val;
        } else if (op == 12) { /* gameTimeS */
            sim_game_time = (double)val / 100.0;
        } else if (op == 13) { /* stopGameTime */
            sim_stop_game_time = val != 0 ? 1 : 0;
        } else if (op == 125) { /* invincible (R-toggle) */
            sim_invincible = val != 0 ? 1 : 0;
        } else if (op == 136) { /* infiniteGold (R-toggle) */
            sim_infinite_gold = val != 0 ? 1 : 0;
        } else if (op == 106) { /* REVEAL_MAP */
            sim_map_revealed = 1;
            outcome = "ok";
        }
    }

    if (sim_bad_receipt_next) {
        if (sim_bad_receipt_next == 2) *bridge.started_seq = req_seq - 1;
        sim_bad_receipt_next = 0;
        *bridge.resp_text = NULL;
        *bridge.resp_status = DC_RESP_READY;
        *bridge.resp_seq = req_seq;
        return;
    }

    char game_time_buf[48];
    formatDecimal(sim_game_time, game_time_buf, sizeof(game_time_buf));
    char receipt[2048];
    int used = snprintf(receipt, sizeof(receipt), "%d\037%d\037%d\037%d\037%d\037%d\037%d",
                        seq, sim_run_id, sim_money, sim_cells, sim_debt, sim_life, sim_max_life);
    for (int i = 5; i < 60; ++i) {
        char *end = receipt + used;
        size_t left = sizeof(receipt) - (size_t)used;
        if (i == 5) used += snprintf(end, left, "\0374");                      /* healings */
        else if (i >= 6 && i <= 8) used += snprintf(end, left, "\0371");       /* tiers */
        else if (i == 9) used += snprintf(end, left, "\037%d", sim_curse);
        else if (i == 10) used += snprintf(end, left, "\037-");                /* heroInfection */
        else if (i == 11) used += snprintf(end, left, "\037%s", game_time_buf);
        else if (i == 12) used += snprintf(end, left, "\037%s", sim_stop_game_time ? "true" : "false");
        else if (i == 14) used += snprintf(end, left, "\0371");                /* gameSpeed */
        else if (i == 17) used += snprintf(end, left, "\037%s", sim_invincible ? "true" : "false");
        else if (i == 24) used += snprintf(end, left, "\037%s", sim_infinite_gold ? "true" : "false");
        else if (i == 33) used += snprintf(end, left, "\037%d", sim_profile_generation);
        else used += snprintf(end, left, "\037false");
    }
    used += snprintf(receipt + used, sizeof(receipt) - (size_t)used,
                     "\037-\037-\037%s\037-\037%s\037%d\03710\03720\037%s\037-\037-\037-\037-\037-\037-\037-\037-\037false\037-\037-",
                     outcome, sim_level_id, sim_scene_id, sim_map_revealed ? "true" : "false");
    setUtf16Receipt(receipt);
    *bridge.resp_text = &sim_receipt_str;
    *bridge.resp_status = DC_RESP_READY;
    *bridge.resp_seq = req_seq;
}

/* -------------------- Platform shims -------------------- */

static int dcPlatformImage(const char *file_name, uintptr_t *base) {
    for (int index = 0; index < IMAGE_COUNT; ++index) {
        if (strcmp(images[index].name, file_name) != 0) continue;
        if (images[index].loaded) *base = imageBase(index);
        return images[index].loaded;
    }
    return 0;
}

static void *dcPlatformExport(uintptr_t image, const char *symbol) {
    if (hidden_export != NULL && strcmp(hidden_export, symbol) == 0) return NULL;
    if (image == imageBase(EXECUTABLE)) {
        if (strcmp(symbol, "hl_code_read") == 0) return (void *)fakeCodeRead;
        if (strcmp(symbol, "hl_module_alloc") == 0) return (void *)fakeModuleAlloc;
        if (strcmp(symbol, "hl_jit_alloc") == 0) return (void *)fakeJitAlloc;
        if (strcmp(symbol, "hl_jit_init") == 0) return (void *)fakeJitInit;
        if (strcmp(symbol, "hl_jit_function") == 0) return (void *)fakeJitFunction;
        if (strcmp(symbol, "hl_jit_code") == 0) return (void *)fakeJitCode;
        if (strcmp(symbol, "hl_jit_patch_method") == 0) return (void *)fakeJitPatchMethod;
        if (strcmp(symbol, "hl_jit_free") == 0) return (void *)fakeJitFree;
        if (strcmp(symbol, "hl_code_free") == 0) return (void *)fakeCodeFree;
    }
    if (image == imageBase(LIBHL)) {
        if (strcmp(symbol, "hl_type_size") == 0) return (void *)fakeTypeSize;
        if (strcmp(symbol, "hl_add_root") == 0) return (void *)fakeAddRoot;
        if (strcmp(symbol, "hl_flush_proto") == 0) return (void *)fakeFlushProto;
        if (strcmp(symbol, "hl_free") == 0) return (void *)fakeFree;
        if (strcmp(symbol, "hl_get_thread") == 0) return (void *)fakeGetThread;
        if (strcmp(symbol, "hl_throw") == 0) return (void *)fakeThrow;
    }
    if (image == imageBase(LIBSDL2) && strcmp(symbol, "SDL_GL_SwapWindow") == 0) return (void *)fakeSwapWindow;
    return NULL;
}

static int dcPlatformWriteSlot(uintptr_t slot, uintptr_t expected, uintptr_t value) {
    ++slot_writes;
    if (slot_write_fault == 1) return INSTALL_FAILURE;
    if (slot_write_fault == 2 && slot_writes == 2) return INSTALL_RESTART_REQUIRED;
    uintptr_t *pointer = (uintptr_t *)slot;
    if (*pointer != expected) return INSTALL_RESTART_REQUIRED;
    *pointer = value;
    return 0;
}

static void dcPlatformFlushICache(void *address, size_t size) {
    if (address == NULL || size != DC_PATCH_PROLOGUE_BYTES) {
        ++hl_errors;
        return;
    }
    ++icache_flushes;
}

static int dcPlatformAllocNearGlobals(uintptr_t anchor, size_t need, void **out_block,
                                      size_t *out_map_size, int32_t *out_delta) {
    if (near_mmap_fault) return 0;
    return dcDefaultAllocNearGlobals(anchor, need, out_block, out_map_size, out_delta);
}

/* -------------------- Fixture setup & controls -------------------- */

static const uint8_t uuids[IMAGE_COUNT][16] = {
    { MGT_SUPPORTED_GAME_UUID_BYTES }, { DC_LIBHL_UUID_BYTES }, { DC_SDL_HDLL_UUID_BYTES }, { DC_LIBSDL2_UUID_BYTES },
};

static void buildHashLink(void) {
    c1_types = calloc(DC_STOCK_NTYPES, sizeof(hl_type));
    c1_types[T_VOID].kind = HL_HVOID;
    c1_types[T_I32].kind = HL_HI32;
    c1_types[T_F64].kind = HL_HF64;
    c1_types[T_BOOL].kind = HL_HBOOL;
    c1_types[T_BYTES].kind = HL_HBYTES;
    c1_string_obj.name = string_class_name;
    c1_string_obj.nfields = 2;
    c1_string_rt.methods = c1_string_methods;
    c1_string_obj.rt = &c1_string_rt;
    c1_types[T_STRING].kind = HL_HOBJ;
    c1_types[T_STRING].obj = &c1_string_obj;

    c1_compare_obj.name = compare_class_name;
    c1_compare_obj.nfields = 0;
    c1_compare_obj.nproto = 1;
    c1_compare_obj.proto = &c1_compare_proto;
    c1_compare_obj.nbindings = 0;
    c1_compare_obj.m = &c1_ctx;
    c1_compare_obj.rt = &c1_compare_rt;
    c1_compare_proto.name = compare_proto_name;
    c1_compare_proto.findex = 1000;
    c1_compare_proto.pindex = 0;
    c1_compare_rt.t = c1_types + T_COMPARE_OBJ;
    c1_compare_rt.methods = c1_string_methods;
    c1_compare_rt.compareFun = compare_fun_pointer;
    c1_types[T_COMPARE_OBJ].kind = HL_HOBJ;
    c1_types[T_COMPARE_OBJ].obj = &c1_compare_obj;

    c1_unproto_obj.name = unproto_class_name;
    c1_unproto_obj.nfields = 0;
    c1_unproto_obj.nproto = 0;
    c1_unproto_obj.nbindings = 1;
    c1_unproto_obj.m = &c1_ctx;
    c1_unproto_obj.rt = &c1_unproto_rt;
    c1_unproto_rt.t = c1_types + T_UNPROTO_OBJ;
    c1_unproto_rt.methods = NULL;
    c1_types[T_UNPROTO_OBJ].kind = HL_HOBJ;
    c1_types[T_UNPROTO_OBJ].obj = &c1_unproto_obj;

    c1_types[T_HDYN].kind = HL_HDYN;
    c1_compare_fun_type.kind = HL_HFUN;
    c1_compare_fun_type.fun = &c1_compare_fun;
    c1_compare_fun.args = c1_compare_args;
    c1_compare_fun.ret = c1_types + T_I32;
    c1_compare_fun.nargs = 2;
    c1_compare_args[0] = c1_types + T_COMPARE_OBJ;
    c1_compare_args[1] = c1_types + T_HDYN;
    c1_ctx.functions_types = NULL;

    c1_fun_boot.ret = c1_types + T_VOID;
    c1_types[T_FUN_BOOT].kind = HL_HFUN;
    c1_types[T_FUN_BOOT].fun = &c1_fun_boot;
    c1_fun_hook.ret = c1_types + T_I32;
    c1_types[T_FUN_HOOK].kind = HL_HFUN;
    c1_types[T_FUN_HOOK].fun = &c1_fun_hook;

    c1_shop_params[0] = c1_types + T_STRING;
    c1_shop_params[1] = c1_types + T_I32;
    c1_shop_construct.nparams = 2;
    c1_shop_construct.params = c1_shop_params;
    c1_shop_enum.nconstructs = 1;
    c1_shop_enum.constructs = &c1_shop_construct;
    c1_types[T_ENUM_SHOP].kind = HL_HENUM;
    c1_types[T_ENUM_SHOP].tenum = &c1_shop_enum;

    c1_globals = calloc(DC_STOCK_NGLOBALS, sizeof(hl_type *));
    c1_globals_indexes = calloc(DC_STOCK_NGLOBALS, sizeof(int));
    for (int i = 0; i < DC_STOCK_NGLOBALS; ++i) {
        c1_globals[i] = c1_types + T_I32;
        c1_globals_indexes[i] = i * 4;
    }
    /* Anchor m1->globals_data in a real mmap region above 4 GiB so the real
     * +/-2 GiB near-address mmap probe exercises live virtual memory. */
    size_t gbytes = (size_t)DC_STOCK_NGLOBALS * 4u;
    size_t gmap = (gbytes + 4095u) & ~(size_t)4095u;
    c1_globals_data = mmap(NULL, gmap, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);

    int total_slots = DC_STOCK_NFUNCTIONS + DC_STOCK_NNATIVES;
    c1_natives = calloc(DC_STOCK_NNATIVES, sizeof(hl_native));
    c1_functions = calloc(DC_STOCK_NFUNCTIONS, sizeof(hl_function));
    c1_functions_ptrs = calloc((size_t)total_slots, sizeof(void *));
    c1_functions_indexes = calloc((size_t)total_slots, sizeof(int));
    c1_functions_types = calloc((size_t)total_slots, sizeof(hl_type *));
    c1_functions_types[1000] = &c1_compare_fun_type;
    c1_ctx.functions_types = c1_functions_types;

    for (int i = 0; i < DC_STOCK_NFUNCTIONS; ++i) {
        c1_functions[i].findex = i;
        c1_functions[i].type = c1_types + (i == DC_BOOT_UPDATE_FINDEX ? T_FUN_BOOT : T_FUN_HOOK);
        c1_functions_indexes[i] = i;
        c1_functions_ptrs[i] = (void *)(uintptr_t)(0x100000 + i * 16);
    }
    for (int i = 0; i < DC_STOCK_NNATIVES; ++i) {
        int fi = DC_STOCK_NFUNCTIONS + i;
        c1_natives[i].findex = fi;
        c1_natives[i].t = c1_types + T_FUN_HOOK;
        c1_functions_indexes[fi] = DC_STOCK_NFUNCTIONS + i;
        c1_functions_ptrs[fi] = (void *)(uintptr_t)(0x900000 + i * 16);
    }

    patched_findexes[0] = DC_BOOT_UPDATE_FINDEX;
    for (int k = 1; k < FAKE_PATCHED_FUNCTIONS; ++k) patched_findexes[k] = 1000 + k;
    for (int k = 0; k < FAKE_PATCHED_FUNCTIONS; ++k) {
        for (int b = 0; b < 16; ++b) stock_entries[k][b] = (uint8_t)(0x55 ^ k ^ (b * 3));
        c1_functions_ptrs[patched_findexes[k]] = stock_entries[k];
    }

    fake_c1 = (hl_code){
        .version = DC_STOCK_HL_VERSION, .nints = 5326, .nfloats = DC_STOCK_NFLOATS, .nstrings = 45101,
        .ntypes = DC_STOCK_NTYPES, .nglobals = DC_STOCK_NGLOBALS, .nnatives = DC_STOCK_NNATIVES,
        .nfunctions = DC_STOCK_NFUNCTIONS, .nconstants = DC_STOCK_NCONSTANTS, .entrypoint = 37937,
        .types = c1_types, .globals = c1_globals, .natives = c1_natives, .functions = c1_functions,
    };
    fake_m1 = (hl_module){
        .code = &fake_c1, .globals_indexes = c1_globals_indexes, .globals_data = c1_globals_data,
        .functions_ptrs = c1_functions_ptrs, .functions_indexes = c1_functions_indexes,
    };
    fake_modules[0] = &fake_m1;
    fake_cur_modules = fake_modules;
}

EXPORTED void fixtureSetup(void) {
    buildHashLink();
    const FakeSymbol executable_symbols[] = {
        { "_cur_modules", 0x20, 0 }, /* N_GSYM debug entry: never a definition */
        { "_main", DC_N_SECT | 0x01, 0x100 },
        { "_cur_modules", DC_N_SECT, VARIABLES_VM },
        { "_modules_count", DC_N_SECT, VARIABLES_VM + 8 },
        { "_call_jit_c2hl", DC_N_SECT, VARIABLES_VM + 16 },
        { "_call_jit_hl2c", DC_N_SECT, VARIABLES_VM + 24 },
    };
    buildImage(&images[EXECUTABLE], "deadcells", DC_MH_EXECUTE, uuids[EXECUTABLE], executable_symbols, 6,
               NULL, 0, NULL, 0);
    put64(images[EXECUTABLE].memory + VARIABLES_VM, (uint64_t)(uintptr_t)fake_cur_modules);
    put32(images[EXECUTABLE].memory + VARIABLES_VM + 8, 1);
    put64(images[EXECUTABLE].memory + VARIABLES_VM + 16, (uint64_t)(uintptr_t)orig_c2hl_sentinel);
    put64(images[EXECUTABLE].memory + VARIABLES_VM + 24, (uint64_t)(uintptr_t)orig_hl2c_sentinel);
    buildImage(&images[LIBHL], DC_LIBHL_NAME, DC_MH_DYLIB, uuids[LIBHL], NULL, 0, NULL, 0, NULL, 0);
    const FakeSymbol sdl_symbols[] = {
        { "_SDL_Delay", 0x01, 0 }, { "_SDL_GL_SwapWindow", 0x01, 0 }, { "_hl_win_swap_window", DC_N_SECT, 0x200 },
    };
    const uint32_t lazy[] = { 0, 1 };
    const uint32_t got[] = { DC_INDIRECT_SYMBOL_LOCAL, 1 };
    buildImage(&images[SDL_HDLL], DC_SDL_HDLL_NAME, DC_MH_BUNDLE, uuids[SDL_HDLL], sdl_symbols, 3, lazy, 2, got, 2);
    put64(images[SDL_HDLL].memory + DATA_VM, (uint64_t)(uintptr_t)fakeDelay);
    *swapSlot(0) = (uintptr_t)fakeSwapWindow;
    *swapSlot(1) = (uintptr_t)fakeSwapWindow;
    buildImage(&images[LIBSDL2], DC_LIBSDL2_NAME, DC_MH_DYLIB, uuids[LIBSDL2], NULL, 0, NULL, 0, NULL, 0);
}

static void renameSymbol(int image, const char *name) {
    uint8_t *table = images[image].memory + LINKEDIT_VM;
    size_t length = strlen(name) + 1;
    for (size_t offset = 0; offset + length <= IMAGE_SIZE - LINKEDIT_VM; ++offset)
        if (memcmp(table + offset, name, length) == 0) table[offset + length - 2] ^= 0x20;
}

EXPORTED void fixtureBreak(int what) {
    switch (what) {
    case 1: case 2: case 3: case 4: {
        int image = what - 1;
        uint8_t *uuid = images[image].memory + 32;
        for (uint32_t offset = 0;;) {
            uint32_t command[2];
            memcpy(command, uuid + offset, sizeof(command));
            if (command[0] == DC_LC_UUID) { uuid[offset + 8 + 15] ^= 0x01; break; }
            offset += command[1];
        }
        break;
    }
    case 5: fake_c1.ntypes -= 1; break;
    case 6: images[EXECUTABLE].memory[LINKEDIT_VM + 16 * 2 + 4] = 0x20; break; /* hide _cur_modules */
    case 7: images[LIBHL].loaded = 0; break;
    case 8: images[SDL_HDLL].loaded = 2; break;
    case 9: hidden_export = "hl_jit_code"; break;
    case 10: renameSymbol(SDL_HDLL, "_SDL_GL_SwapWindow"); break;
    case 11: put32(images[EXECUTABLE].memory + 12, DC_MH_DYLIB); break;
    case 12: put32(images[EXECUTABLE].memory + VARIABLES_VM + 8, 2); break; /* modules_count == 2 */
    case 13: hidden_export = "hl_flush_proto"; break;
    case 14: renameSymbol(EXECUTABLE, "_call_jit_c2hl"); break;
    case 15: renameSymbol(EXECUTABLE, "_call_jit_hl2c"); break;
    case 16: renameSymbol(EXECUTABLE, "_modules_count"); break;
    case 17: hidden_export = "hl_code_read"; break;
    case 18: hidden_export = "hl_jit_patch_method"; break;
    case 19: hidden_export = "hl_type_size"; break;
    case 20: near_mmap_fault = 1; break;
    case 21: overlay_break = 1; break; /* hl_code_read error */
    case 22: overlay_break = 2; break; /* ntypes parity mismatch */
    case 23: overlay_break = 3; break; /* enum 10506 construct arity mismatch */
    case 24: overlay_break = 4; break; /* stock global retyped */
    case 25: overlay_break = 5; break; /* bridge global ABI mismatch */
    case 26: overlay_break = 6; break; /* Boot.update signature mismatch */
    case 27: overlay_break = 7; break; /* missing Boot.update body */
    case 28: jit_function_fault = 1; break;
    case 29: jit_code_fault = 1; break;
    case 30: hidden_export = "hl_code_free"; break;
    case 31: hidden_export = "hl_free"; break;
    case 32: hidden_export = "hl_get_thread"; break;
    case 33: hidden_export = "hl_throw"; break;
    case 34: throw_on_jit_function = 1; break;
    default: break;
    }
}

EXPORTED void fixtureForeignSlot(void) { *swapSlot(0) = (uintptr_t)fakeOtherSwapWindow; }
EXPORTED void fixtureSlotWriteFault(int mode) { slot_write_fault = mode; }
EXPORTED void fixtureInRun(int in_run) { sim_in_run = in_run; }
EXPORTED void fixtureSetMoney(int value) { sim_money = value; }
EXPORTED int fixtureMoney(void) { return sim_money; }
EXPORTED void fixtureSetRun(int run) { sim_run_id = run; }
EXPORTED void fixtureSetGameTime(double value) { sim_game_time = value; }
EXPORTED double fixtureGameTime(void) { return sim_game_time; }
EXPORTED void fixtureSetStopGameTime(int stopped) { sim_stop_game_time = stopped; }
EXPORTED int fixtureStopGameTime(void) { return sim_stop_game_time; }
EXPORTED int fixtureInvincible(void) { return sim_invincible; }
EXPORTED int fixtureInfiniteGold(void) { return sim_infinite_gold; }
EXPORTED void fixtureSetMapRevealed(int revealed) { sim_map_revealed = revealed; }
EXPORTED void fixtureNewProfile(void) { ++sim_profile_id; }
EXPORTED void fixtureSetLevelId(const char *ascii) { snprintf(sim_level_id, sizeof(sim_level_id), "%s", ascii); }
EXPORTED void fixtureAbortNext(int abort_next) { sim_abort_next = abort_next; }
EXPORTED void fixtureBadReceiptNext(int bad) { sim_bad_receipt_next = bad; }
EXPORTED void fixtureSkipConsumeNext(int skip) { sim_skip_consume_next = skip; }

EXPORTED int fixtureHashLinkErrors(void) { return hl_errors; }
EXPORTED int fixtureRoots(void) { return roots_added; }
EXPORTED int fixtureTainted(void) { return process_tainted; }
EXPORTED int fixtureHookInstalled(void) { return hook_installed; }
EXPORTED int fixtureOverlayPatched(void) { return overlay.patched; }
EXPORTED int fixturePatchedCount(void) { return overlay.count; }
EXPORTED int fixtureIcacheFlushes(void) { return icache_flushes; }
EXPORTED int fixtureProtoFlushes(void) { return proto_flushes; }
EXPORTED int fixtureJitCompiled(void) { return jit_functions_compiled; }
EXPORTED int fixtureJitSawNullC2hl(void) { return jit_code_saw_null_c2hl; }
EXPORTED int fixtureJitFreeCalls(void) { return jit_free_calls; }
EXPORTED int fixtureCompareFunRestored(void) { return c1_compare_rt.compareFun == compare_fun_pointer; }
EXPORTED int fixtureCompareFunSubstituted(void) { return jit_compare_substituted; }
EXPORTED int fixtureTrampolinesRestored(void) {
    void *c2hl = *(void **)(images[EXECUTABLE].memory + VARIABLES_VM + 16);
    void *hl2c = *(void **)(images[EXECUTABLE].memory + VARIABLES_VM + 24);
    return c2hl == orig_c2hl_sentinel && hl2c == orig_hl2c_sentinel;
}
EXPORTED int fixtureGlobalsWithin2GiB(void) {
    if (!overlay.loaded || overlay.globals_block == NULL) return 0;
    int32_t delta = 0;
    return dcDeltaInRange((uintptr_t)overlay.globals_block, (uintptr_t)fake_m1.globals_data,
                          overlay.globals_map_size, &delta);
}
EXPORTED int fixtureAllProloguesStock(void) {
    for (int k = 0; k < FAKE_PATCHED_FUNCTIONS; ++k) {
        if (c1_functions_ptrs[patched_findexes[k]] != stock_entries[k]) return 0;
        for (int b = 0; b < 12; ++b) {
            if (stock_entries[k][b] != (uint8_t)(0x55 ^ k ^ (b * 3))) return 0;
        }
    }
    return 1;
}
EXPORTED int fixtureAllProloguesPatched(void) {
    for (int k = 0; k < FAKE_PATCHED_FUNCTIONS; ++k) {
        if (c1_functions_ptrs[patched_findexes[k]] == stock_entries[k]) return 0;
        if (stock_entries[k][0] != 0x48 || stock_entries[k][1] != 0xB8
            || stock_entries[k][10] != 0xFF || stock_entries[k][11] != 0x20)
            return 0;
    }
    return 1;
}
EXPORTED int fixtureBootExecutions(void) { return sim_boot_executions; }
EXPORTED int fixtureFrameCount(void) { return bridge.frame_count != NULL ? *bridge.frame_count : 0; }
EXPORTED int fixtureSwaps(void) { return swaps; }
EXPORTED int fixtureDelays(void) { return delays; }
EXPORTED int fixtureWindowPassed(void) { return last_window == (void *)0x5eed; }

EXPORTED int fixtureSlotState(void) {
    uintptr_t lazy = *swapSlot(0), got = *swapSlot(1);
    if (lazy == (uintptr_t)fakeSwapWindow && got == (uintptr_t)fakeSwapWindow) return 0;
    if (lazy == (uintptr_t)dcSwapWindowHook && got == (uintptr_t)dcSwapWindowHook) return 1;
    return 2;
}

/* One SwapWindow call (does NOT run Boot.update). */
EXPORTED void fixtureSwapOnly(int main_thread, int through_got) {
    fixture_main_thread = main_thread;
    DCSwapWindowFn call = (DCSwapWindowFn)*swapSlot(through_got);
    call((void *)0x5eed);
    fixture_main_thread = 1;
}

EXPORTED int fixtureInFlight(void) { return in_flight.active; }
/* Pretend the in-flight request was posted this much earlier. */
EXPORTED void fixtureAgeRequest(int milliseconds) {
    in_flight.posted_ns -= (uint64_t)milliseconds * UINT64_C(1000000);
}

/* One full game frame: SwapWindow (submits request) -> Boot.update (executes) ->
 * next SwapWindow (completes receipt). Keeps single-call ergonomics for tests. */
EXPORTED void fixtureFrame(int main_thread, int through_got) {
    fixtureSwapOnly(main_thread, through_got);
    if (main_thread) {
        runSimulatedBootUpdate();
        if (in_flight.active) fixtureSwapOnly(main_thread, through_got);
    }
}

EXPORTED void fixtureTickBootUpdate(void) {
    runSimulatedBootUpdate();
}

static int beginInstall(char *output, size_t capacity) {
    if (output != NULL && capacity != 0) output[0] = 0;
    if (!pthread_main_np() || in_pump || installing)
        return failure(output, capacity, INSTALL_FAILURE, "Mailbox installation requires an idle game main thread");
    return canRetireLease(output, capacity);
}

EXPORTED int fixtureBootstrap(char *output, size_t capacity) {
    static const uint8_t fake_overlay[] = { 'H', 'L', 'B', 0x04, 0x00, 0x00, 0x00, 0x00 };
    int result = beginInstall(output, capacity);
    return result != 0 ? result : dcInstall(imageBase(EXECUTABLE), fake_overlay, sizeof(fake_overlay), output, capacity);
}

EXPORTED int fixtureRevert(void) {
    return dcRevertOverlay(&runtime);
}

EXPORTED int fixtureReapply(char *output, size_t capacity) {
    return dcReapplyOverlay(&runtime, output, capacity);
}

EXPORTED int fixtureReconnect(MGTMailboxSlot *slot, uint64_t hi, uint64_t lo, char *output, size_t capacity) {
    int result = beginInstall(output, capacity);
    if (result != 0) return result;
    if (in_flight.active)
        return failure(output, capacity, INSTALL_RESTART_REQUIRED, "Dead Cells bridge has an unfinished command");
    result = dcCheckInstalled(output, capacity);
    if (result != 0) return result;
    if (!overlay.patched && !atomic_load_explicit(&receipt_pending, memory_order_acquire)) {
        result = dcReapplyOverlay(&runtime, output, capacity);
        if (result != 0) return result;
    }
    if (mgt_mailbox_validate(slot, hi, lo) != MGT_MAILBOX_OK || mgt_mailbox_state(slot) != MGT_MAILBOX_IDLE
        || mgt_mailbox_flags(slot) != 0 || atomic_load_explicit(&slot->highest_sequence, memory_order_acquire) != 0)
        return failure(output, capacity, INSTALL_FAILURE, "Mailbox identity is stale or already used");
    active_lease = (MailboxLease){ slot, hi, lo };
    return 0;
}

EXPORTED int fixtureRefusal(int which) {
    const int statuses[] = { DC_NOT_IN_RUN, DC_MALFORMED, DC_LAYOUT_MISMATCH, DC_EXECUTION_ABORTED,
                             DC_NOT_STARTED, DC_COMPLETED_UNREADABLE };
    return statuses[which];
}

EXPORTED int fixtureReceiptPending(void) {
    return atomic_load_explicit(&receipt_pending, memory_order_acquire) != 0;
}

EXPORTED int fixtureReceiptIsTerminal(uint32_t outcome, int32_t status,
                                      const unsigned char *bytes, size_t length) {
    return mgtMailboxReceiptIsTerminal(outcome, status, bytes, length);
}

/* Readiness probes use the production HashLink field resolver and cooldown.
 * Only pr.$Game / ME / hero objects and the monotonic timestamps are synthetic. */
EXPORTED void fixtureRunReadyState(int state) {
    static const hl_uchar class_name[] = { 'p', 'r', '.', '$', 'G', 'a', 'm', 'e', 0 };
    static const hl_uchar me_name[] = { 'M', 'E', 0 };
    static const hl_uchar hero_name[] = { 'h', 'e', 'r', 'o', 0 };
    static hl_type class_type, game_type;
    static hl_type_obj class_obj, game_obj;
    static hl_runtime_obj class_rt, game_rt;
    static hl_obj_field me_field, hero_field;
    static int field_offset[] = { sizeof(void *) };
    static struct { hl_type *type; void *value; } class_value, game_value;
    class_type = (hl_type){ .kind = HL_HOBJ, .obj = &class_obj };
    game_type = (hl_type){ .kind = HL_HOBJ, .obj = &game_obj };
    me_field = (hl_obj_field){ .name = me_name, .t = &game_type };
    hero_field = (hl_obj_field){ .name = hero_name, .t = &game_type };
    class_rt = (hl_runtime_obj){ .nfields = 1, .fields_indexes = field_offset };
    game_rt = (hl_runtime_obj){ .nfields = 1, .fields_indexes = field_offset };
    class_obj = (hl_type_obj){ .name = class_name, .nfields = 1, .fields = &me_field, .rt = &class_rt };
    game_obj = (hl_type_obj){ .nfields = 1, .fields = &hero_field, .rt = &game_rt };
    class_value.type = &class_type;
    class_value.value = state >= 2 ? &game_value : NULL;
    game_value.type = &game_type;
    game_value.value = state >= 3 ? &game_value : NULL;
    void *value = state >= 1 ? &class_value : NULL;
    c1_globals[0] = &class_type;
    memcpy(c1_globals_data, &value, sizeof(value));
    // The fixture adds metadata after bootstrap; the installed game already has it.
    run_ready_probe.game_cls_resolved = 0;
    run_ready_probe.game_cls_global = -1;
    run_ready_probe.me_offset = run_ready_probe.hero_offset = -1;
}

EXPORTED void fixtureRunReadyClockReset(void) { run_ready_probe.last_probe_ns = 0; }
EXPORTED void fixtureRunReadyPoll(uint64_t now) { dcPollRunReady(now); }
EXPORTED int fixtureRunReadyArmed(void) { return run_ready_probe.waiting_for_run; }

EXPORTED void fixtureSetWakeSocket(int fd) { active_wake_fd = fd; }
