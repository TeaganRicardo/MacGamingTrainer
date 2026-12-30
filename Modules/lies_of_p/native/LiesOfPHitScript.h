#ifndef MGT_LOP_HIT_SCRIPT_H
#define MGT_LOP_HIT_SCRIPT_H

#include <stdbool.h>
#include <stdint.h>
#include <string.h>

// One synchronously executing BP_HitProcComponent graph. The stock
// EX_CallMath interpreter at 1e00fc8 reads the UFunction *from the script*
// and dispatches through +d8. It does not set FFrame.CurrentNativeFunction.
enum {
    LOP_CRITICAL_EFFECT_BIT = 1u << 24,
    LOP_HIT_SCRIPT_SIZE = 408429,
    LOP_HIT_MATH_ARGS = 19,
    LOP_HIT_SHAPE_MAX = 52
};
typedef void (*LOPHitMathOriginal)(void *,void *,void *);
static inline uintptr_t lop_hit_ptr(const uint8_t *bytes,size_t offset) {
    uintptr_t value;
    memcpy(&value,bytes+offset,sizeof value);
    return value;
}
static inline uint32_t lop_hit_word(const uint8_t *bytes,size_t offset) {
    uint32_t value;
    memcpy(&value,bytes+offset,sizeof value);
    return value;
}
// EX_LetBool(LocalVariable, CallMath(...)). Field and function references
// are relocated pointers in the loaded VM, not archived package indexes.
static inline bool lop_hit_math_shape(const uint8_t *b) {
    return b[0]==0x14 && b[1]==0 && lop_hit_ptr(b,2) &&
        b[10]==0x68 && lop_hit_ptr(b,11);
}

#if (defined(__arm64__) || defined(__aarch64__)) && !defined(MGT_LOP_GROGGY_FIXTURE) && !defined(MGT_LOP_CRITICAL_FIXTURE)
typedef struct {
    void *node,*component;
    uintptr_t code;
    void *locals;
} LOPHitFrame;
typedef struct { uintptr_t data;int32_t count,capacity; } LOPHitScript;
typedef struct {
    LOPHitFrame frame;
    LOPHitScript script;
    uint8_t shape[LOP_HIT_SHAPE_MAX];
} LOPHitQuery;

static inline bool lop_hit_field_offset(void *node,void *field,const char *name,uintptr_t type,
                                        int32_t size,int32_t *offset) {
    uint64_t key=lop_item_native_find(name);
    void *cls=NULL;
    int32_t dimension=0,width=0,extent=0;
    if(!field || !node || !key ||
       ((void*(*)(void*,uint64_t))(resident_image+0x1dbc604))(node,key)!=field ||
       !lop_read_field(field,8,&cls,8) || cls!=((void*(*)(void))(resident_image+type))() ||
       !lop_read_field(field,0x34,&dimension,4) || dimension!=1 ||
       !lop_read_field(field,0x38,&width,4) || width!=size ||
       !lop_read_field(field,0x4c,offset,4) || *offset<0 ||
       !lop_read_field(node,0x58,&extent,4) || extent<=0 || extent>1048576 || *offset>extent-size)
       return false;
    return ((void*(*)(void*))(resident_image+0x1d6f46c))(field)==node;
}

static inline bool lop_hit_query(LOPHitQuery *q,void *frame,void *component,
    uintptr_t exec_rva,size_t start,size_t end,size_t size,bool final) {
    LOPHitFrame f;
    LOPHitScript script;
    uint8_t bytes[LOP_HIT_SHAPE_MAX];
    uintptr_t native=0;
    uint64_t name=0;
    void *outer=NULL;
    if(!component||!frame||size>sizeof bytes||size<LOP_HIT_MATH_ARGS||
       start>LOP_HIT_SCRIPT_SIZE-size||end<start+LOP_HIT_MATH_ARGS||end>start+size||
       !lop_read_field(frame,0x10,&f,sizeof f)||f.component!=component||!f.node||!f.locals||
       !lop_read_field(f.node,0x60,&script,sizeof script)||!script.data||
       script.count!=LOP_HIT_SCRIPT_SIZE||script.capacity<script.count||script.capacity>4194304||
       script.data>UINTPTR_MAX-(uintptr_t)script.capacity||
       f.code!=script.data+(final?end:start+LOP_HIT_MATH_ARGS)||
       !lop_structural_class(&api,f.node,0x1cf09bc)||
       !lop_read_field(f.node,0x20,&outer,sizeof outer)||outer!=api.ue.get_class(component)||
       !lop_read_field(f.node,0x18,&name,8)||!name||
       name!=lop_item_native_find("ExecuteUbergraph_BP_HitProcComponent")||
       !lop_read_field((void*)script.data,start,bytes,size)||!lop_hit_math_shape(bytes)||
       !lop_read_field((void*)lop_hit_ptr(bytes,11),0xd8,&native,sizeof native)||
       native!=resident_image+exec_rva)return false;
    if(final)return q->frame.node==f.node&&q->frame.component==f.component&&q->frame.locals==f.locals&&
        q->script.data==script.data&&q->script.capacity==script.capacity&&!memcmp(q->shape,bytes,size);
    q->frame=f;q->script=script;memcpy(q->shape,bytes,size);
    return true;
}
#endif
#endif
