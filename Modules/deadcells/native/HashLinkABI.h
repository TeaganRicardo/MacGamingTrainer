/* The part of the HashLink 1.10 ABI (src/hl.h and src/hlmodule.h at upstream
 * bcbaaddc7433341b1e4813e2c6b8d913db2a02b1) that the Dead Cells consumer
 * reads and uses for in-process JIT hot patching (#1719 / #1722). Only LP64
 * layouts are declared; every struct size and offset below is verified against
 * the shipped Dead Cells binary (Steam build 23762174). */
#ifndef MGT_DEADCELLS_HASHLINK_ABI_H
#define MGT_DEADCELLS_HASHLINK_ABI_H
#include <setjmp.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef uint16_t hl_uchar;

typedef enum {
    HL_HVOID = 0, HL_HUI8 = 1, HL_HUI16 = 2, HL_HI32 = 3, HL_HI64 = 4, HL_HF32 = 5, HL_HF64 = 6,
    HL_HBOOL = 7, HL_HBYTES = 8, HL_HDYN = 9, HL_HFUN = 10, HL_HOBJ = 11, HL_HARRAY = 12,
    HL_HTYPE = 13, HL_HREF = 14, HL_HVIRTUAL = 15, HL_HDYNOBJ = 16, HL_HABSTRACT = 17,
    HL_HENUM = 18, HL_HNULL = 19, HL_HMETHOD = 20, HL_HSTRUCT = 21
} hl_type_kind;

typedef struct hl_type hl_type;
typedef struct hl_runtime_obj hl_runtime_obj;
typedef struct hl_function hl_function;
typedef struct jit_ctx jit_ctx;

typedef struct {
    void *cur;
} hl_alloc;

typedef struct {
    hl_alloc alloc;
    void **functions_ptrs;
    hl_type **functions_types;
} hl_module_context;

typedef struct {
    hl_type *t;
    int hashed_name;
    int field_index; /* A byte offset for data fields; zero or negative for methods. */
} hl_field_lookup;

typedef struct {
    hl_type **args;
    hl_type *ret;
    int nargs;
    hl_type *parent;
    struct {
        hl_type_kind kind;
        void *p;
    } closure_type;
    struct {
        hl_type **args;
        hl_type *ret;
        int nargs;
        hl_type *parent;
    } closure;
} hl_type_fun;

typedef struct {
    const hl_uchar *name;
    int findex;
    int pindex;
    int hashed_name;
} hl_obj_proto;

typedef struct {
    const hl_uchar *name;
    hl_type *t;
    int hashed_name;
} hl_obj_field;

typedef struct {
    int nfields;
    int nproto;
    int nbindings;
    const hl_uchar *name;
    hl_type *super;
    hl_obj_field *fields;
    hl_obj_proto *proto;
    int *bindings;
    void **global_value;
    hl_module_context *m;
    hl_runtime_obj *rt;
} hl_type_obj;

typedef struct {
    const hl_uchar *name;
    int nparams;
    hl_type **params;
    int size;
    bool hasptr;
    int *offsets;
} hl_enum_construct;

typedef struct {
    const hl_uchar *name;
    int nconstructs;
    hl_enum_construct *constructs;
    void **global_value;
} hl_type_enum;

struct hl_type {
    hl_type_kind kind;
    union {
        const hl_uchar *abs_name;
        hl_type_fun *fun;
        hl_type_obj *obj;
        hl_type_enum *tenum;
        void *virt;
        hl_type *tparam;
    };
    void **vobj_proto;
    unsigned int *mark_bits;
};

struct hl_runtime_obj {
    hl_type *t;
    int nfields;
    int nproto;
    int size;
    int nmethods;
    int nbindings;
    bool hasPtr;
    void **methods;
    int *fields_indexes;
    void *bindings;
    hl_runtime_obj *parent;
    void *toStringFun;
    void *compareFun;
    void *castFun;
    void *getFieldFun;
    int nlookup;
    hl_field_lookup *lookup;
};

/* Every HashLink object value starts with its runtime type. */
typedef struct {
    hl_type *t;
} hl_object;

typedef struct {
    const char *lib;
    const char *name;
    hl_type *t;
    int findex;
} hl_native;

typedef struct {
    int op;
    int p1;
    int p2;
    int p3;
    int *extra;
} hl_opcode;

struct hl_function {
    int findex;
    int nregs;
    int nops;
    int ref;
    hl_type *type;
    hl_type **regs;
    hl_opcode *ops;
    int *debug;
    hl_type_obj *obj;
    union {
        const hl_uchar *name;
        hl_function *ref;
    } field;
};

