/* The production Dead Cells consumer against stand-in Mach-O images and a C
 * model of the HashLink 1.10 object runtime. No game, debugger or listener:
 * the test drives verification, the import-pointer rebind, the frame pump
 * and the payload runtime directly. The fake libhl raises (records) an error
 * wherever real HashLink would throw, so a test can prove none was reached. */
#define _POSIX_C_SOURCE 200809L
#include <pthread.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>

static int fixture_main_thread = 1;
static int fixtureMainThread(void) { return fixture_main_thread; }
#define pthread_main_np fixtureMainThread
#define MGT_MAILBOX_RUNTIME_TEST 1
/* Stand-in identities for the fixture's SDL images. */
#define DC_SDL_HDLL_UUID_BYTES 0x5d, 0x11, 0xfa, 0xce, 0, 0, 0x40, 0, 0x80, 0, 0, 0, 0, 0, 0, 0x01
#define DC_LIBSDL2_UUID_BYTES 0x5d, 0x12, 0xfa, 0xce, 0, 0, 0x40, 0, 0x80, 0, 0, 0, 0, 0, 0, 0x02
#include "CommandMailbox.c"

#define EXPORTED __attribute__((visibility("default")))

/* -------------------- Stand-in images -------------------- */

enum { IMAGE_SIZE = 0x4000, DATA_VM = 0x1000, GOT_VM = 0x1100, VARIABLES_VM = 0x1800,
       LINKEDIT_VM = 0x3000, LINKEDIT_FILE = 0x2000 };

typedef struct { const char *name; uint8_t type; uint64_t value; } FakeSymbol;

