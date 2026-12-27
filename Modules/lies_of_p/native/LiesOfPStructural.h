#ifndef MGT_LOP_STRUCTURAL_H
#define MGT_LOP_STRUCTURAL_H
// Pinned first-live structural proof, before any native GetStatInfo sample.
// Current native actor/data are located first; raw field candidates are
// read through the kernel and class-checked before weak/native method use.
static inline bool lop_live_invariant_class(const LOPFunctions *functions,void *object,uintptr_t rva) {
    if(!object || !resident_image) return false;
    uintptr_t raw_class=0,vptr=0;
    // Exact native UObject header class pointer; do not pass arbitrary
    // contents to native weak assign / class hierarchy methods first.
    if(!readSelf((uintptr_t)object,&vptr,sizeof vptr) || !vptr ||
       !readSelf((uintptr_t)object+0x10,&raw_class,sizeof raw_class) || !raw_class) return false;
    void *expected=((void *(*)(void))(resident_image+rva))();
    if(!expected || raw_class!=(uintptr_t)expected) return false;
    return mgt_unreal_identity(&functions->ue,object)!=0;
}
#ifdef MGT_LOP_RUNTIME_FIXTURE
extern bool fixtureLopStructuralClass(void *,uintptr_t);
#endif
static inline bool lop_structural_class(const LOPFunctions *functions,void *object,uintptr_t rva) {
#ifdef MGT_LOP_RUNTIME_FIXTURE
    return fixtureLopStructuralClass(object,rva) && mgt_unreal_identity(&functions->ue,object);
#else
    return lop_live_invariant_class(functions,object,rva);
#endif
}
static bool lop_admit_live_owner(const LOPFunctions *functions,void *player,void *data,LOPStatsOwner *out) {
    if(!functions || !out || !player || !data || !mgt_unreal_is_game_thread(&functions->ue) ||
       !mgt_unreal_identity(&functions->ue,player) || !mgt_unreal_identity(&functions->ue,data) ||
       functions->stats.is_dead(player))return false;
    void *component=NULL,*base_owner=NULL,*list=NULL,*pawn_save=NULL,*data_save=NULL;
    uint32_t flags=0;
    MGTUnrealWeakObject weak_owner={-1,0};
    if(!readSelf((uintptr_t)player+LOP_PAWN_STAT_COMPONENT_OFFSET,&component,sizeof component) ||
       !lop_structural_class(functions,component,0x19acdd4) ||
       !readSelf((uintptr_t)component+LOP_STAT_COMPONENT_FLAGS_OFFSET,&flags,sizeof flags) ||
       !readSelf((uintptr_t)component+LOP_STAT_COMPONENT_OWNER_OFFSET,&base_owner,sizeof base_owner) ||
       !readSelf((uintptr_t)component+0xb0,&weak_owner,sizeof weak_owner) ||
       !readSelf((uintptr_t)component+LOP_STAT_COMPONENT_LIST_OFFSET,&list,sizeof list) ||
       !lop_structural_class(functions,list,0x19ac364) ||
       !readSelf((uintptr_t)player+LOP_PAWN_SAVE_OFFSET,&pawn_save,sizeof pawn_save) ||
       !readSelf((uintptr_t)data+LOP_GAME_DATA_SAVE_OFFSET,&data_save,sizeof data_save) ||
       !pawn_save || pawn_save!=data_save || !lop_structural_class(functions,pawn_save,0x1987b6c))return false;
    const uint32_t begun=1u<<24,destroying=1u<<25;
    if(base_owner!=player || (flags&(begun|destroying))!=begun || weak_owner.index<0 || !weak_owner.serial ||
       functions->ue.weak_get(&weak_owner)!=player ||
       functions->stats.stat_component(player)!=component) return false;
    *out=(LOPStatsOwner){component,list};
    return true;
}
static inline bool lop_first_live_invariants(const LOPExecutionScope *scope) {
    LOPStatsOwner owner;
    return scope && lop_scope_current((void*)scope) &&
        lop_admit_live_owner(scope->api,scope->player,scope->data,&owner) &&
        owner.component==scope->stat_owner.component && owner.list==scope->stat_owner.list &&
        lop_scope_current((void*)scope);
}
#endif