typedef struct {
    int global;
    int nfields;
    int *fields;
} hl_constant;

typedef struct {
    int version;
    int nints;
    int nfloats;
    int nstrings;
    int nbytes;
    int ntypes;
    int nglobals;
    int nnatives;
    int nfunctions;
    int nconstants;
    int entrypoint;
    int ndebugfiles;
    bool hasdebug;
    int *ints;
    double *floats;
    char **strings;
    int *strings_lens;
    char *bytes;
    int *bytes_pos;
    char **debugfiles;
    int *debugfiles_lens;
    hl_uchar **ustrings;
    hl_type *types;
    hl_type **globals;
    hl_native *natives;
    hl_function *functions;
    hl_constant *constants;
    hl_alloc alloc;
    hl_alloc falloc;
} hl_code;

typedef struct {
    void *offsets;
    int start;
    bool large;
} hl_debug_infos;

typedef struct {
    hl_code *code;
    int codesize;
    int *globals_indexes;
    unsigned char *globals_data;
    void **functions_ptrs;
    int *functions_indexes;
    int *functions_signs;
    int *functions_hashes;
    void *jit_code;
    hl_debug_infos *jit_debug;
    jit_ctx *jit_ctx;
    hl_module_context ctx;
} hl_module;

static inline int hl_type_is_ptr(const hl_type *t) {
    return t != NULL && t->kind >= HL_HBYTES;
}

/* Launcher exports (deadcells LC_DYLD_EXPORTS_TRIE). */
typedef hl_code *(*HLCodeRead)(const unsigned char *data, int size, char **error_msg);
typedef hl_module *(*HLModuleAlloc)(hl_code *code);
typedef jit_ctx *(*HLJitAlloc)(void);
typedef void (*HLJitInit)(jit_ctx *ctx, hl_module *m);
typedef int (*HLJitFunction)(jit_ctx *ctx, hl_module *m, hl_function *f);
typedef void *(*HLJitCode)(jit_ctx *ctx, hl_module *m, int *codesize, hl_debug_infos **debug, hl_module *previous);
typedef void (*HLJitPatchMethod)(void *old_fun, void **new_fun_table);
typedef void (*HLJitFree)(jit_ctx *ctx, unsigned char can_reset);

/* libhl.dylib exports. */
typedef int (*HLTypeSize)(hl_type *t);
typedef void (*HLAddRoot)(void *pointer);
typedef void (*HLFlushProto)(hl_type *ot);
typedef void (*HLFree)(hl_alloc *a);

/* Launcher/libhl teardown exports (only used on failed overlay installs). */
typedef void (*HLCodeFree)(hl_code *c);

/* Minimal LP64 prefix of HashLink's hl_thread_info / hl_trap_ctx (hl.h) so a
 * failed hl_jit_function that throws can restore temporary live mutations. */
typedef struct DCHLTrapCtx DCHLTrapCtx;
struct DCHLTrapCtx {
    jmp_buf buf;
    DCHLTrapCtx *prev;
    void *tcheck;
};
typedef struct {
    int thread_id;
    volatile int gc_blocking;
    void *stack_top;
    void *stack_cur;
    DCHLTrapCtx *trap_current;
    DCHLTrapCtx *trap_uncaught;
    void *exc_handler;
    void *exc_value;
} DCHLThreadInfo;
typedef DCHLThreadInfo *(*HLGetThread)(void);
typedef void (*HLThrow)(void *exception);

