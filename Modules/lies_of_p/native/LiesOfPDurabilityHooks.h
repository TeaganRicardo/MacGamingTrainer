#ifndef MGT_LOP_DURABILITY_HOOKS_H
#define MGT_LOP_DURABILITY_HOOKS_H
#include "LiesOfPDurabilityPolicy.h"

typedef enum { LOP_KIND_EQUIPMENT,LOP_KIND_WEAPON,LOP_KIND_WEAPON_ITEM } LOPDurabilityKind;
typedef struct {
    LOPDurabilityPolicyAPI policy;
    bool (*kind)(void *,LOPDurabilityKind);
} LOPDurabilityBindings;
typedef struct {
    LOPStatHookScope stats;
    void *player,*equipment,*slot_state,*weapon,*item;
    int32_t selected_index;
    uint64_t equipment_id,weapon_id,item_id;
    const LOPDurabilityBindings *bindings;
} LOPDurabilityScope;

// The supported build's ALCharacter::GetWeapon tail-calls the native
// ULEquipmentComponent::GetSelectedWeaponActor, which dereferences +150
// and its selected index at +c without a nil guard. Never use that
// getter until the exact live equipment and mapped current slot are known.
static inline bool lop_durability_read_slot(void *player,bool (*kind)(void *,LOPDurabilityKind),
                                            void **equipment,void **slot_state,int32_t *index) {
    void *candidate=NULL,*slot=NULL;
    int32_t selected=-1;
    uintptr_t mapped;
    if(!player || !kind || !equipment || !slot_state || !index ||
       (uintptr_t)player>UINTPTR_MAX-LOP_PAWN_EQUIPMENT_OFFSET ||
       !readSelf((uintptr_t)player+LOP_PAWN_EQUIPMENT_OFFSET,&candidate,sizeof candidate) ||
       !candidate || !readSelf((uintptr_t)candidate,&mapped,sizeof mapped) ||
       !kind(candidate,LOP_KIND_EQUIPMENT) ||
       (uintptr_t)candidate>UINTPTR_MAX-LOP_EQUIPMENT_SLOT_STATE_OFFSET ||
       !readSelf((uintptr_t)candidate+LOP_EQUIPMENT_SLOT_STATE_OFFSET,&slot,sizeof slot) ||
       !slot || (uintptr_t)slot>UINTPTR_MAX-0xc ||
       !readSelf((uintptr_t)slot+0xc,&selected,sizeof selected) || selected<0) return false;
    *equipment=candidate; *slot_state=slot; *index=selected;
    return true;
}
static inline bool lop_durability_scope_current(void *raw) {
    LOPDurabilityScope *scope=raw;
    const LOPDurabilityBindings *b=scope->bindings;
    void *equipment=NULL,*slot=NULL;
    int32_t index=-1;
    if(!lop_stat_hook_current(&scope->stats) ||
       !lop_durability_read_slot(scope->player,b->kind,&equipment,&slot,&index) ||
       equipment!=scope->equipment || slot!=scope->slot_state || index!=scope->selected_index ||
       mgt_unreal_identity(&api.ue,equipment)!=scope->equipment_id ||
       !lop_stat_hook_current(&scope->stats)) return false;
    // Reacquire rather than weak-assign a previously captured weapon/item
    // pointer that may have been retired. A same-address replacement has a
    // different serial, and a different selected slot is not the old event.
    void *weapon=b->policy.selected_weapon(scope->player);
    if(weapon!=scope->weapon || !b->kind(weapon,LOP_KIND_WEAPON) ||
       mgt_unreal_identity(&api.ue,weapon)!=scope->weapon_id ||
       !lop_stat_hook_current(&scope->stats) || b->policy.weapon_owner(weapon)!=scope->player ||
       !lop_stat_hook_current(&scope->stats))
        return false;
    void *item=b->policy.weapon_item(weapon);
    return item==scope->item && b->kind(item,LOP_KIND_WEAPON_ITEM) &&
        mgt_unreal_identity(&api.ue,item)==scope->item_id &&
        lop_stat_hook_current(&scope->stats) &&
        lop_stat_lease_flags_current(scope->stats.epoch);
}
static inline bool lop_durability_scope(const LOPDurabilityBindings *bindings,void *item,
                                        LOPDurabilityScope *scope,LOPDurabilityOwner *owner) {
    if(!bindings || !bindings->kind || !bindings->policy.selected_weapon || !bindings->policy.weapon_item ||
       !bindings->policy.weapon_owner || !bindings->policy.read_point ||
       !MGT_MAILBOX_ON_GAME_THREAD() || !scope || !owner) return false;
    void *actor=mgt_unreal_player(&api.ue,mgt_unreal_world(&api.ue),api.stats.player_class);
    LOPEventOwner stat_owner;
    if(!actor || !lop_stat_hook_scope(&scope->stats,api.stats.stat_component(actor),&stat_owner) || actor!=stat_owner.player) return false;
    void *equipment=NULL,*slot=NULL;
    int32_t index=-1;
    if(!lop_durability_read_slot(actor,bindings->kind,&equipment,&slot,&index)) return false;
    uint64_t equipment_id=mgt_unreal_identity(&api.ue,equipment);
    if(!equipment_id || !lop_stat_hook_current(&scope->stats)) return false;
    void *weapon=bindings->policy.selected_weapon(actor);
    if(!weapon || !bindings->kind(weapon,LOP_KIND_WEAPON)) return false;
    uint64_t weapon_id=mgt_unreal_identity(&api.ue,weapon);
    if(!weapon_id || !lop_stat_hook_current(&scope->stats) || bindings->policy.weapon_owner(weapon)!=actor ||
       !lop_stat_hook_current(&scope->stats)) return false;
    // A nonnull caller item must be the selected actual native item. A
    // read-only observation may instead discover that current item itself.
    void *actual_item=bindings->policy.weapon_item(weapon);
    if(!actual_item || (item && actual_item!=item) ||
       !lop_stat_hook_current(&scope->stats) ||
       !bindings->kind(actual_item,LOP_KIND_WEAPON_ITEM)) return false;
    item=actual_item;
    uint64_t item_id=mgt_unreal_identity(&api.ue,item);
    if(!item_id) return false;
    scope->player=actor;scope->equipment=equipment;scope->slot_state=slot;scope->selected_index=index;
    scope->weapon=weapon;scope->item=item;
    scope->equipment_id=equipment_id;scope->weapon_id=weapon_id;scope->item_id=item_id;scope->bindings=bindings;
    if(!lop_durability_scope_current(scope)) return false;
    *owner=(LOPDurabilityOwner){actor,weapon,item,{lop_durability_scope_current,scope}};
    return true;
}

