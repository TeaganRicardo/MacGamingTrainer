#ifndef MGT_LOP_ATTACK_SPEED_HOOKS_H
#define MGT_LOP_ATTACK_SPEED_HOOKS_H

#include "LiesOfPOwnerFence.h"

// Build-pinned ordinary attack start. The stock Start() has already
// accepted the action and generated its handle before NoticeActionStarted.
// That method reads E_ATTACK_SPEED_RATIO=87, clamps to native min/max,
// then passes the ratio /1000 to its Multiply context (including 1.0).
// Change only that one admitted native argument, never create/retime/
// delete a game context; StopCalled owns its normal retirement.
// E_MOTION_SPEED_RATIO=99 is a different OnStatChanged context, with
// neutral bypass and no established safe disable/rebind path. Do NOT
// admit its AddAnimRateScale call, movement, world time or weapon rate.
enum {
    LOP_ATTACK_SPEED_EFFECT_BIT=1u<<13,
    LOP_ATTACK_START_RVA=0x1275230, LOP_ATTACK_START_RETURN=0x138f03c,
    LOP_ATTACK_ADD_RVA=0x1265cf4, LOP_ATTACK_ADD_RETURN=0x1275554,
    LOP_ATTACK_MANAGER_CLASS_RVA=0x17e85e0, LOP_ATTACK_ACTION_CLASS_RVA=0x17be22c,
    LOP_ATTACK_CONSTANT_CLASS_RVA=0x18b6a18
};
typedef enum {LOP_ATTACK_KIND_MANAGER,LOP_ATTACK_KIND_ACTION,LOP_ATTACK_KIND_WEAPON,
    LOP_ATTACK_KIND_ITEM,LOP_ATTACK_KIND_CONSTANTS} LOPAttackKind;
typedef struct {
    bool (*kind)(void *,LOPAttackKind);
    void *(*manager)(void *);
    void *(*weapon)(void *);
    void *(*item)(void *);
    void *(*weapon_owner)(void *);
    void *(*constants)(void);
    int32_t (*minimum)(void *),(*maximum)(void *);
} LOPAttackSpeedBindings;

_Static_assert(sizeof(float)==sizeof(uint32_t),"native attack factor requires Float bits");
static atomic_uint_least32_t lop_attack_speed_factor_bits=ATOMIC_VAR_INIT(UINT32_C(0x3f800000));
static inline bool lop_attack_speed_factor_valid(float value) {return isfinite(value)&&value>=0.25f&&value<=3.0f;}
static inline bool lop_attack_speed_factor_set(float value) {
    if(!lop_attack_speed_factor_valid(value))return false;
    uint32_t bits;memcpy(&bits,&value,sizeof bits);atomic_store(&lop_attack_speed_factor_bits,bits);return true;
}
static inline float lop_attack_speed_factor(void) {
    uint32_t bits=atomic_load(&lop_attack_speed_factor_bits);float value;memcpy(&value,&bits,sizeof value);return value;
}
static inline float lop_attack_speed_ratio(float native,int32_t minimum,int32_t maximum,float factor) {
    if(!isfinite(native)||native<=0||factor==1||!lop_attack_speed_factor_valid(factor)||
       minimum<=0||maximum<minimum)return native;
    // The original stock calculation already clamps the integer ratio,
    // then converts to float. If a dynamic bound changes, do not silently
    // reinterpret that action's already-sampled ratio.
    float lo=minimum==1000?1.0f:(float)minimum*0.001f;
    float hi=maximum==1000?1.0f:(float)maximum*0.001f;
    if(native<lo||native>hi)return native;
    double scaled=(double)native*factor;
    return scaled<lo?lo:scaled>hi?hi:(float)scaled;
}
static inline bool lop_attack_speed_field(const void *base,size_t offset,void *out,size_t bytes) {
    uintptr_t p=(uintptr_t)base;
    return p && out && bytes && offset<=UINTPTR_MAX-p && bytes-1<=UINTPTR_MAX-p-offset &&
        readSelf(p+offset,out,bytes);
}
static inline bool lop_attack_speed_ordinary(uint8_t category) {
    // IsAttackAction's exact ordinary mask includes 2..5. Exclude NPC
    // skill=40 and native data override not positively proved for local
    // attacks; the original handles both normally without trainer scale.
    return category>=2 && category<=5;
}
static inline void *lop_attack_speed_resolve(uint64_t id) {
    MGTUnrealWeakObject weak={(int32_t)(uint32_t)id,(int32_t)(id>>32)};
    return id && weak.index>=0 && weak.serial?api.ue.weak_get(&weak):NULL;
}
typedef struct {
    LOPEventBinding binding;
    uint64_t manager,action,weapon,item;
    uintptr_t weapon_data;
    uint32_t action_handle;
    uint16_t weapon_mode;
    uint8_t category;
} LOPAttackSpeedWitness;
// Identity-only witness scoped to the synchronous accepted Start call.
// Nested calls (including ineligible ones) mask their parent's witness.
static LOPAttackSpeedWitness lop_active_attack_speed;
typedef struct {
    LOPStatHookScope stat;
    const LOPAttackSpeedBindings *bindings;
    void *manager,*action,*weapon,*item;
    LOPAttackSpeedWitness witness;
} LOPAttackSpeedScope;

