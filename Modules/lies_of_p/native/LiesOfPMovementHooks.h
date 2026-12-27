#ifndef MGT_LOP_MOVEMENT_HOOKS_H
#define MGT_LOP_MOVEMENT_HOOKS_H

#include "LiesOfPMovementPolicy.h"

// Steam 25227444, native arm64 UUID pinned by the resident. The movement
// calculation calls GetCharacterStat with stat 65/74 only at the two exact
// ApplyCustomSpeedLimit sites; the enclosing native CalcVelocity call and
// current local movement owner are required together. The perfect-guard
// command creates a native timed stance; never hook the global duration
// singleton or alter an already-accepted state. No upkeep / stat writes.
enum {
    LOP_MOVEMENT_EFFECT_BIT=1u<<10, LOP_GUARD_EFFECT_BIT=1u<<11,
    LOP_MOVE_APPLY_RVA=0x12b0ffc, LOP_MOVE_APPLY_RETURN=0x12b5b28,
    LOP_MOVE_STAT_RVA=0x12fc900, LOP_MOVE_SPRINT_RETURN=0x12b17f8,
    LOP_MOVE_WALK_RETURN=0x12b183c,
    LOP_GUARD_ADD_RVA=0x1261838, LOP_GUARD_ADD_RETURN=0x1238260,
    LOP_GUARD_PERFECT_NAME_RVA=0x6614ff0, LOP_GUARD_LOCK_NAME_RVA=0x6614f38,
    LOP_MOVE_CLASS_RVA=0x182ba34, LOP_GUARD_MANAGER_CLASS_RVA=0x17e85e0,
    LOP_MOVE_CONSTANTS_CLASS_RVA=0x18b6a18
};

typedef struct {
    bool (*kind)(void *,uintptr_t);
    void *(*movement)(void *);
    void *(*manager)(void *);
    void *(*constants)(void);
    int32_t (*walk_min)(void *),(*walk_max)(void *),(*sprint_min)(void *),(*sprint_max)(void *);
    bool (*find_state)(void *,uint64_t);
    bool (*guard_names)(uint64_t *,uint64_t *);
} LOPMovementBindings;

_Static_assert(sizeof(float)==sizeof(uint32_t),"native factor requires Float bits");
static atomic_uint_least32_t lop_movement_factor_bits=ATOMIC_VAR_INIT(UINT32_C(0x3f800000));
static atomic_uint_least32_t lop_guard_factor_bits=ATOMIC_VAR_INIT(UINT32_C(0x3f800000));
static inline bool lop_movement_set_factor_bits(atomic_uint_least32_t *slot,float factor) {
    if(!lop_movement_policy_factor(factor)) return false;
    uint32_t bits;memcpy(&bits,&factor,sizeof bits);atomic_store(slot,bits);return true;
}
static inline float lop_movement_get_factor_bits(atomic_uint_least32_t *slot) {
    uint32_t bits=atomic_load(slot);float value;memcpy(&value,&bits,sizeof value);return value;
}
static inline bool lop_movement_factor_set(float factor) {return lop_movement_set_factor_bits(&lop_movement_factor_bits,factor);}
static inline bool lop_guard_factor_set(float factor) {return lop_movement_set_factor_bits(&lop_guard_factor_bits,factor);}
static inline float lop_movement_factor(void) {return lop_movement_get_factor_bits(&lop_movement_factor_bits);}
static inline float lop_guard_factor(void) {return lop_movement_get_factor_bits(&lop_guard_factor_bits);}

static inline bool lop_movement_field(const void *object,size_t offset,void *out,size_t size) {
    uintptr_t address=(uintptr_t)object;
    return address && out && size && offset<=UINTPTR_MAX-address &&
        size-1<=UINTPTR_MAX-address-offset && readSelf(address+offset,out,size);
}
typedef struct {
    LOPStatHookScope stats;
    const LOPMovementBindings *bindings;
    void *object;
    uint64_t object_identity;
    bool guard;
} LOPMovementScope;

