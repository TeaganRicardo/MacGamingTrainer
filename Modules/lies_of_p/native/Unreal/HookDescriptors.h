#ifndef MGT_LOP_HOOK_DESCRIPTORS_H
#define MGT_LOP_HOOK_DESCRIPTORS_H

// Native admission data, independent of the physical patch mechanism. Each
// witness is verified in declaration order before the caller starts a group.
typedef struct { uintptr_t rva; size_t count; uint32_t words[6]; } LOPCodeWitness;
static inline bool lop_verify_witnesses(uintptr_t image,const LOPCodeWitness *witnesses,size_t count) {
    for(size_t i=0;i<count;++i)
        if(!lop_exact_words(image,witnesses[i].rva,witnesses[i].words,witnesses[i].count))return false;
    return true;
}

// Install in the original sequence and stop on the first refusal. A completed
// entry retains its own atomic installed flag; callers decide if the partial
// group is useful or must fence the process. No rollback or retry is invented.
typedef struct {
    uintptr_t rva;
    const uint32_t *words;
    uintptr_t wrapper,*resume;
    atomic_bool *installed;
} LOPEntryDescriptor;
static inline int lop_install_entries(uintptr_t image,const LOPEntryDescriptor *entries,size_t count,uint64_t deadline) {
    for(size_t i=0;i<count;++i) {
        const LOPEntryDescriptor *entry=&entries[i];
        int result=lop_pinned_install(image,entry->rva,entry->words,entry->wrapper,entry->resume,entry->installed,deadline);
        if(result)return result;
    }
    return 0;
}

#endif