typedef struct {
    const char *name;
    uint8_t *memory;
    int loaded; /* number of dyld entries with this file name */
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

/* __TEXT at 0, __DATA at 0x1000 (symbol pointers at 0x1000 and 0x1100,
 * variables at 0x1800), and __LINKEDIT mapped at 0x3000 from file 0x2000. */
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

    uint8_t *table = memory + LINKEDIT_VM; /* file offset LINKEDIT_FILE */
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

/* -------------------- Stand-in HashLink -------------------- */

static int hl_errors;
static int roots;
static void *root_address;
static int seti_ignored;
static int get_rt_calls;

static void hlError(const char *message) {
    ++hl_errors;
    fprintf(stderr, "fixture HashLink error: %s\n", message);
}

static int fakeHash(const char *name) {
    int h = 0;
    while (*name) {
        h = 223 * h + (unsigned)*name;
        ++name;
    }
    return h % 0x1FFFFF7B;
}

static hl_runtime_obj *fakeGetRT(hl_type *type) {
    ++get_rt_calls;
    if (type == NULL || type->kind != HL_HOBJ || type->obj == NULL || type->obj->rt == NULL) {
        hlError("hl_get_obj_rt on a non-class");
        return NULL;
    }
    return type->obj->rt;
}

/* HashLink's obj_resolve_field for an object value. */
static hl_field_lookup *fakeResolve(void *object, int hash) {
    hl_object *value = object;
    if (value == NULL || value->t == NULL || value->t->kind != HL_HOBJ) {
        hlError("Invalid field access");
        return NULL;
    }
    for (hl_runtime_obj *rt = value->t->obj->rt; rt != NULL; rt = rt->parent)
        for (int index = 0; index < rt->nlookup; ++index)
            if (rt->lookup[index].hashed_name == hash) return &rt->lookup[index];
    return NULL;
}

/* HI32 and HBOOL are read and written in place, as src/std/obj.c does; any
 * other kind would convert, which the consumer must never ask for. */
static int fakeGetI(void *object, int hash, hl_type *type) {
    (void)type;
    hl_field_lookup *field = fakeResolve(object, hash);
    if (field == NULL || field->field_index <= 0) {
        hlError("hl_dyn_geti without a data field");
        return 0;
    }
    if (field->t->kind == HL_HBOOL) return *(bool *)((char *)object + field->field_index);
    if (field->t->kind != HL_HI32) {
        hlError("hl_dyn_geti would cast");
        return 0;
    }
    return *(int *)((char *)object + field->field_index);
}

static void fakeSetI(void *object, int hash, hl_type *type, int value) {
    (void)type;
    hl_field_lookup *field = fakeResolve(object, hash);
    if (field == NULL || field->field_index <= 0) {
        hlError("hl_dyn_seti: object does not have field");
        return;
    }
    if (field->t->kind != HL_HI32 && field->t->kind != HL_HBOOL) {
        hlError("hl_dyn_seti would write a dynamic");
        return;
    }
    if (seti_ignored) return;
    if (field->t->kind == HL_HBOOL) *(bool *)((char *)object + field->field_index) = value != 0;
    else *(int *)((char *)object + field->field_index) = value;
}

static double fakeGetD(void *object, int hash) {
    hl_field_lookup *field = fakeResolve(object, hash);
    if (field == NULL || field->field_index <= 0) {
        hlError("hl_dyn_getd without a data field");
        return 0;
    }
    if (field->t->kind != HL_HF64) {
        hlError("hl_dyn_getd would cast");
        return 0;
    }
    double value;
    memcpy(&value, (char *)object + field->field_index, sizeof(value));
    return value;
}

static void fakeSetD(void *object, int hash, double value) {
    hl_field_lookup *field = fakeResolve(object, hash);
    if (field == NULL || field->field_index <= 0) {
        hlError("hl_dyn_setd: object does not have field");
        return;
    }
    if (field->t->kind != HL_HF64) {
        hlError("hl_dyn_setd would write a dynamic");
        return;
    }
    if (!seti_ignored) memcpy((char *)object + field->field_index, &value, sizeof(value));
}

static void *fakeGetP(void *object, int hash, hl_type *type) {
    hl_field_lookup *field = fakeResolve(object, hash);
    if (field == NULL || field->field_index <= 0) {
        hlError("hl_dyn_getp without a data field");
        return NULL;
    }
    if (type != field->t && !(type->kind == field->t->kind && type->kind == HL_HOBJ && type->obj == field->t->obj)) {
        hlError("hl_dyn_getp would cast");
        return NULL;
    }
    return *(void **)((char *)object + field->field_index);
}

static void fakeAddRoot(void *pointer) {
    ++roots;
    root_address = pointer;
}

enum {
    T_GAME_CLASS = 100, T_GAME, T_ENTITY, T_HERO, T_GAME_DATA, T_USER, T_PROFILE, T_LEVEL, T_MAP, T_STRING,
    T_I32, T_BYTES, T_F64, T_BOOL, T_OTHER_HERO, T_LAST
};

typedef struct { const char *name; int type; int offset; } FakeField;

static hl_module fake_module;
static hl_code fake_code;
static hl_module *fake_modules[1];
static hl_module **fake_cur_modules;
static hl_type *types;
static hl_type_obj classes[T_LAST];
static hl_runtime_obj rts[T_LAST];
static void *game_class_global;
static uint8_t *class_object, *game, *hero, *data, *user, *profile, *level, *map, *level_id;
static hl_uchar level_name[32];

static hl_uchar *utf16(const char *ascii) {
    size_t length = strlen(ascii);
    hl_uchar *name = calloc(length + 1, sizeof(hl_uchar));
    for (size_t index = 0; index < length; ++index) name[index] = (unsigned char)ascii[index];
    return name;
}

static int compareLookup(const void *left, const void *right) {
    int a = ((const hl_field_lookup *)left)->hashed_name, b = ((const hl_field_lookup *)right)->hashed_name;
    return (a > b) - (a < b);
}

static void defineClass(int index, const char *name, int super, const FakeField *fields, int count) {
    hl_type_obj *obj = &classes[index];
    obj->name = utf16(name);
    obj->super = super ? &types[super] : NULL;
    obj->rt = &rts[index];
    rts[index].t = &types[index];
    rts[index].parent = super ? &rts[super] : NULL;
    rts[index].nlookup = count;
    rts[index].lookup = calloc((size_t)count + 1, sizeof(hl_field_lookup));
    for (int field = 0; field < count; ++field)
        rts[index].lookup[field] = (hl_field_lookup){
            &types[fields[field].type], fakeHash(fields[field].name), fields[field].offset };
    qsort(rts[index].lookup, (size_t)count, sizeof(hl_field_lookup), compareLookup);
    types[index].kind = HL_HOBJ;
    types[index].obj = obj;
}

static uint8_t *instance(int type) {
    uint8_t *object = calloc(1, 64);
    ((hl_object *)object)->t = &types[type];
    return object;
}

static void setPointer(uint8_t *object, int offset, void *value) { memcpy(object + offset, &value, sizeof(value)); }
static void setInt(uint8_t *object, int offset, int value) { memcpy(object + offset, &value, sizeof(value)); }
static int getInt(const uint8_t *object, int offset) {
    int value;
    memcpy(&value, object + offset, sizeof(value));
    return value;
}

static void setDouble(uint8_t *object, int offset, double value) { memcpy(object + offset, &value, sizeof(value)); }
static double getDouble(const uint8_t *object, int offset) {
    double value;
    memcpy(&value, object + offset, sizeof(value));
    return value;
}

enum { MONEY_OFFSET = 8, RUN_OFFSET = 12, DEBT_OFFSET = 16, GAME_TIME_OFFSET = 24, STOP_GAME_TIME_OFFSET = 32,
       LIFE_OFFSET = 8, MAX_LIFE_OFFSET = 12, CELLS_OFFSET = 16, CURSE_OFFSET = 32, MAP_REVEALED_OFFSET = 36 };

static void buildHashLink(void) {
    types = calloc(DC_HL_CODE_TYPES, sizeof(hl_type));
    types[T_I32].kind = HL_HI32;
    types[T_BYTES].kind = HL_HBYTES;
    types[T_F64].kind = HL_HF64;
    types[T_BOOL].kind = HL_HBOOL;
    static const FakeField game_class_fields[] = { { "ME", T_GAME, 8 } };
    static const FakeField game_fields[] = { { "hero", T_HERO, 8 }, { "data", T_GAME_DATA, 16 }, { "user", T_USER, 24 } };
    static const FakeField entity_fields[] = { { "life", T_I32, LIFE_OFFSET }, { "maxLife", T_I32, MAX_LIFE_OFFSET },
                                               { "toString", T_I32, -1 } };
    static const FakeField hero_fields[] = { { "cells", T_I32, CELLS_OFFSET }, { "_level", T_LEVEL, 24 },
                                             { "curseCounter", T_I32, CURSE_OFFSET },
                                             { "assistMapRevealed", T_BOOL, MAP_REVEALED_OFFSET } };
    static const FakeField data_fields[] = { { "money", T_I32, MONEY_OFFSET }, { "curRunId", T_I32, RUN_OFFSET },
                                             { "debt", T_I32, DEBT_OFFSET }, { "gameTimeS", T_F64, GAME_TIME_OFFSET },
                                             { "stopGameTime", T_BOOL, STOP_GAME_TIME_OFFSET } };
    static const FakeField user_fields[] = { { "itemMeta", T_PROFILE, 8 } };
    static const FakeField level_fields[] = { { "uniqId", T_I32, 8 }, { "map", T_MAP, 16 } };
    static const FakeField map_fields[] = { { "id", T_STRING, 8 } };
    static const FakeField string_fields[] = { { "bytes", T_BYTES, 8 }, { "length", T_I32, 16 } };
    defineClass(T_GAME_CLASS, "$pr.Game", 0, game_class_fields, 1);
    defineClass(T_GAME, "pr.Game", 0, game_fields, 3);
    defineClass(T_ENTITY, "Entity", 0, entity_fields, 3);
    defineClass(T_HERO, "en.Hero", T_ENTITY, hero_fields, 4);
    defineClass(T_OTHER_HERO, "en.Mob", T_ENTITY, hero_fields, 4);
    defineClass(T_GAME_DATA, "tool.GameData", 0, data_fields, 5);
    defineClass(T_USER, "User", 0, user_fields, 1);
    defineClass(T_PROFILE, "tool.ItemMetaManager", 0, NULL, 0);
    defineClass(T_LEVEL, "en.Level", 0, level_fields, 2);
    defineClass(T_MAP, "dat.Level", 0, map_fields, 1);
    defineClass(T_STRING, "String", 0, string_fields, 2);
    classes[T_GAME].global_value = &game_class_global;

    class_object = instance(T_GAME_CLASS);
    game = instance(T_GAME);
    hero = instance(T_HERO);
    data = instance(T_GAME_DATA);
    user = instance(T_USER);
    profile = instance(T_PROFILE);
    level = instance(T_LEVEL);
    map = instance(T_MAP);
    level_id = instance(T_STRING);
    game_class_global = class_object;
    setPointer(class_object, 8, game);
    setPointer(game, 8, hero);
    setPointer(game, 16, data);
    setPointer(game, 24, user);
    setPointer(user, 8, profile);
    setPointer(hero, 24, level);
    setPointer(level, 16, map);
    setPointer(map, 8, level_id);
    for (size_t index = 0; index < strlen("PrisonStart"); ++index) level_name[index] = (hl_uchar)"PrisonStart"[index];
    setPointer(level_id, 8, level_name);
    setInt(level_id, 16, (int)strlen("PrisonStart"));
    setInt(data, MONEY_OFFSET, 606);
    setInt(data, RUN_OFFSET, 12);
    setInt(hero, LIFE_OFFSET, 90);
    setInt(hero, MAX_LIFE_OFFSET, 100);
    setInt(hero, CELLS_OFFSET, 1);
    setInt(hero, CURSE_OFFSET, 3);
    setInt(data, DEBT_OFFSET, 40);
    setDouble(data, GAME_TIME_OFFSET, 321.25);
    setInt(level, 8, 35);

    fake_code = (hl_code){ .version = DC_HL_CODE_VERSION, .ntypes = DC_HL_CODE_TYPES,
                           .nglobals = DC_HL_CODE_GLOBALS, .nnatives = DC_HL_CODE_NATIVES,
                           .nfunctions = DC_HL_CODE_FUNCTIONS, .types = types };
    fake_module.code = &fake_code;
    fake_modules[0] = &fake_module;
    fake_cur_modules = fake_modules;
}

/* -------------------- Platform shims -------------------- */

static const char *hidden_export;
static int slot_write_fault;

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
    if (image == imageBase(LIBHL)) {
        if (strcmp(symbol, "hl_hash_utf8") == 0) return (void *)fakeHash;
        if (strcmp(symbol, "hl_get_obj_rt") == 0) return (void *)fakeGetRT;
        if (strcmp(symbol, "hl_dyn_geti") == 0) return (void *)fakeGetI;
        if (strcmp(symbol, "hl_dyn_seti") == 0) return (void *)fakeSetI;
        if (strcmp(symbol, "hl_dyn_getp") == 0) return (void *)fakeGetP;
        if (strcmp(symbol, "hl_dyn_getd") == 0) return (void *)fakeGetD;
        if (strcmp(symbol, "hl_dyn_setd") == 0) return (void *)fakeSetD;
        if (strcmp(symbol, "hl_add_root") == 0) return (void *)fakeAddRoot;
    }
    if (image == imageBase(LIBSDL2) && strcmp(symbol, "SDL_GL_SwapWindow") == 0) return (void *)fakeSwapWindow;
    return NULL;
}