static inline bool lop_movement_owner_links(const LOPMovementScope *s) {
    void *player=s->stats.scope.player,*back=NULL,*owner=NULL;
    uint32_t flags=0;
    // The native getters respectively take ALCharacter+0x248/+0x900.
    // ApplyCustomSpeedLimit performs its local-PC check via movement+0x148.
    // The base UActorComponent owner/readiness is also required, so a
    // fallback returned by a native getter cannot be mistaken for ownership.
    return s->object && s->object_identity &&
        lop_movement_field(player,s->guard?0x900:0x248,&back,sizeof back) && back==s->object &&
        lop_movement_field(s->object,LOP_STAT_COMPONENT_OWNER_OFFSET,&owner,sizeof owner) && owner==player &&
        lop_movement_field(s->object,LOP_STAT_COMPONENT_FLAGS_OFFSET,&flags,sizeof flags) &&
        (flags&((1u<<24)|(1u<<25)))==(1u<<24) &&
        (s->guard || (lop_movement_field(s->object,0x148,&owner,sizeof owner) && owner==player));
}
static inline bool lop_movement_scope_current(void *raw) {
    LOPMovementScope *s=raw;
    // Initial exact class is established when the scope opens. Recheck
    // identity and native ownership, not a fresh class lookup on every
    // native movement read; the same weak UObject cannot change classes.
    return lop_stat_hook_current(&s->stats) && lop_movement_owner_links(s) &&
        mgt_unreal_identity(&api.ue,s->object)==s->object_identity &&
        lop_stat_hook_current(&s->stats);
}
static inline bool lop_movement_scope(const LOPMovementBindings *b,void *object,bool guard,LOPMovementScope *s) {
    if(!b || !b->kind || (guard?!b->manager:!b->movement) || !s ||
       !lop_stat_lease_current(atomic_load(&active_epoch))) return false;
    void *player=mgt_unreal_player(&api.ue,mgt_unreal_world(&api.ue),api.stats.player_class),*component=NULL;
    if(!lop_movement_field(player,LOP_PAWN_STAT_COMPONENT_OFFSET,&component,sizeof component) || !component) return false;
    *s=(LOPMovementScope){.bindings=b,.object=object,.guard=guard};
    LOPEventOwner owner;
    if(!lop_stat_hook_scope(&s->stats,component,&owner) || owner.player!=player) return false;
    // Read only the current player's already-proven object; do not invoke
    // native methods on a foreign/unvalidated passed pointer.
    void *expected=NULL;
    if(!lop_movement_field(player,guard?0x900:0x248,&expected,sizeof expected) || !expected ||
       (object && object!=expected)) return false;
    s->object=expected;
    if(!b->kind(expected,guard?LOP_GUARD_MANAGER_CLASS_RVA:LOP_MOVE_CLASS_RVA)) return false;
    s->object_identity=mgt_unreal_identity(&api.ue,s->object);
    if(!lop_movement_scope_current(s) ||
       (guard?b->manager(player):b->movement(player))!=s->object ||
       !lop_event_owner_valid(&api.stats,owner,component)) return false;
    return lop_movement_scope_current(s);
}
static inline bool lop_movement_native_override(const LOPMovementScope *scope) {
    float scripted;
    // Stock positive override (+0x888..+0x8a8) skips the calculated speed.
    // Unknown or non-finite inputs conservatively preserve the native path.
    return !lop_movement_field(scope->object,0xbd8,&scripted,sizeof scripted) ||
        !isfinite(scripted) || scripted>0;
}

// Identity-only witness, scoped to the synchronous native Apply call; a
// nested call (including unqualified ones) masks the outer witness. No raw
// game/stack pointers are retained beyond a game-thread event.
typedef struct {LOPEventBinding binding;uint64_t movement_identity;} LOPMovementWitness;
static LOPMovementWitness lop_active_movement_witness;
typedef void (*LOPMovementApplyOriginal)(void *,float);
typedef int32_t (*LOPMovementStatOriginal)(void *,uint32_t);

