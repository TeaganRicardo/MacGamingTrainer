/* The part of the HashLink 1.10 ABI (src/hl.h and src/hlmodule.h at upstream
 * bcbaaddc7433341b1e4813e2c6b8d913db2a02b1) that the Dead Cells consumer
 * reads. Only LP64 layouts are declared; the offsets below are the ones the
 * #1314 probe confirmed on the running game (hl_code.types at 128). */
#ifndef MGT_DEADCELLS_HASHLINK_ABI_H
#define MGT_DEADCELLS_HASHLINK_ABI_H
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

typedef struct {
    hl_type *t;
    int hashed_name;
    int field_index; /* A byte offset for data fields; zero or negative for methods. */
} hl_field_lookup;

typedef struct {
    int nfields;
    int nproto;
    int nbindings;
    const hl_uchar *name;
    hl_type *super;
    void *fields;
    void *proto;
    int *bindings;
    void **global_value;
    void *m;
    hl_runtime_obj *rt;
} hl_type_obj;

struct hl_type {
    hl_type_kind kind;
    union {
        const hl_uchar *abs_name;
        void *fun;
        hl_type_obj *obj;
        void *tenum;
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
} hl_code;

typedef struct {
    hl_code *code;
} hl_module;

/* libhl exports used through their own field-by-hash API. On a class data
 * field (src/std/obj.c), hl_dyn_geti and hl_dyn_seti read and write HI32 and
 * HBOOL in place, and hl_dyn_getd and hl_dyn_setd read and write HF64. */
typedef int (*HLHashUTF8)(const char *name);
typedef hl_runtime_obj *(*HLGetObjRT)(hl_type *type);
typedef int (*HLDynGetI)(void *object, int hfield, hl_type *type);
typedef void (*HLDynSetI)(void *object, int hfield, hl_type *type, int value);
typedef double (*HLDynGetD)(void *object, int hfield);
typedef void (*HLDynSetD)(void *object, int hfield, double value);
typedef void *(*HLDynGetP)(void *object, int hfield, hl_type *type);
typedef void (*HLAddRoot)(void *pointer);

#if UINTPTR_MAX == UINT64_MAX
_Static_assert(sizeof(hl_type) == 32, "HashLink hl_type layout");
_Static_assert(offsetof(hl_type, obj) == 8, "HashLink hl_type.obj offset");
_Static_assert(sizeof(hl_field_lookup) == 16, "HashLink hl_field_lookup layout");
_Static_assert(offsetof(hl_type_obj, name) == 16, "HashLink hl_type_obj.name offset");
_Static_assert(offsetof(hl_type_obj, super) == 24, "HashLink hl_type_obj.super offset");
_Static_assert(offsetof(hl_type_obj, global_value) == 56, "HashLink hl_type_obj.global_value offset");
_Static_assert(offsetof(hl_type_obj, rt) == 72, "HashLink hl_type_obj.rt offset");
_Static_assert(offsetof(hl_runtime_obj, parent) == 56, "HashLink hl_runtime_obj.parent offset");
_Static_assert(offsetof(hl_runtime_obj, nlookup) == 96, "HashLink hl_runtime_obj.nlookup offset");
_Static_assert(offsetof(hl_runtime_obj, lookup) == 104, "HashLink hl_runtime_obj.lookup offset");
_Static_assert(offsetof(hl_code, ntypes) == 20, "HashLink hl_code.ntypes offset");
_Static_assert(offsetof(hl_code, nfunctions) == 32, "HashLink hl_code.nfunctions offset");
_Static_assert(offsetof(hl_code, types) == 128, "HashLink hl_code.types offset");
#endif

#endif