/* Fault 1: the page cannot be made writable (nothing written).
 * Fault 2: the second slot's write leaves its state uncertain. */
static int slot_writes;
static int dcPlatformWriteSlot(uintptr_t slot, uintptr_t expected, uintptr_t value) {
    ++slot_writes;
    if (slot_write_fault == 1) return INSTALL_FAILURE;
    if (slot_write_fault == 2 && slot_writes == 2) return INSTALL_RESTART_REQUIRED;
    uintptr_t *pointer = (uintptr_t *)slot;
    if (*pointer != expected) return INSTALL_RESTART_REQUIRED;
    *pointer = value;
    return 0;
}

/* -------------------- Fixture controls -------------------- */

static const uint8_t uuids[IMAGE_COUNT][16] = {
    { MGT_SUPPORTED_GAME_UUID_BYTES }, { DC_LIBHL_UUID_BYTES }, { DC_SDL_HDLL_UUID_BYTES }, { DC_LIBSDL2_UUID_BYTES },
};

EXPORTED void fixtureSetup(void) {
    buildHashLink();
    const FakeSymbol executable_symbols[] = {
        { "_cur_modules", 0x20, 0 },             /* N_GSYM debug entry: never a definition */
        { "_main", DC_N_SECT | 0x01, 0x100 },
        { "_cur_modules", DC_N_SECT, VARIABLES_VM },
        { "_modules_count", DC_N_SECT, VARIABLES_VM + 8 },
    };
    buildImage(&images[EXECUTABLE], "deadcells", DC_MH_EXECUTE, uuids[EXECUTABLE], executable_symbols, 4,
               NULL, 0, NULL, 0);
    put64(images[EXECUTABLE].memory + VARIABLES_VM, (uint64_t)(uintptr_t)fake_cur_modules);
    put32(images[EXECUTABLE].memory + VARIABLES_VM + 8, 1);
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

/* Break one fact the consumer must prove before it changes anything. */
EXPORTED void fixtureBreak(int what) {
    switch (what) {
    case 1: case 2: case 3: case 4: {
        int image = what - 1;
        uint8_t *uuid = images[image].memory + 32;
        /* The LC_UUID command is last; find it and flip one byte. */
        for (uint32_t offset = 0;; ) {
            uint32_t command[2];
            memcpy(command, uuid + offset, sizeof(command));
            if (command[0] == DC_LC_UUID) { uuid[offset + 8 + 15] ^= 0x01; break; }
            offset += command[1];
        }
        break;
    }
    case 5: fake_code.ntypes -= 1; break;                       /* another hlboot.dat */
    case 6: images[EXECUTABLE].memory[LINKEDIT_VM + 16 * 2 + 4] = 0x20; break; /* only a debug entry remains */
    case 7: images[LIBHL].loaded = 0; break;
    case 8: images[SDL_HDLL].loaded = 2; break;
    case 9: hidden_export = "hl_dyn_seti"; break;
    case 10: renameSymbol(SDL_HDLL, "_SDL_GL_SwapWindow"); break; /* no such import */
    case 11: put32(images[EXECUTABLE].memory + 12, DC_MH_DYLIB); break; /* not an executable */
    case 12: put32(images[EXECUTABLE].memory + VARIABLES_VM + 8, 2); break; /* two modules */
    case 13: hidden_export = "hl_dyn_setd"; break;
    default: break;
    }
}

EXPORTED void fixtureForeignSlot(void) { *swapSlot(0) = (uintptr_t)fakeOtherSwapWindow; }
EXPORTED void fixtureSlotWriteFault(int mode) { slot_write_fault = mode; }
EXPORTED void fixtureIgnoreWrites(int ignored) { seti_ignored = ignored; }

/* Field types that no longer match the verified build. */
static void retype(int owner, const char *name, int type) {
    for (int index = 0; index < rts[owner].nlookup; ++index)
        if (rts[owner].lookup[index].hashed_name == fakeHash(name)) rts[owner].lookup[index].t = &types[type];
}

EXPORTED void fixtureChangeLayout(int what) {
    if (what == 1) retype(T_GAME_DATA, "money", T_F64);
    if (what == 2) retype(T_GAME, "hero", T_OTHER_HERO);
    if (what == 3) retype(T_GAME_DATA, "gameTimeS", T_I32);
    if (what == 4) retype(T_GAME_DATA, "stopGameTime", T_I32);
    if (what == 5) retype(T_GAME_DATA, "debt", T_F64);
    if (what == 6) retype(T_HERO, "curseCounter", T_BOOL);
    if (what == 7) retype(T_HERO, "assistMapRevealed", T_I32);
}

/* A prepared world with no run, or with one. */
EXPORTED void fixtureInRun(int in_run) { setPointer(class_object, 8, in_run ? game : NULL); }
EXPORTED void fixtureSetMoney(int value) { setInt(data, MONEY_OFFSET, value); }
EXPORTED int fixtureMoney(void) { return getInt(data, MONEY_OFFSET); }
EXPORTED void fixtureSetRun(int run) { setInt(data, RUN_OFFSET, run); }
EXPORTED void fixtureSetGameTime(double value) { setDouble(data, GAME_TIME_OFFSET, value); }
EXPORTED double fixtureGameTime(void) { return getDouble(data, GAME_TIME_OFFSET); }
EXPORTED void fixtureSetStopGameTime(int stopped) { data[STOP_GAME_TIME_OFFSET] = (uint8_t)stopped; }
EXPORTED int fixtureStopGameTime(void) { return data[STOP_GAME_TIME_OFFSET]; }
EXPORTED void fixtureSetMapRevealed(int revealed) { hero[MAP_REVEALED_OFFSET] = (uint8_t)revealed; }
/* What the game's own code keeps: these are only ever written by game methods. */
EXPORTED int fixtureCells(void) { return getInt(hero, CELLS_OFFSET); }
EXPORTED int fixtureCurse(void) { return getInt(hero, CURSE_OFFSET); }
EXPORTED int fixtureDebt(void) { return getInt(data, DEBT_OFFSET); }
EXPORTED void fixtureNewProfile(void) {
    profile = instance(T_PROFILE);
    setPointer(user, 8, profile);
}
EXPORTED void fixtureSetLevelId(const char *ascii) {
    size_t length = strlen(ascii);
    if (length >= sizeof(level_name) / sizeof(level_name[0])) length = sizeof(level_name) / sizeof(level_name[0]) - 1;
    for (size_t index = 0; index < length; ++index) level_name[index] = (unsigned char)ascii[index];
    level_name[length] = 0;
    setInt(level_id, 16, (int)length);
}
EXPORTED int fixtureHashLinkErrors(void) { return hl_errors; }
EXPORTED int fixtureRoots(void) { return roots; }
EXPORTED int fixtureRootIsProfileHolder(void) { return root_address == &last_profile; }
EXPORTED int fixtureTainted(void) { return process_tainted; }
EXPORTED int fixtureHookInstalled(void) { return hook_installed; }
EXPORTED int fixtureSwaps(void) { return swaps; }
EXPORTED int fixtureOtherSwaps(void) { return other_swaps; }
EXPORTED int fixtureDelays(void) { return delays; }

/* 0: both import pointers hold libSDL2's function; 1: both hold the hook. */
EXPORTED int fixtureSlotState(void) {
    uintptr_t lazy = *swapSlot(0), got = *swapSlot(1);
    if (lazy == (uintptr_t)fakeSwapWindow && got == (uintptr_t)fakeSwapWindow) return 0;
    if (lazy == (uintptr_t)dcSwapWindowHook && got == (uintptr_t)dcSwapWindowHook) return 1;
    return 2;
}

/* sdl.hdll calls SDL_GL_SwapWindow through its import pointer, on the main
 * thread or (for the guard) on another one. */
EXPORTED void fixtureFrame(int main_thread, int through_got) {
    fixture_main_thread = main_thread;
    DCSwapWindowFn call = (DCSwapWindowFn)*swapSlot(through_got);
    call((void *)0x5eed);
    fixture_main_thread = 1;
}
EXPORTED int fixtureWindowPassed(void) { return last_window == (void *)0x5eed; }

static int beginInstall(char *output, size_t capacity) {
    if (output != NULL && capacity != 0) output[0] = 0;
    if (!pthread_main_np() || in_pump || installing)
        return failure(output, capacity, INSTALL_FAILURE, "Mailbox installation requires an idle game main thread");
    return canRetireLease(output, capacity);
}

/* What MGTCommandMailboxBootstrap does before it starts the listener. */
EXPORTED int fixtureBootstrap(char *output, size_t capacity) {
    int result = beginInstall(output, capacity);
    return result != 0 ? result : dcInstall(imageBase(EXECUTABLE), output, capacity);
}

/* What a rendezvous INSTALL_SLOT does with the producer's new slot. */
EXPORTED int fixtureReconnect(MGTMailboxSlot *slot, uint64_t hi, uint64_t lo, char *output, size_t capacity) {
    int result = beginInstall(output, capacity);
    if (result != 0) return result;
    result = dcCheckInstalled(output, capacity);
    if (result != 0) return result;
    if (mgt_mailbox_validate(slot, hi, lo) != MGT_MAILBOX_OK || mgt_mailbox_state(slot) != MGT_MAILBOX_IDLE
        || mgt_mailbox_flags(slot) != 0 || atomic_load_explicit(&slot->highest_sequence, memory_order_acquire) != 0)
        return failure(output, capacity, INSTALL_FAILURE, "Mailbox identity is stale or already used");
    active_lease = (MailboxLease){ slot, hi, lo };
    return 0;
}

/* The C copies of fields.py facts, for the test to compare. */
EXPORTED void fixtureLayout(int *output) {
    const int values[] = {
        DC_REQUEST_HEADER_SIZE, DC_FIELD_COUNT, DC_FIELD_MONEY, DC_FIELD_CELLS, DC_FIELD_LIFE, DC_FIELD_MAX_LIFE,
        DC_FIELD_PROFILE_GENERATION, DC_TRAILING_TOKENS, DC_OPERATION_STATUS, DC_OPERATION_MONEY,
        DC_MONEY_MINIMUM, DC_MONEY_MAXIMUM,
        DC_FIELD_DEBT, DC_FIELD_CURSE_COUNTER, DC_FIELD_GAME_TIME, DC_FIELD_STOP_GAME_TIME,
        DC_TRAILING_OUTCOME, DC_TRAILING_LEVEL, DC_TRAILING_SCENE, DC_TRAILING_MAP_REVEALED,
        DC_OPERATION_GAME_TIME, DC_GAME_TIME_MINIMUM, DC_GAME_TIME_MAXIMUM, DC_OPERATION_STOP_GAME_TIME,
        DC_DECIMAL_SCALE,
    };
    memcpy(output, values, sizeof(values));
}

EXPORTED int fixtureRefusal(int which) {
    const int statuses[] = { DC_NOT_IN_RUN, DC_UNSUPPORTED, DC_MALFORMED, DC_INVALID_VALUE, DC_LAYOUT_MISMATCH,
                             DC_WRITE_UNCONFIRMED };
    return statuses[which];
}