static inline void lop_durability_normal_dispatch(LOPDurabilityNormalOriginal original,const LOPDurabilityBindings *bindings,
                                                  uintptr_t image,uintptr_t lr,void *item,int32_t cost,bool can_break,
                                                  bool *consumed,void *weapon) {
    int32_t actual=cost;
    // Only the directly verified projectile caller. The generic reflected
    // wrapper is deliberately not admitted until actual runtime BP context
    // can prove the melee/guard call, not just a cooked asset or shared LR.
    if(item && image && lr>=image && lr-image==0x14d5f10 && cost>0 &&
       (atomic_load(&lop_stat_effects)&LOP_EFFECT_DURABILITY)) {
        LOPDurabilityScope scope; LOPDurabilityOwner owner;
        if(lop_durability_scope(bindings,item,&scope,&owner) &&
           lop_durability_normal_cost(&bindings->policy,true,owner,LOP_DURABILITY_PROJECTILE,item,cost,consumed,weapon)==0 &&
           lop_stat_effect_current(scope.stats.binding,LOP_EFFECT_DURABILITY)) actual=0;
    }
    original(item,actual,can_break,consumed,weapon);
}
static inline void lop_durability_abnormal_dispatch(LOPDurabilityAbnormalOriginal original,const LOPDurabilityBindings *bindings,
                                                    uintptr_t image,uintptr_t lr,void *item,int32_t cost) {
    int32_t actual=cost;
    if(item && image && lr>=image && lr-image==0x1251918 && cost>0 &&
       (atomic_load(&lop_stat_effects)&LOP_EFFECT_DURABILITY)) {
        LOPDurabilityScope scope; LOPDurabilityOwner owner;
        if(lop_durability_scope(bindings,item,&scope,&owner) &&
           lop_durability_abnormal_cost(&bindings->policy,true,owner,LOP_DURABILITY_ABNORMAL,item,cost)==0 &&
           lop_stat_effect_current(scope.stats.binding,LOP_EFFECT_DURABILITY)) actual=0;
    }
    original(item,actual);
}

// Observation is separate from the policy. A known broken weapon (zero)
// has a genuine reading but no positive sharpness to preserve. Unknown,
// stale, or unready selection leaves the weapon fields unavailable. No
// repair or native durability mutation is performed here.
typedef bool (*LOPDurabilityReadBounds)(void *,int32_t *,int32_t *);
static inline bool lop_durability_observe_with(LOPScene *scene,const LOPDurabilityBindings *bindings,
                                               LOPDurabilityReadBounds read_bounds) {
    if(!scene)return false;
    scene->combat.sharpness=scene->combat.max_sharpness=0;
    scene->combat.can_repair=scene->combat.weapon_full=false;
    LOPDurabilityScope scope;
    LOPDurabilityOwner owner;
    if(!scene->player || !read_bounds || !lop_durability_scope(bindings,NULL,&scope,&owner) ||
       owner.player!=scene->player || scope.stats.scope.world!=scene->world ||
       scope.stats.scope.data!=scene->data) return false;
    int32_t point=-1,maximum=0;
    if(!read_bounds(owner.item,&point,&maximum) || maximum<=0 || point<0 || point>maximum ||
       !lop_durability_scope_current(&scope)) return false;
    // Legacy field name can_repair is the report's "known weapon" witness.
    // It does not admit a write or an automatic repair feature.
    scene->combat.sharpness=point;
    scene->combat.max_sharpness=maximum;
    scene->combat.can_repair=true;
    scene->combat.weapon_full=point==maximum;
    return true;
}