static inline void lop_movement_apply_dispatch(LOPMovementApplyOriginal original,const LOPMovementBindings *b,
                                               uintptr_t image,uintptr_t lr,void *object,float delta) {
    if(!MGT_MAILBOX_ON_GAME_THREAD()) {original(object,delta);return;}
    LOPMovementWitness previous=lop_active_movement_witness;
    lop_active_movement_witness=(LOPMovementWitness){0};
    if(image && lr>=image && lr-image==LOP_MOVE_APPLY_RETURN &&
       isfinite(delta) && delta>0 && (atomic_load(&lop_stat_effects)&LOP_MOVEMENT_EFFECT_BIT) &&
       lop_movement_factor()!=1.0f) {
        LOPMovementScope scope;
        if(object && lop_movement_scope(b,object,false,&scope) && !lop_movement_native_override(&scope) &&
           lop_stat_effect_current(scope.stats.binding,LOP_MOVEMENT_EFFECT_BIT))
            lop_active_movement_witness=(LOPMovementWitness){scope.stats.binding,scope.object_identity};
    }
    original(object,delta);
    lop_active_movement_witness=previous;
}
static inline LOPMovementAdmission lop_movement_admission(uintptr_t image,uintptr_t lr,uint32_t stat) {
    if(!image || lr<image) return LOP_MOVEMENT_UNVERIFIED;
    if(lr-image==LOP_MOVE_WALK_RETURN && stat==65) return LOP_MOVEMENT_WALK_RUN;
    if(lr-image==LOP_MOVE_SPRINT_RETURN && stat==74) return LOP_MOVEMENT_SPRINT;
    return LOP_MOVEMENT_UNVERIFIED;
}
static inline int32_t lop_movement_stat_dispatch(LOPMovementStatOriginal original,const LOPMovementBindings *b,
                                                 uintptr_t image,uintptr_t lr,void *component,uint32_t stat) {
    // Every native read executes once, including unrelated stats/callers.
    // Never substitute a raw attribute, weapon/action ratio or world time.
    LOPMovementAdmission event=lop_movement_admission(image,lr,stat);
    if(event==LOP_MOVEMENT_UNVERIFIED || !MGT_MAILBOX_ON_GAME_THREAD() ||
       !(atomic_load(&lop_stat_effects)&LOP_MOVEMENT_EFFECT_BIT))
        return original(component,stat);
    LOPMovementWitness witness=lop_active_movement_witness;
    const float factor=lop_movement_factor();
    if(!witness.movement_identity || !lop_event_binding_current(witness.binding) ||
       !lop_movement_policy_factor(factor) || factor==1.0f)
        return original(component,stat);
    LOPMovementScope scope;
    if(!lop_movement_scope(b,NULL,false,&scope) || scope.object_identity!=witness.movement_identity ||
       scope.stats.scope.stat_owner.component!=component || lop_movement_native_override(&scope) ||
       !b->constants || !b->walk_min || !b->walk_max || !b->sprint_min || !b->sprint_max)
        return original(component,stat);
    const int32_t native=original(component,stat);
    if(native<=0 || !lop_movement_scope_current(&scope) || lop_movement_native_override(&scope)) return native;
    // Stock already called GetConstantValues before this exact stat read.
    // Resolve the same native bounds again; never guess fixed clamp values.
    void *constants=b->constants();
    if(!constants || !b->kind(constants,LOP_MOVE_CONSTANTS_CLASS_RVA)) return native;
    const uint64_t identity=mgt_unreal_identity(&api.ue,constants);
    if(!identity || !lop_movement_scope_current(&scope)) return native;
    int32_t minimum=event==LOP_MOVEMENT_SPRINT?b->sprint_min(constants):b->walk_min(constants);
    if(!lop_movement_scope_current(&scope) || b->constants()!=constants ||
       mgt_unreal_identity(&api.ue,constants)!=identity) return native;
    int32_t maximum=event==LOP_MOVEMENT_SPRINT?b->sprint_max(constants):b->walk_max(constants);
    if(b->constants()!=constants || mgt_unreal_identity(&api.ue,constants)!=identity ||
       !lop_movement_scope_current(&scope) || lop_movement_native_override(&scope)) return native;
    LOPMovementPolicyOwner owner={scope.stats.scope.player,scope.object,{lop_movement_scope_current,&scope}};
    int32_t proposed=lop_movement_ratio(owner,scope.stats.scope.player,scope.object,event,(uint8_t)stat,false,native,minimum,maximum,factor);
    return proposed!=native && lop_movement_factor()==factor &&
        lop_active_movement_witness.movement_identity==witness.movement_identity &&
        lop_event_binding_current(witness.binding) && !lop_movement_native_override(&scope) &&
        lop_stat_effect_current(scope.stats.binding,LOP_MOVEMENT_EFFECT_BIT)?proposed:native;
}