static inline bool lop_attack_speed_manager_links(LOPAttackSpeedScope *s) {
    void *object=NULL,*owner=NULL;uint32_t flags=0;
    return s->manager && lop_attack_speed_field(s->stat.scope.player,0x900,&object,sizeof object) && object==s->manager &&
        lop_attack_speed_field(s->manager,LOP_STAT_COMPONENT_OWNER_OFFSET,&owner,sizeof owner) && owner==s->stat.scope.player &&
        lop_attack_speed_field(s->manager,LOP_STAT_COMPONENT_FLAGS_OFFSET,&flags,sizeof flags) &&
        (flags&((1u<<24)|(1u<<25)))==(1u<<24);
}
static inline bool lop_attack_speed_action_fields(LOPAttackSpeedScope *s,uint32_t *handle,uint8_t *category) {
    void *actor=NULL,*manager=NULL;uint8_t started=0;
    // Native ULActBase::Start checked owner +0x38, manager +0x40;
    // Start sets +0xc0 and writes fresh handle +0x48 before NoticeActionStarted.
    return s->action && lop_attack_speed_field(s->action,0x38,&actor,sizeof actor) && actor==s->stat.scope.player &&
        lop_attack_speed_field(s->action,0x40,&manager,sizeof manager) && manager==s->manager &&
        lop_attack_speed_field(s->action,0xc0,&started,sizeof started) && started==1 &&
        lop_attack_speed_field(s->action,0x48,handle,sizeof *handle) &&
        lop_attack_speed_field(s->action,0x68,category,sizeof *category) && lop_attack_speed_ordinary(*category);
}
static inline bool lop_attack_speed_weapon_fields(void *weapon,uintptr_t *data,uint16_t *mode) {
    // Stock GetMotionSpeedRate tests bit1 at +0x398 and reads selected
    // mode's data at +0x3f8; bit0 is IsDroped. Preserve both, don't read or
    // write the rate itself. Missing data or dropped weapon stays native.
    return weapon && lop_attack_speed_field(weapon,0x398,mode,sizeof *mode) && !(*mode&1) &&
        lop_attack_speed_field(weapon,0x3f8,data,sizeof *data) && *data;
}
static inline bool lop_attack_speed_current(LOPAttackSpeedScope *s) {
    const LOPAttackSpeedBindings *b=s->bindings;
    const LOPAttackSpeedWitness w=s->witness;
    if(!lop_stat_hook_current(&s->stat) || !lop_event_binding_current(w.binding) ||
       lop_attack_speed_resolve(w.manager)!=s->manager || lop_attack_speed_resolve(w.action)!=s->action ||
       lop_attack_speed_resolve(w.weapon)!=s->weapon || lop_attack_speed_resolve(w.item)!=s->item ||
       !lop_attack_speed_manager_links(s))return false;
    uint32_t handle;uint8_t category;uintptr_t data;uint16_t mode;
    if(!lop_attack_speed_action_fields(s,&handle,&category)||handle!=w.action_handle||category!=w.category||
       b->manager(s->stat.scope.player)!=s->manager||!lop_stat_hook_current(&s->stat)||
       b->weapon(s->stat.scope.player)!=s->weapon||lop_attack_speed_resolve(w.weapon)!=s->weapon||
       b->weapon_owner(s->weapon)!=s->stat.scope.player||!lop_stat_hook_current(&s->stat)||
       b->item(s->weapon)!=s->item||lop_attack_speed_resolve(w.item)!=s->item||
       lop_attack_speed_resolve(w.weapon)!=s->weapon||!lop_attack_speed_weapon_fields(s->weapon,&data,&mode)||data!=w.weapon_data||mode!=w.weapon_mode)
        return false;
    return lop_stat_hook_current(&s->stat)&&lop_event_binding_current(w.binding)&&
        lop_attack_speed_resolve(w.manager)==s->manager&&lop_attack_speed_resolve(w.action)==s->action&&
        lop_attack_speed_action_fields(s,&handle,&category)&&handle==w.action_handle&&category==w.category;
}
static inline bool lop_attack_speed_scope(const LOPAttackSpeedBindings *b,void *manager,void *action,LOPAttackSpeedScope *s) {
    if(!s||!manager||!action||!b||!b->kind||!b->manager||!b->weapon||!b->item||!b->weapon_owner||
       !lop_stat_lease_current(atomic_load(&active_epoch)))return false;
    *s=(LOPAttackSpeedScope){.bindings=b,.manager=manager,.action=action};
    void *actor=mgt_unreal_player(&api.ue,mgt_unreal_world(&api.ue),api.stats.player_class),*component=NULL;
    LOPEventOwner stat_owner;
    if(!lop_attack_speed_field(actor,LOP_PAWN_STAT_COMPONENT_OFFSET,&component,sizeof component)||
       !component||!lop_stat_hook_scope(&s->stat,component,&stat_owner)||stat_owner.player!=actor||
       !lop_attack_speed_manager_links(s)||!b->kind(manager,LOP_ATTACK_KIND_MANAGER)||
       !b->kind(action,LOP_ATTACK_KIND_ACTION))return false;
    LOPAttackSpeedWitness *w=&s->witness;w->binding=s->stat.binding;
    w->manager=mgt_unreal_identity(&api.ue,manager);w->action=mgt_unreal_identity(&api.ue,action);
    if(!w->manager||!w->action||!lop_attack_speed_action_fields(s,&w->action_handle,&w->category)||
       !lop_event_owner_valid(&api.stats,stat_owner,component)||!lop_stat_hook_current(&s->stat))return false;
    s->weapon=b->weapon(actor);
    if(!s->weapon||!b->kind(s->weapon,LOP_ATTACK_KIND_WEAPON))return false;
    w->weapon=mgt_unreal_identity(&api.ue,s->weapon);
    if(!w->weapon||b->weapon_owner(s->weapon)!=actor||!lop_stat_hook_current(&s->stat)||
       !lop_attack_speed_weapon_fields(s->weapon,&w->weapon_data,&w->weapon_mode))return false;
    s->item=b->item(s->weapon);
    if(!s->item||!b->kind(s->item,LOP_ATTACK_KIND_ITEM))return false;
    w->item=mgt_unreal_identity(&api.ue,s->item);
    return w->item && lop_attack_speed_current(s);
}