#if defined(__arm64__) || defined(__aarch64__)
static uintptr_t lop_durability_image;
static bool lop_durability_normal_installed,lop_durability_abnormal_installed; // game thread
static inline uintptr_t lop_durability_binding_image(void) {
    // The resident's exact admitted supported image is already bound even
    // before feature installation; no separate hook or signature permission
    // is needed for a read-only selected-weapon observation.
    return resident_image && (!lop_durability_image || resident_image==lop_durability_image)
        ? resident_image:0;
}
static inline bool lop_durability_direct_hook_ready(void) {
    return !process_tainted && lop_durability_image && lop_durability_binding_image() &&
        lop_durability_normal_installed && lop_durability_abnormal_installed;
}
__attribute__((used)) static uintptr_t lop_durability_normal_resume,lop_durability_abnormal_resume;
static bool lop_durability_kind(void *object,LOPDurabilityKind kind) {
    uintptr_t rva=kind==LOP_KIND_EQUIPMENT?0x187631c:kind==LOP_KIND_WEAPON?0x19bd13c:0x18e45b0;
    uintptr_t image=lop_durability_binding_image();
    if(!object || !image) return false;
    // The equipment pointer comes from a raw reflected field: require the
    // exact current native class before weak-assign. Weapon/item are returned
    // by the pinned native getter and may be real Blueprint derivatives;
    // prove readable UObject header/class before weak/class qualification.
    if(kind==LOP_KIND_EQUIPMENT)
        return lop_structural_class(&api,object,rva);
    uintptr_t vptr=0,raw_class=0,class_header=0;
    if((uintptr_t)object>UINTPTR_MAX-0x10 ||
       !readSelf((uintptr_t)object,&vptr,sizeof vptr) || !vptr ||
       !readSelf((uintptr_t)object+0x10,&raw_class,sizeof raw_class) || !raw_class ||
       !readSelf(raw_class,&class_header,sizeof class_header) || !class_header ||
       !mgt_unreal_identity(&api.ue,object)) return false;
    void *actual=api.ue.get_class(object);
    void *expected=((void *(*)(void))(image+rva))();
    return (uintptr_t)actual==raw_class && expected && api.ue.is_child(actual,expected);
}
static void *lop_durability_selected(void *player) {
    void *equipment=NULL,*slot=NULL,*base_owner=NULL;
    int32_t index=-1;
    uint32_t flags=0;
    uintptr_t image=lop_durability_binding_image();
    if(!image || !lop_durability_read_slot(player,lop_durability_kind,&equipment,&slot,&index) ||
       !readSelf((uintptr_t)equipment+LOP_STAT_COMPONENT_FLAGS_OFFSET,&flags,sizeof flags) ||
       !readSelf((uintptr_t)equipment+LOP_STAT_COMPONENT_OWNER_OFFSET,&base_owner,sizeof base_owner) ||
       (flags&((1u<<24)|(1u<<25)))!=(1u<<24) || base_owner!=player) return NULL;
    // The nil-safe native getter independently confirms the exact same
    // component; no fallback equipment or unready slot is admitted.
    void *native_equipment=((void *(*)(void *))(image+0x1330d0c))(player);
    return native_equipment==equipment?api.combat.selected_weapon(player):NULL;
}
static void *lop_durability_item(void *weapon) {return api.combat.weapon_item(weapon);}
static void *lop_durability_weapon_owner(void *weapon) {
    uintptr_t image=lop_durability_binding_image();
    return image?((void *(*)(void *))(image+0x150af24))(weapon):NULL;
}
static bool lop_durability_read_bounds(void *item,int32_t *point,int32_t *maximum) {
    if(!item || !point || !maximum || (uintptr_t)item>UINTPTR_MAX-LOP_WEAPON_ITEM_SHARPNESS_OFFSET ||
       !readSelf((uintptr_t)item+LOP_WEAPON_ITEM_SHARPNESS_OFFSET,point,sizeof *point) || *point<0)
        return false;
    *maximum=api.combat.weapon_capacity(item,true,0,true);
    return *maximum>0 && *point<=*maximum;
}
static bool lop_durability_read(void *item,int32_t *point) {
    int32_t maximum=0;
    return lop_durability_read_bounds(item,point,&maximum) && *point>0;
}
static const LOPDurabilityBindings lop_durability_bindings={
    {lop_durability_selected,lop_durability_item,lop_durability_weapon_owner,lop_durability_read},lop_durability_kind};