// AddActionState_AutoRemove(float,FName,bool,UObject*,ULActBase*,
// ELImmuneSourceType,float,FString const&): w0 is the native handle.
// This is only the already admitted Guard command's new perfect stance;
// stock checked LockPerfectGuard and the native command-time condition.
// A previously admitted timed state completes normally; on disable all
// future calls are original. Never retime or delete an existing window.
typedef uint32_t (*LOPGuardOriginal)(void *,float,uint64_t,bool,void *,void *,uint8_t,float,const void *);
static inline bool lop_guard_states_absent(LOPMovementScope *s,uint64_t perfect,uint64_t lock) {
    const LOPMovementBindings *b=s->bindings;
    return lop_movement_scope_current(s) && !b->find_state(s->object,lock) &&
        lop_movement_scope_current(s) && !b->find_state(s->object,perfect) &&
        lop_movement_scope_current(s);
}
static inline uint32_t lop_guard_dispatch(LOPGuardOriginal original,const LOPMovementBindings *b,
                                          uintptr_t image,uintptr_t lr,void *manager,float duration,
                                          uint64_t name,bool temporary,void *source,void *action,uint8_t immunity,
                                          float secondary,const void *description) {
    float actual=duration;
    if(image && lr>=image && lr-image==LOP_GUARD_ADD_RETURN && manager && source==manager &&
       temporary && !action && immunity==0 && secondary==-1.0f && description &&
       isfinite(duration) && duration>0 && duration<=1.0f &&
       (atomic_load(&lop_stat_effects)&LOP_GUARD_EFFECT_BIT) && b && b->guard_names && b->find_state) {
        const float factor=lop_guard_factor();
        LOPMovementScope scope;uint64_t perfect=0,lock=0;
        if(lop_movement_policy_factor(factor) && factor!=1.0f &&
           lop_movement_scope(b,manager,true,&scope) &&
           b->guard_names(&perfect,&lock) && perfect!=lock && (uint32_t)perfect && (uint32_t)lock &&
           name==perfect && lop_guard_states_absent(&scope,perfect,lock)) {
            LOPMovementPolicyOwner owner={scope.stats.scope.player,manager,{lop_movement_scope_current,&scope}};
            float proposed=lop_perfect_guard_duration(owner,scope.stats.scope.player,manager,
                LOP_GUARD_NEW_PERFECT_WINDOW,name,perfect,duration,factor);
            // Conservative <=3-second native window; a build/mod's unusual
            // duration stays original. Do not synthesize a new guard event.
            uint64_t again=0,again_lock=0;
            if(proposed!=duration && proposed<=3.0f && b->guard_names(&again,&again_lock) &&
               again==perfect && again_lock==lock && lop_guard_states_absent(&scope,perfect,lock) &&
               lop_guard_factor()==factor && lop_stat_effect_current(scope.stats.binding,LOP_GUARD_EFFECT_BIT))
                actual=proposed;
        }
    }
    return original(manager,actual,name,temporary,source,action,immunity,secondary,description);
}