typedef bool (*LOPAttackStartOriginal)(void *,void *);
typedef uint32_t (*LOPAttackAddOriginal)(void *,uint32_t,float,float,void *,void *,void *,void *,float);
static inline bool lop_attack_start_dispatch(LOPAttackStartOriginal original,const LOPAttackSpeedBindings *b,
                                             uintptr_t image,uintptr_t lr,void *manager,void *action) {
    if(!MGT_MAILBOX_ON_GAME_THREAD())return original(manager,action);
    LOPAttackSpeedWitness previous=lop_active_attack_speed;lop_active_attack_speed=(LOPAttackSpeedWitness){0};
    if(image&&lr>=image&&lr-image==LOP_ATTACK_START_RETURN&&
       (atomic_load(&lop_stat_effects)&LOP_ATTACK_SPEED_EFFECT_BIT)&&lop_attack_speed_factor()!=1) {
        LOPAttackSpeedScope scope;
        if(lop_attack_speed_scope(b,manager,action,&scope)&&lop_stat_effect_current(scope.stat.binding,LOP_ATTACK_SPEED_EFFECT_BIT))
            lop_active_attack_speed=scope.witness;
    }
    bool result=original(manager,action);lop_active_attack_speed=previous;return result;
}
static inline uint32_t lop_attack_add_dispatch(LOPAttackAddOriginal original,const LOPAttackSpeedBindings *b,
                                             uintptr_t image,uintptr_t lr,void *manager,uint32_t operation,float rate,float duration,
                                             void *source,void *mesh,void *montage,void *curve,float end) {
    // Exact stock stat87 contribution only. Ratio99 OnStatChanged, NPC
    // development override, data/animation/curve/overwrite/freeze and all
    // other AddAnimRateScale calls preserve every received argument.
    float actual=rate;
    if(image&&lr>=image&&lr-image==LOP_ATTACK_ADD_RETURN&&MGT_MAILBOX_ON_GAME_THREAD()&&
       (atomic_load(&lop_stat_effects)&LOP_ATTACK_SPEED_EFFECT_BIT)&&operation==1&&duration==0&&end==1&&
       !mesh&&!montage&&!curve&&source&&isfinite(rate)&&rate>0&&b&&b->constants&&b->minimum&&b->maximum) {
        const float factor=lop_attack_speed_factor();
        LOPAttackSpeedWitness w=lop_active_attack_speed;
        void *action=lop_attack_speed_resolve(w.action);
        if(action&&lop_attack_speed_resolve(w.manager)==manager&&lop_event_binding_current(w.binding)&&
           lop_attack_speed_factor_valid(factor)&&factor!=1) {
            LOPAttackSpeedScope s;
            // Re-open the actual owner; compare every identity/field that
            // admitted the outer Start, not merely the same raw pointers.
            if(lop_attack_speed_scope(b,manager,action,&s)&&s.stat.scope.player==source&&
               s.witness.manager==w.manager&&s.witness.action==w.action&&s.witness.weapon==w.weapon&&s.witness.item==w.item&&
               s.witness.action_handle==w.action_handle&&s.witness.category==w.category&&
               s.witness.weapon_data==w.weapon_data&&s.witness.weapon_mode==w.weapon_mode) {
                void *constants=b->constants();
                if(constants&&b->kind(constants,LOP_ATTACK_KIND_CONSTANTS)) {
                    uint64_t id=mgt_unreal_identity(&api.ue,constants);
                    if(id&&lop_attack_speed_current(&s)) {
                        int32_t minimum=b->minimum(constants);
                        if(lop_attack_speed_current(&s)&&b->constants()==constants&&lop_attack_speed_resolve(id)==constants) {
                            int32_t maximum=b->maximum(constants);
                            float changed=lop_attack_speed_ratio(rate,minimum,maximum,factor);
                            if(changed!=rate&&b->constants()==constants&&lop_attack_speed_resolve(id)==constants&&
                               lop_attack_speed_current(&s)&&lop_active_attack_speed.action==w.action&&
                               lop_attack_speed_factor()==factor&&lop_stat_effect_current(w.binding,LOP_ATTACK_SPEED_EFFECT_BIT))
                                actual=changed;
                        }
                    }
                }
            }
        }
    }
    // Native return is its actual context handle. Never retain it or call
    // removal: original NoticeActionStopCalled owns its completion.
    return original(manager,operation,actual,duration,source,mesh,montage,curve,end);
}