static inline bool lop_durability_observe(LOPScene *scene) {
    return lop_durability_observe_with(scene,&lop_durability_bindings,lop_durability_read_bounds);
}
__attribute__((used,naked,noinline)) static void lop_durability_normal_trampoline(void *item,int32_t cost,bool can_break,bool *consumed,void *weapon) {
    __asm__ volatile(".long 0xd10143ff\n" ".long 0xa9015ff8\n" ".long 0xa90257f6\n" ".long 0xa9034ff4\n"
                     "adrp x16, _lop_durability_normal_resume@PAGE\n" "ldr x16, [x16, _lop_durability_normal_resume@PAGEOFF]\n" "br x16\n");
}
__attribute__((used,naked,noinline)) static void lop_durability_abnormal_trampoline(void *item,int32_t cost) {
    __asm__ volatile(".long 0xa9be4ff4\n" ".long 0xa9017bfd\n" ".long 0x910043fd\n" ".long 0xaa0103f4\n"
                     "adrp x16, _lop_durability_abnormal_resume@PAGE\n" "ldr x16, [x16, _lop_durability_abnormal_resume@PAGEOFF]\n" "br x16\n");
}
__attribute__((used,noinline)) static void lop_durability_normal_entry(void *item,int32_t cost,bool can_break,bool *consumed,void *weapon) {
    lop_durability_normal_dispatch(lop_durability_normal_trampoline,&lop_durability_bindings,lop_durability_image,
        (uintptr_t)__builtin_return_address(0),item,cost,can_break,consumed,weapon);
}
__attribute__((used,noinline)) static void lop_durability_abnormal_entry(void *item,int32_t cost) {
    lop_durability_abnormal_dispatch(lop_durability_abnormal_trampoline,&lop_durability_bindings,lop_durability_image,
        (uintptr_t)__builtin_return_address(0),item,cost);
}
// The two direct native entries qualify only the positively identified
// projectile and abnormal routes. Generic reflected melee/guard remains
// passthrough until its runtime caller context is independently proven.
__attribute__((used)) static int lop_install_durability_direct_entries(uintptr_t image,uint64_t deadline) {
    if(!MGT_MAILBOX_ON_GAME_THREAD() || !image || image>UINTPTR_MAX-0x19bd13c ||
       (lop_durability_image && lop_durability_image!=image)) return INSTALL_FAILURE;
    uint32_t normal,abnormal;
    if(!readSelf(image+0x14d5f0c,&normal,sizeof normal)||normal!=UINT32_C(0x97fa7c79)||
       !readSelf(image+0x1251914,&abnormal,sizeof abnormal)||abnormal!=UINT32_C(0x94048ef2)) return INSTALL_RESTART_REQUIRED;
    lop_durability_image=image;
    const uint32_t nwords[]={0xd10143ff,0xa9015ff8,0xa90257f6,0xa9034ff4};
    const uint32_t awords[]={0xa9be4ff4,0xa9017bfd,0x910043fd,0xaa0103f4};
    uint8_t original[16],expected[16],observed[16];
    if(!lop_durability_normal_installed) {
        memcpy(original,nwords,sizeof original);
        int result=lop_install_pinned_entry(image+0x13750f0,original,(uintptr_t)lop_durability_normal_entry,&lop_durability_normal_resume,deadline);
        if(result) return result;
        lop_durability_normal_installed=true;
    } else {
        mgtArm64AbsoluteJump(expected,(uintptr_t)lop_durability_normal_entry);
        if(!readSelf(image+0x13750f0,observed,sizeof observed)||memcmp(expected,observed,sizeof observed))return INSTALL_RESTART_REQUIRED;
    }
    if(!lop_durability_abnormal_installed) {
        memcpy(original,awords,sizeof original);
        int result=lop_install_pinned_entry(image+0x13754dc,original,(uintptr_t)lop_durability_abnormal_entry,&lop_durability_abnormal_resume,deadline);
        if(result) return result;
        lop_durability_abnormal_installed=true;
    } else {
        mgtArm64AbsoluteJump(expected,(uintptr_t)lop_durability_abnormal_entry);
        if(!readSelf(image+0x13754dc,observed,sizeof observed)||memcmp(expected,observed,sizeof observed))return INSTALL_RESTART_REQUIRED;
    }
    return 0;
}
#else
static inline bool lop_durability_direct_hook_ready(void) {return false;}
static inline bool lop_durability_observe(LOPScene *scene) {(void)scene;return false;}
#endif
#endif