#if (defined(__arm64__) || defined(__aarch64__)) && !defined(MGT_LOP_MOVEMENT_FIXTURE)
static LOPMovementBindings lop_native_movement;
static uintptr_t lop_movement_image;
static atomic_bool lop_movement_apply_installed,lop_movement_stat_installed,lop_guard_installed;
__attribute__((used)) static uintptr_t lop_movement_apply_resume,lop_movement_stat_resume,lop_guard_resume;
static bool lop_movement_native_class(void *object,uintptr_t rva) {
    if(rva==LOP_GUARD_MANAGER_CLASS_RVA) {
        void *player=mgt_unreal_player(&api.ue,mgt_unreal_world(&api.ue),api.stats.player_class);
        return lop_stock_act_manager(player,object);
    }
    return lop_structural_class(&api,object,rva);
}
static bool lop_guard_native_names(uint64_t *perfect,uint64_t *lock) {
    return lop_movement_image && readSelf(lop_movement_image+LOP_GUARD_PERFECT_NAME_RVA,perfect,sizeof *perfect) &&
        readSelf(lop_movement_image+LOP_GUARD_LOCK_NAME_RVA,lock,sizeof *lock);
}
static bool lop_movement_bind_native(uintptr_t image) {
    if(!image || image>UINTPTR_MAX-LOP_GUARD_PERFECT_NAME_RVA) return false;
    if(lop_movement_image) return lop_movement_image==image;
    lop_native_movement=(LOPMovementBindings){
        .kind=lop_movement_native_class,
        .movement=(void *(*)(void *))(image+0x1301cc4),
        .manager=(void *(*)(void *))(image+0x12eec20),
        .constants=(void *(*)(void))(image+0x132d63c),
        .walk_min=(int32_t(*)(void *))(image+0x15c3b1c),.walk_max=(int32_t(*)(void *))(image+0x15c3bb8),
        .sprint_min=(int32_t(*)(void *))(image+0x15c3c54),.sprint_max=(int32_t(*)(void *))(image+0x15c3cf0),
        .find_state=(bool(*)(void *,uint64_t))(image+0x124729c),.guard_names=lop_guard_native_names};
    lop_movement_image=image;return true;
}
__attribute__((used,naked,noinline)) static void lop_movement_apply_trampoline(void *self,float delta) {
    __asm__ volatile(".long 0xd10283ff\n.long 0x6d0133ed\n.long 0x6d022beb\n.long 0x6d0323e9\n"
        "adrp x16, _lop_movement_apply_resume@PAGE\nldr x16, [x16, _lop_movement_apply_resume@PAGEOFF]\nbr x16\n");
}
__attribute__((used,naked,noinline)) static int32_t lop_movement_stat_trampoline(void *self,uint32_t stat) {
    __asm__ volatile(".long 0xd10183ff\n.long 0xa9044ff4\n.long 0xa9057bfd\n.long 0x910143fd\n"
        "adrp x16, _lop_movement_stat_resume@PAGE\nldr x16, [x16, _lop_movement_stat_resume@PAGEOFF]\nbr x16\n");
}
__attribute__((used,naked,noinline)) static uint32_t lop_guard_trampoline(void *self,float duration,uint64_t name,bool temporary,void *source,
                                                 void *action,uint8_t immunity,float secondary,const void *description) {
    __asm__ volatile(".long 0x6dba23e9\n.long 0xa90167fa\n.long 0xa9025ff8\n.long 0xa90357f6\n"
        "adrp x16, _lop_guard_resume@PAGE\nldr x16, [x16, _lop_guard_resume@PAGEOFF]\nbr x16\n");
}
__attribute__((used,noinline)) static void lop_movement_apply_entry(void *self,float delta) {
    if(!atomic_load(&lop_movement_apply_installed) || !atomic_load(&lop_movement_stat_installed)) {
        lop_movement_apply_trampoline(self,delta);return;
    }
    lop_movement_apply_dispatch(lop_movement_apply_trampoline,&lop_native_movement,lop_movement_image,
        (uintptr_t)__builtin_return_address(0),self,delta);
}
__attribute__((used,noinline)) static int32_t lop_movement_stat_entry(void *self,uint32_t stat) {
    if(!atomic_load(&lop_movement_apply_installed) || !atomic_load(&lop_movement_stat_installed))
        return lop_movement_stat_trampoline(self,stat);
    return lop_movement_stat_dispatch(lop_movement_stat_trampoline,&lop_native_movement,lop_movement_image,
        (uintptr_t)__builtin_return_address(0),self,stat);
}
__attribute__((used,noinline)) static uint32_t lop_guard_entry(void *self,float duration,uint64_t name,bool temporary,void *source,
                                                          void *action,uint8_t immunity,float secondary,const void *description) {
    if(!atomic_load(&lop_guard_installed)) return lop_guard_trampoline(self,duration,name,temporary,source,action,immunity,secondary,description);
    return lop_guard_dispatch(lop_guard_trampoline,&lop_native_movement,lop_movement_image,
        (uintptr_t)__builtin_return_address(0),self,duration,name,temporary,source,action,immunity,secondary,description);
}