#if (defined(__arm64__) || defined(__aarch64__)) && !defined(MGT_LOP_ATTACK_SPEED_FIXTURE)
static uintptr_t lop_attack_speed_image;
static LOPAttackSpeedBindings lop_native_attack_speed;
static atomic_bool lop_attack_start_installed,lop_attack_add_installed;
__attribute__((used)) static uintptr_t lop_attack_start_resume,lop_attack_add_resume;
static bool lop_attack_speed_hook_ready(void) {
    return atomic_load(&lop_attack_start_installed)&&atomic_load(&lop_attack_add_installed)&&
        lop_attack_speed_image && lop_attack_speed_image==resident_image && !process_tainted;
}
static bool lop_attack_native_kind(void *object,LOPAttackKind kind) {
    if(kind==LOP_ATTACK_KIND_WEAPON)return lop_durability_kind(object,LOP_KIND_WEAPON);
    if(kind==LOP_ATTACK_KIND_ITEM)return lop_durability_kind(object,LOP_KIND_WEAPON_ITEM);
    if(kind==LOP_ATTACK_KIND_CONSTANTS)return lop_structural_class(&api,object,LOP_ATTACK_CONSTANT_CLASS_RVA);
    if(kind==LOP_ATTACK_KIND_MANAGER) {
        void *player=mgt_unreal_player(&api.ue,mgt_unreal_world(&api.ue),api.stats.player_class);
        return lop_stock_act_manager(player,object);
    }
    if(kind!=LOP_ATTACK_KIND_ACTION)return false;
    // ULActBase has real native/Blueprint derivatives. Verify UObject
    // header and class, then prove weak identity and class hierarchy.
    uintptr_t vptr=0,raw_class=0,class_vptr=0;
    if(!lop_attack_speed_field(object,0,&vptr,sizeof vptr)||!vptr||
       !lop_attack_speed_field(object,0x10,&raw_class,sizeof raw_class)||!raw_class||
       !readSelf(raw_class,&class_vptr,sizeof class_vptr)||!class_vptr||
       !mgt_unreal_identity(&api.ue,object))return false;
    void *actual=api.ue.get_class(object),*expected=((void *(*)(void))(lop_attack_speed_image+LOP_ATTACK_ACTION_CLASS_RVA))();
    return (uintptr_t)actual==raw_class&&expected&&(actual==expected||api.ue.is_child(actual,expected));
}
__attribute__((used,naked,noinline)) static bool lop_attack_start_trampoline(void *manager,void *action) {
    __asm__ volatile(".long 0xd10183ff\n.long 0xa90167fa\n.long 0xa9025ff8\n.long 0xa90357f6\n"
                     "adrp x16, _lop_attack_start_resume@PAGE\nldr x16, [x16, _lop_attack_start_resume@PAGEOFF]\nbr x16\n");
}
__attribute__((used,naked,noinline)) static uint32_t lop_attack_add_trampoline(void *manager,uint32_t operation,float rate,float duration,
                                                  void *source,void *mesh,void *montage,void *curve,float end) {
    __asm__ volatile(".long 0xd10383ff\n.long 0x6d062beb\n.long 0x6d0723e9\n.long 0xa9086ffc\n"
                     "adrp x16, _lop_attack_add_resume@PAGE\nldr x16, [x16, _lop_attack_add_resume@PAGEOFF]\nbr x16\n");
}
__attribute__((used,noinline)) static bool lop_attack_start_entry(void *manager,void *action) {
    if(!lop_attack_speed_hook_ready())return lop_attack_start_trampoline(manager,action);
    return lop_attack_start_dispatch(lop_attack_start_trampoline,&lop_native_attack_speed,lop_attack_speed_image,
                                     (uintptr_t)__builtin_return_address(0),manager,action);
}
__attribute__((used,noinline)) static uint32_t lop_attack_add_entry(void *manager,uint32_t operation,float rate,float duration,
                                                 void *source,void *mesh,void *montage,void *curve,float end) {
    if(!lop_attack_speed_hook_ready())return lop_attack_add_trampoline(manager,operation,rate,duration,source,mesh,montage,curve,end);
    return lop_attack_add_dispatch(lop_attack_add_trampoline,&lop_native_attack_speed,lop_attack_speed_image,
        (uintptr_t)__builtin_return_address(0),manager,operation,rate,duration,source,mesh,montage,curve,end);
}
static inline int lop_install_attack_speed_entries(uintptr_t image,uint64_t deadline) {
    if(!MGT_MAILBOX_ON_GAME_THREAD()||!image||image!=resident_image||image>UINTPTR_MAX-LOP_ATTACK_CONSTANT_CLASS_RVA||
       (lop_attack_speed_image&&lop_attack_speed_image!=image))return INSTALL_FAILURE;
    const struct {uintptr_t rva;uint32_t word;} stock[]={
        // Native action Start ownership, eligibility and fresh handle.
        {0x138ee84,0xf9401c14},{0x138ef14,0xf9402275},{0x138eff0,0x39030268},{0x138f01c,0xb9004a60},{0x138f038,0x97fb987e},
        // NoticeActionStarted native category and effective ratio/clamp.
        {0x12753e4,0x3941a260},{0x12753e8,0x9402346b},{0x12753ec,0x37000040},
        {0x12754cc,0xf94462a0},{0x12754d0,0x52800ae1},{0x12754d4,0x94021d0b},{0x12754e0,0x940d3a2b},{0x12754f0,0x940d3a4e},
        {0x1275530,0x2f00e401},{0x1275534,0x1e2e1002},{0x1275538,0xaa1403e0},{0x127553c,0x52800021},
        {0x1275540,0xaa1503e2},{0x1275544,0xd2800003},{0x1275548,0xd2800004},{0x127554c,0xd2800005},
        {0x1275550,0x97ffc1e9},{0x1275554,0xb9051e80},
        // Native receipt/stop and independent weapon mode contribution.
        {0x12759d4,0x91147261},{0x12759dc,0x97ffc327},{0x1515908,0xf941fc08},{0x1515914,0x79473009}};
    for(size_t i=0;i<sizeof stock/sizeof stock[0];i++) {
        uint32_t word;
        if(!readSelf(image+stock[i].rva,&word,sizeof word)||word!=stock[i].word)return INSTALL_RESTART_REQUIRED;
    }
    // These are existing read-only verified selected-owner getters; their
    // use is independent of durability hook installation/bits.
    if(!lop_attack_speed_image) {
        lop_native_attack_speed=(LOPAttackSpeedBindings){lop_attack_native_kind,
            (void *(*)(void *))(image+0x12eec20),lop_durability_selected,lop_durability_item,lop_durability_weapon_owner,
            (void *(*)(void))(image+0x132d63c),(int32_t(*)(void *))(image+0x15c3d8c),(int32_t(*)(void *))(image+0x15c3e28)};
        lop_attack_speed_image=image;
    }
    const uint32_t start[]={0xd10183ff,0xa90167fa,0xa9025ff8,0xa90357f6},add[]={0xd10383ff,0x6d062beb,0x6d0723e9,0xa9086ffc};
    uint8_t original[16],expected[16],observed[16];
    if(atomic_load(&lop_attack_start_installed)) {
        mgtArm64AbsoluteJump(expected,(uintptr_t)lop_attack_start_entry);
        if(!readSelf(image+LOP_ATTACK_START_RVA,observed,sizeof observed)||memcmp(expected,observed,sizeof observed))return INSTALL_RESTART_REQUIRED;
    } else {
        memcpy(original,start,sizeof original);
        int rc=lop_install_pinned_entry(image+LOP_ATTACK_START_RVA,original,(uintptr_t)lop_attack_start_entry,&lop_attack_start_resume,deadline);
        if(rc)return rc;atomic_store(&lop_attack_start_installed,true);
    }
    if(atomic_load(&lop_attack_add_installed)) {
        mgtArm64AbsoluteJump(expected,(uintptr_t)lop_attack_add_entry);
        return readSelf(image+LOP_ATTACK_ADD_RVA,observed,sizeof observed)&&!memcmp(expected,observed,sizeof observed)?0:INSTALL_RESTART_REQUIRED;
    }
    memcpy(original,add,sizeof original);
    int rc=lop_install_pinned_entry(image+LOP_ATTACK_ADD_RVA,original,(uintptr_t)lop_attack_add_entry,&lop_attack_add_resume,deadline);
    if(!rc)atomic_store(&lop_attack_add_installed,true);
    return rc;
}
#endif
#endif
