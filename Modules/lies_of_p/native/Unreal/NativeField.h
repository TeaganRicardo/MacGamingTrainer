#ifndef MGT_LOP_NATIVE_FIELD_H
#define MGT_LOP_NATIVE_FIELD_H

// The same checked kernel read serves independently owned UObject adapters.
static inline bool lop_read_field(const void *object,size_t offset,void *out,size_t size) {
    uintptr_t base=(uintptr_t)object;
    return base&&out&&size&&offset<=UINTPTR_MAX-base&&size-1<=UINTPTR_MAX-base-offset&&
        readSelf(base+offset,out,size);
}

// Existing native script-frame adapters require a representable exclusive end.
static inline bool lop_read_span(const void *object,size_t offset,void *out,size_t size) {
    uintptr_t base=(uintptr_t)object;
    return base&&base<=UINTPTR_MAX-offset&&size<=UINTPTR_MAX-(base+offset)&&
        readSelf(base+offset,out,size);
}

#endif