// Fixed original-site witness. Each pair is an independently verified
// native instruction relevant to this route (caller, arg, owner, clamp).
typedef struct {uintptr_t rva;uint32_t word;} LOPMovementWord;
static bool lop_movement_verify_words(uintptr_t image,const LOPMovementWord *words,size_t count) {
    for(size_t i=0;i<count;i++) {
        uint32_t word;
        if(!readSelf(image+words[i].rva,&word,sizeof word) || word!=words[i].word) return false;
    }
    return true;
}
static inline int lop_movement_install_entry(uintptr_t image,uintptr_t rva,const uint32_t words[4],uintptr_t entry,
                                               uintptr_t *resume,atomic_bool *installed,uint64_t deadline) {
    uint8_t patch[16],observed[16];
    if(atomic_load(installed)) {
        mgtArm64AbsoluteJump(patch,entry);
        return readSelf(image+rva,observed,sizeof observed) && !memcmp(patch,observed,sizeof observed)?0:INSTALL_RESTART_REQUIRED;
    }
    uint8_t original[16];memcpy(original,words,sizeof original);
    int result=lop_install_pinned_entry(image+rva,original,entry,resume,deadline);
    if(!result)atomic_store(installed,true);
    return result;
}
static inline int lop_install_movement_entries(uintptr_t image,uint64_t deadline) {
    if(!MGT_MAILBOX_ON_GAME_THREAD() || !lop_movement_bind_native(image))return INSTALL_FAILURE;
    const LOPMovementWord sites[]={
        {0x12b5b24,0x97ffed36},{0x12b10a4,0xf940a674},{0x12b17e8,0xf9446280},
        {0x12b17f0,0x52800941},{0x12b17f4,0x94012c43},{0x12b1834,0x52800821},{0x12b1838,0x94012c32},
        {0x12b1800,0x940c4915},{0x12b1810,0x940c4938},{0x12b1844,0x940c48b6},{0x12b1854,0x940c48d9},
        {0x12b1884,0xbd4bda60},{0x12b188c,0x540000cc}};
    if(!lop_movement_verify_words(image,sites,sizeof sites/sizeof sites[0]))return INSTALL_RESTART_REQUIRED;
    const uint32_t apply[]={0xd10283ff,0x6d0133ed,0x6d022beb,0x6d0323e9},stat[]={0xd10183ff,0xa9044ff4,0xa9057bfd,0x910143fd};
    int rc=lop_movement_install_entry(image,LOP_MOVE_APPLY_RVA,apply,(uintptr_t)lop_movement_apply_entry,
                                      &lop_movement_apply_resume,&lop_movement_apply_installed,deadline);
    if(!rc) rc=lop_movement_install_entry(image,LOP_MOVE_STAT_RVA,stat,(uintptr_t)lop_movement_stat_entry,
                                         &lop_movement_stat_resume,&lop_movement_stat_installed,deadline);
    return rc;
}
static inline int lop_install_guard_entry(uintptr_t image,uint64_t deadline) {
    if(!MGT_MAILBOX_ON_GAME_THREAD() || !lop_movement_bind_native(image))return INSTALL_FAILURE;
    const LOPMovementWord sites[]={
        {0x12381b0,0x90029ee8},{0x12381b4,0x913ce108},{0x12381c0,0x94003c37},{0x12381c4,0x37000540},
        {0x12381e4,0x9400a5df},{0x12381ec,0x90029ee8},{0x12381f0,0x913fc108},{0x12381f4,0xf9400119},
        {0x1238240,0xaa1303e0},{0x1238244,0x1e204180},{0x1238248,0xaa1903e1},{0x123824c,0x52800022},
        {0x1238250,0xaa1303e3},{0x1238254,0xd2800004},{0x1238258,0x52800005},{0x123825c,0x9400a577},
        {0x1261864,0x940019f5},{0x126186c,0xb40004c0},{0x1261928,0xbd005aa8}};
    if(!lop_movement_verify_words(image,sites,sizeof sites/sizeof sites[0]))return INSTALL_RESTART_REQUIRED;
    const uint32_t words[]={0x6dba23e9,0xa90167fa,0xa9025ff8,0xa90357f6};
    return lop_movement_install_entry(image,LOP_GUARD_ADD_RVA,words,(uintptr_t)lop_guard_entry,
                                      &lop_guard_resume,&lop_guard_installed,deadline);
}
#endif
#endif