#if UINTPTR_MAX == UINT64_MAX
_Static_assert(offsetof(DCHLThreadInfo, trap_current) == 24, "HashLink hl_thread_info.trap_current offset");
_Static_assert(offsetof(DCHLThreadInfo, exc_value) == 48, "HashLink hl_thread_info.exc_value offset");
_Static_assert(sizeof(hl_type) == 0x20, "HashLink hl_type layout");
_Static_assert(offsetof(hl_type, obj) == 0x08, "HashLink hl_type.obj offset");
_Static_assert(sizeof(hl_field_lookup) == 0x10, "HashLink hl_field_lookup layout");
_Static_assert(sizeof(hl_obj_proto) == 0x18, "HashLink hl_obj_proto layout");
_Static_assert(sizeof(hl_obj_field) == 0x18, "HashLink hl_obj_field layout");
_Static_assert(offsetof(hl_obj_proto, findex) == 0x08, "HashLink hl_obj_proto.findex offset");
_Static_assert(sizeof(hl_type_obj) == 0x50, "HashLink hl_type_obj layout");
_Static_assert(offsetof(hl_type_obj, name) == 0x10, "HashLink hl_type_obj.name offset");
_Static_assert(offsetof(hl_type_obj, super) == 0x18, "HashLink hl_type_obj.super offset");
_Static_assert(offsetof(hl_type_obj, global_value) == 0x38, "HashLink hl_type_obj.global_value offset");
_Static_assert(offsetof(hl_type_obj, m) == 0x40, "HashLink hl_type_obj.m offset");
_Static_assert(offsetof(hl_type_obj, rt) == 0x48, "HashLink hl_type_obj.rt offset");
_Static_assert(sizeof(hl_runtime_obj) == 0x70, "HashLink hl_runtime_obj layout");
_Static_assert(offsetof(hl_runtime_obj, parent) == 0x38, "HashLink hl_runtime_obj.parent offset");
_Static_assert(offsetof(hl_runtime_obj, nlookup) == 0x60, "HashLink hl_runtime_obj.nlookup offset");
_Static_assert(offsetof(hl_runtime_obj, lookup) == 0x68, "HashLink hl_runtime_obj.lookup offset");
_Static_assert(sizeof(hl_native) == 0x20, "HashLink hl_native layout");
_Static_assert(offsetof(hl_native, t) == 0x10, "HashLink hl_native.t offset");
_Static_assert(offsetof(hl_native, findex) == 0x18, "HashLink hl_native.findex offset");
_Static_assert(sizeof(hl_function) == 0x40, "HashLink hl_function layout");
_Static_assert(offsetof(hl_function, findex) == 0x00, "HashLink hl_function.findex offset");
_Static_assert(offsetof(hl_function, nops) == 0x08, "HashLink hl_function.nops offset");
_Static_assert(offsetof(hl_function, type) == 0x10, "HashLink hl_function.type offset");
_Static_assert(offsetof(hl_function, obj) == 0x30, "HashLink hl_function.obj offset");
_Static_assert(offsetof(hl_function, field) == 0x38, "HashLink hl_function.field offset");
_Static_assert(sizeof(hl_code) == 0xb8, "HashLink hl_code layout");
_Static_assert(offsetof(hl_code, ntypes) == 0x14, "HashLink hl_code.ntypes offset");
_Static_assert(offsetof(hl_code, nglobals) == 0x18, "HashLink hl_code.nglobals offset");
_Static_assert(offsetof(hl_code, nnatives) == 0x1c, "HashLink hl_code.nnatives offset");
_Static_assert(offsetof(hl_code, nfunctions) == 0x20, "HashLink hl_code.nfunctions offset");
_Static_assert(offsetof(hl_code, types) == 0x80, "HashLink hl_code.types offset");
_Static_assert(offsetof(hl_code, globals) == 0x88, "HashLink hl_code.globals offset");
_Static_assert(offsetof(hl_code, natives) == 0x90, "HashLink hl_code.natives offset");
_Static_assert(offsetof(hl_code, functions) == 0x98, "HashLink hl_code.functions offset");
_Static_assert(offsetof(hl_code, alloc) == 0xa8, "HashLink hl_code.alloc offset");
_Static_assert(offsetof(hl_code, falloc) == 0xb0, "HashLink hl_code.falloc offset");
_Static_assert(sizeof(hl_module) == 0x70, "HashLink hl_module layout");
_Static_assert(offsetof(hl_module, globals_indexes) == 0x10, "HashLink hl_module.globals_indexes offset");
_Static_assert(offsetof(hl_module, globals_data) == 0x18, "HashLink hl_module.globals_data offset");
_Static_assert(offsetof(hl_module, functions_ptrs) == 0x20, "HashLink hl_module.functions_ptrs offset");
_Static_assert(offsetof(hl_module, functions_indexes) == 0x28, "HashLink hl_module.functions_indexes offset");
_Static_assert(offsetof(hl_module, functions_hashes) == 0x38, "HashLink hl_module.functions_hashes offset");
_Static_assert(offsetof(hl_module, jit_code) == 0x40, "HashLink hl_module.jit_code offset");
_Static_assert(offsetof(hl_module, ctx) == 0x58, "HashLink hl_module.ctx offset");
_Static_assert(offsetof(hl_module, ctx) + offsetof(hl_module_context, functions_types) == 0x68,
               "HashLink hl_module.ctx.functions_types offset");
#endif

#endif
