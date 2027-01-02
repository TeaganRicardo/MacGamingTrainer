#ifndef MGT_LOP_DURABILITY_HOOKS_H
#define MGT_LOP_DURABILITY_HOOKS_H
#include "LiesOfPDurabilityPolicy.h"
#include <string.h>

// Actual stock BP_HitProcComponent ExecuteUbergraph has precisely two
// ConsumeSharpness EX_FinalFunction calls: attacker cost / true / local
// consumed / Cached_BP_HitProcContext.Attacker_Weapon, and victim cost /
// true / its separate local consumed / NoObject. Runtime FFieldPath and
// function references deserialize to pointers; qualify actual loaded
// script shape, never reinterpret a cooked file offset as executable code.
typedef struct {
    uintptr_t function,attacker_cost,victim_cost,attacker_out,victim_out,cached_context,attacker_weapon;
} LOPDurabilityBPProperties;
static inline uintptr_t lop_durability_bp_pointer(const uint8_t *bytes,size_t at) {
    uintptr_t result=0;memcpy(&result,bytes+at,sizeof result);return result;
}
static inline LOPDurabilityAdmission lop_durability_bp_shape(const uint8_t *b,size_t n,LOPDurabilityBPProperties p) {
    if(!b||n<30||sizeof(uintptr_t)!=8||!p.function||!p.attacker_cost||!p.victim_cost||
       !p.attacker_out||!p.victim_out||p.attacker_cost==p.victim_cost||p.attacker_out==p.victim_out||
       b[0]!=0x1c||lop_durability_bp_pointer(b,1)!=p.function||b[9]!=0x00||
       b[18]!=0x27||b[19]!=0x00)return LOP_DURABILITY_UNVERIFIED;
    uintptr_t cost=lop_durability_bp_pointer(b,10),out=lop_durability_bp_pointer(b,20);
    if(cost==p.victim_cost&&out==p.victim_out&&b[28]==0x2a&&b[29]==0x16)
        return LOP_DURABILITY_MELEE_VICTIM;
    if(n<60||cost!=p.attacker_cost||out!=p.attacker_out||!p.cached_context||!p.attacker_weapon||
       b[28]!=0x19||b[29]!=0x01||lop_durability_bp_pointer(b,30)!=p.cached_context||
       lop_durability_bp_pointer(b,42)!=p.attacker_weapon||b[50]!=0x01||
       lop_durability_bp_pointer(b,51)!=p.attacker_weapon||b[59]!=0x16)return LOP_DURABILITY_UNVERIFIED;
    uint32_t skip=0;memcpy(&skip,b+38,4);
    return skip==9?LOP_DURABILITY_MELEE_ATTACKER:LOP_DURABILITY_UNVERIFIED;
}
// Both actual stock local bool descriptors use native byte storage.
// FBoolProperty::Serialize+0x158..168 sets FieldSize/ByteOffset/
// ByteMask/FieldMask = 1/0/1/0xff. A packed third-party field cannot
// inherit the original native bool& address admission.
static inline bool lop_durability_bp_native_bool(const uint8_t bytes[4]) {
    return bytes&&bytes[0]==1&&bytes[1]==0&&bytes[2]==1&&bytes[3]==0xff;
}
static inline bool lop_durability_bp_arguments(LOPDurabilityAdmission role,int32_t expected,int32_t actual,
    bool can_break,const void *expected_out,const void *out,const void *selected,const void *weapon) {
    return expected>0&&expected==actual&&can_break&&expected_out&&out==expected_out&&selected&&
        ((role==LOP_DURABILITY_MELEE_ATTACKER&&weapon==selected)||
         (role==LOP_DURABILITY_MELEE_VICTIM&&!weapon));
}
static inline bool lop_durability_bp_ordinary(LOPDurabilityAdmission role,uint8_t hit_type,uint16_t processed_guard) {
    if(role==LOP_DURABILITY_MELEE_ATTACKER)
        return hit_type==1||hit_type==7||hit_type==8||hit_type==9;
    if(role!=LOP_DURABILITY_MELEE_VICTIM||!(processed_guard&0x78u))return false;
    switch(hit_type){case 1:case 2:case 3:case 5:case 7:case 8:case 9:case 13:return true;default:return false;}
}
#if !defined(MGT_LOP_DURABILITY_BP_FIXTURE)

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

#if defined(__arm64__) || defined(__aarch64__)
static bool lop_durability_bp_preserve(void *item,int32_t cost,bool can_break,bool *consumed,void *weapon);
#else
static inline bool lop_durability_bp_preserve(void *item,int32_t cost,bool can_break,bool *consumed,void *weapon) {
    (void)item;(void)cost;(void)can_break;(void)consumed;(void)weapon;return false;
}
#endif
static inline void lop_durability_normal_dispatch(LOPDurabilityNormalOriginal original,const LOPDurabilityBindings *bindings,
                                                  uintptr_t image,uintptr_t lr,void *item,int32_t cost,bool can_break,
                                                  bool *consumed,void *weapon) {
    int32_t actual=cost;
    // Existing direct projectile admission is unchanged. The reflected
    // common LR alone never qualifies; only the exact current loaded BP
    // frame witness from our own scoped original can admit a melee/guard
    // debit, with the same selected-item and final owner checks.
    if(item && image && lr>=image && lr-image==0x14d5f10 && cost>0 &&
       (atomic_load(&lop_stat_effects)&LOP_EFFECT_DURABILITY)) {
        LOPDurabilityScope scope; LOPDurabilityOwner owner;
        if(lop_durability_scope(bindings,item,&scope,&owner) &&
           lop_durability_normal_cost(&bindings->policy,true,owner,LOP_DURABILITY_PROJECTILE,item,cost,consumed,weapon)==0 &&
           lop_stat_effect_current(scope.stats.binding,LOP_EFFECT_DURABILITY)) actual=0;
    } else if(item&&image&&lr>=image&&lr-image==0x18e3ce8&&cost>0&&
        (atomic_load(&lop_stat_effects)&LOP_EFFECT_DURABILITY)&&
        lop_durability_bp_preserve(item,cost,can_break,consumed,weapon)) actual=0;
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
// stale, or unready selection leaves the weapon fields unavailable.
typedef bool (*LOPDurabilityReadBounds)(void *,int32_t *,int32_t *);
static inline bool lop_durability_sample(const LOPScene *scene,const LOPDurabilityBindings *bindings,
                                         LOPDurabilityReadBounds read_bounds,LOPDurabilityScope *scope,
                                         LOPDurabilityOwner *owner,int32_t *point,int32_t *maximum) {
    return scene->player && read_bounds && lop_durability_scope(bindings,NULL,scope,owner) &&
        owner->player==scene->player && scope->stats.scope.world==scene->world &&
        scope->stats.scope.data==scene->data &&
        read_bounds(owner->item,point,maximum) && *maximum>0 && *point>=0 && *point<=*maximum &&
        lop_durability_scope_current(scope);
}
static inline void lop_durability_report(LOPScene *scene,const LOPDurabilityScope *scope,int32_t point,int32_t maximum) {
    scene->combat.sharpness=point;
    scene->combat.max_sharpness=maximum;
    scene->combat.weapon_owner=scope->item_id;
    scene->combat.can_repair=true;
    scene->combat.weapon_full=point==maximum;
}
static inline bool lop_durability_observe_with(LOPScene *scene,const LOPDurabilityBindings *bindings,
                                               LOPDurabilityReadBounds read_bounds) {
    if(!scene)return false;
    scene->combat.sharpness=scene->combat.max_sharpness=0;
    scene->combat.weapon_owner=0;
    scene->combat.can_repair=scene->combat.weapon_full=false;
    LOPDurabilityScope scope;
    LOPDurabilityOwner owner;
    int32_t point=-1,maximum=0;
    if(!lop_durability_sample(scene,bindings,read_bounds,&scope,&owner,&point,&maximum)) return false;
    // Legacy field name can_repair is the report's "known weapon" witness.
    // It does not admit a write or an automatic repair feature.
    lop_durability_report(scene,&scope,point,maximum);
    return true;
}
// Store the selected weapon's points with the game's own setter, which also
// refreshes the sharpness zone and the HUD. Zero carries the game's separate
// broken state: never write it or edit a broken weapon.
static inline int lop_durability_store(LOPScene *scene,LOPDurabilityScope *scope,LOPDurabilityReadBounds read_bounds,
                                       int32_t point,int32_t maximum) {
    int32_t after=-1,capacity=0;
    if(!lop_durability_scope_current(scope))return LOP_CHANGED;
    api.combat.set_sharpness(scope->item,point,false);
    if(!lop_durability_scope_current(scope) || !read_bounds(scope->item,&after,&capacity) || after!=point ||
       capacity!=maximum || !lop_durability_scope_current(scope)) return LOP_UNCONFIRMED;
    lop_durability_report(scene,scope,point,maximum);
    return 0;
}
static inline int lop_durability_set_with(LOPScene *scene,const LOPDurabilityBindings *bindings,
                                          LOPDurabilityReadBounds read_bounds,uint64_t expected,int32_t desired) {
    LOPDurabilityScope scope;
    LOPDurabilityOwner owner;
    int32_t point=-1,maximum=0;
    if(!lop_durability_sample(scene,bindings,read_bounds,&scope,&owner,&point,&maximum))return LOP_NOT_READY;
    if(scope.item_id!=expected)return LOP_CHANGED;
    if(!point)return LOP_NOT_READY;
    if(desired<1 || desired>maximum) return LOP_INVALID;
    if(desired!=point)return lop_durability_store(scene,&scope,read_bounds,desired,maximum);
    lop_durability_report(scene,&scope,point,maximum);
    return 0;
}
// A weapon's maximum is its own zones times the player's second stat 83, each
// zone truncated. Only that stat can be edited, so every weapon follows it.
enum { LOP_STAT_SHARPNESS = 83 };
static inline bool lop_durability_maximum_read(void *item,int32_t *reading) {
    *reading=api.combat.weapon_capacity(item,true,0,true);
    return true;
}
static inline int lop_durability_set_maximum_with(LOPScene *scene,const LOPDurabilityBindings *bindings,
                                                  LOPDurabilityReadBounds read_bounds,uint64_t expected,int32_t desired) {
    LOPDurabilityScope scope;
    LOPDurabilityOwner owner;
    int32_t point=-1,maximum=0;
    bool attempted=false;
    if(!lop_durability_sample(scene,bindings,read_bounds,&scope,&owner,&point,&maximum))return LOP_NOT_READY;
    if(scope.item_id!=expected)return LOP_CHANGED;
    if(!point)return LOP_NOT_READY;
    LOPStatBuff buff={.api=&api.stats,.owner=scope.stats.scope.stat_owner,.stat=LOP_STAT_SHARPNESS,
        .read=lop_durability_maximum_read,.context=owner.item,.fence=owner.current};
    const LOPMaximumResult result=lop_buff_settle(&buff,desired,&attempted);
    if(result==LOP_MAX_UNREPRESENTABLE) {
        int32_t restored=-1,capacity=0;
        if(!lop_durability_scope_current(&scope) || !read_bounds(owner.item,&restored,&capacity) ||
           restored!=point || capacity!=maximum || !lop_durability_scope_current(&scope)) return LOP_UNCONFIRMED;
    }
    if(result!=LOP_MAX_EXACT) return lop_maximum_status(result);
    if(!buff.amount) {lop_durability_report(scene,&scope,point,maximum);return 0;}
    if(!lop_buff_announce(&buff,desired)) return LOP_UNCONFIRMED;
    const int status=lop_durability_store(scene,&scope,read_bounds,point<desired?point:desired,desired);
    return status==LOP_CHANGED?LOP_UNCONFIRMED:status;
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
    // exact stock generated equipment, native ancestry, and current owner.
    // Weapon/item are returned by the pinned native getter and may be real Blueprint derivatives;
    // prove readable UObject header/class before weak/class qualification.
    if(kind==LOP_KIND_EQUIPMENT) {
        void *player=mgt_unreal_player(&api.ue,mgt_unreal_world(&api.ue),api.stats.player_class);
        return lop_stock_equipment(player,object);
    }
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
static inline int lop_durability_set(LOPScene *scene,uint64_t expected,int32_t desired) {
    return lop_durability_set_with(scene,&lop_durability_bindings,lop_durability_read_bounds,expected,desired);
}
static inline int lop_durability_set_maximum(LOPScene *scene,uint64_t expected,int32_t desired) {
    return lop_durability_set_maximum_with(scene,&lop_durability_bindings,lop_durability_read_bounds,expected,desired);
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
// The two direct native entries keep their independent partial
// qualification; a separate optional stock BP adapter below admits only
// its positively proven ordinary melee/guard call shapes.
__attribute__((used)) static int lop_install_durability_direct_entries(uintptr_t image,uint64_t deadline) {
    if(!MGT_MAILBOX_ON_GAME_THREAD() || !image || image>UINTPTR_MAX-0x19bd13c ||
       (lop_durability_image && lop_durability_image!=image)) return INSTALL_FAILURE;
    uint32_t normal,abnormal;
    if(!readSelf(image+0x14d5f0c,&normal,sizeof normal)||normal!=UINT32_C(0x97fa7c79)||
       !readSelf(image+0x1251914,&abnormal,sizeof abnormal)||abnormal!=UINT32_C(0x94048ef2)) return INSTALL_RESTART_REQUIRED;
    lop_durability_image=image;
    const uint32_t nwords[]={0xd10143ff,0xa9015ff8,0xa90257f6,0xa9034ff4};
    const uint32_t awords[]={0xa9be4ff4,0xa9017bfd,0x910043fd,0xaa0103f4};
    int result=lop_install_or_verify_entry(image+0x13750f0,nwords,(uintptr_t)lop_durability_normal_entry,
        &lop_durability_normal_resume,lop_durability_normal_installed,deadline);
    if(result) return result;
    lop_durability_normal_installed=true;
    result=lop_install_or_verify_entry(image+0x13754dc,awords,(uintptr_t)lop_durability_abnormal_entry,
        &lop_durability_abnormal_resume,lop_durability_abnormal_installed,deadline);
    if(!result) lop_durability_abnormal_installed=true;
    return result;
}
// Loaded native graph provenance and live current UE ownership. We
// preserve the original exec parser and original debit/out parameter; no
// bytecode modification, broad reflected admission, or item repair.
typedef struct { uintptr_t data;int32_t count,capacity; } LOPDurabilityBPArray;
typedef struct {
    LOPDurabilityScope selection;LOPDurabilityOwner owner;
    void *frame,*node,*function,*component,*context,*other,*locals;
    void *cost_property,*out_property,*cached_property;
    uintptr_t code,code_end;int32_t cost;bool *out;
    LOPDurabilityBPArray script;
    uint8_t shape[60];
    uint64_t node_id,function_id,component_id,context_id,other_id,local_component_id;
    void *local_component;
    int32_t cached_offset;
    LOPDurabilityAdmission role;
    bool used;
} LOPDurabilityBPWitness;
static bool lop_durability_bp_installed;
static LOPDurabilityBPWitness *lop_durability_bp_context; // UE game-thread nested synchronous frame only
__attribute__((used)) static uintptr_t lop_durability_bp_resume;
static inline bool lop_durability_bp_hook_ready(void) {
    return lop_durability_direct_hook_ready()&&lop_durability_bp_installed;
}
#include "Unreal/NativeField.h"
static bool lop_durability_bp_name(uint64_t *out,const char *name) {
    *out=0;
    if(!lop_durability_image)return false;
    ((void (*)(uint64_t*,const char*,uint32_t))(lop_durability_image+0x1c40c60))(out,name,0);
    return *out!=0;
}
static bool lop_durability_bp_child(void *object,uintptr_t cls) {
    uintptr_t header=0,raw_class=0,class_header=0;
    if(!lop_read_span(object,0,&header,sizeof header)||!header||
       !lop_read_span(object,0x10,&raw_class,sizeof raw_class)||!raw_class||
       !lop_read_span((void*)raw_class,0,&class_header,sizeof class_header)||!class_header||
       !mgt_unreal_identity(&api.ue,object))return false;
    void *actual=api.ue.get_class(object),*base=((void *(*)(void))(lop_durability_image+cls))();
    return actual==(void*)raw_class&&base&&api.ue.is_child(actual,base);
}
static bool lop_durability_bp_generated(void *object,uintptr_t base,const char *class_name,const char *package_name) {
    if(!lop_durability_bp_child(object,base))return false;
    void *cls=api.ue.get_class(object),*package=NULL;
    uint64_t actual_class=0,actual_package=0,expected_class=0,expected_package=0;
    return lop_structural_class(&api,cls,0x3eec63c)&&
        lop_read_span(cls,0x18,&actual_class,sizeof actual_class)&&
        lop_read_span(cls,0x20,&package,sizeof package)&&lop_structural_class(&api,package,0x1db7550)&&
        lop_read_span(package,0x18,&actual_package,sizeof actual_package)&&
        lop_durability_bp_name(&expected_class,class_name)&&lop_durability_bp_name(&expected_package,package_name)&&
        actual_class==expected_class&&actual_package==expected_package;
}
static bool lop_durability_bp_identity(void *object,uint64_t identity) {
    MGTUnrealWeakObject weak={(int32_t)(uint32_t)identity,(int32_t)(identity>>32)};
    return object&&identity&&weak.index>=0&&weak.serial>0&&api.ue.weak_get(&weak)==object;
}
static void *lop_durability_bp_property(void *structure,const char *property,uintptr_t field_class,
                                      int32_t bytes,int32_t *offset) {
    uint64_t name=0;
    if(!structure||!offset||!lop_durability_bp_name(&name,property))return NULL;
    void *field=((void *(*)(void*,uint64_t))(lop_durability_image+0x1dbc604))(structure,name);
    void *actual_class=NULL;int32_t size=0,dimensions=0,at=-1,properties=0;
    if(!field||!lop_read_span(field,8,&actual_class,sizeof actual_class)||
       actual_class!=((void *(*)(void))(lop_durability_image+field_class))()||
       !lop_read_span(field,0x34,&dimensions,4)||dimensions!=1||
       !lop_read_span(field,0x38,&size,4)||size!=bytes||
       !lop_read_span(field,0x4c,&at,4)||at<0||
       !lop_read_span(structure,0x58,&properties,4)||properties<=0||properties>1048576||at>properties-size||
       ((void *(*)(void*))(lop_durability_image+0x1d6f46c))(field)!=structure)return NULL;
    *offset=at;return field;
}
static bool lop_durability_bp_bool(void *field) {
    uint8_t shape[4];
    return lop_read_span(field,0x78,shape,sizeof shape)&&lop_durability_bp_native_bool(shape);
}
static bool lop_durability_bp_role_context(LOPDurabilityBPWitness *w) {
    void *ctx=NULL,*cached=NULL,*outer=NULL,*attacker=NULL,*victim=NULL,*attacker_comp=NULL,*victim_comp=NULL,*weapon=NULL;
    void *component_owner=NULL;uint32_t component_flags=0;uint64_t skill=0,row_skill=0;
    const void *row=NULL;uint8_t hit_type=0;uint16_t guard=0;
    if(!lop_durability_scope_current(&w->selection)||!lop_durability_bp_identity(w->component,w->component_id)||
       !lop_durability_bp_identity(w->context,w->context_id)||!lop_durability_bp_identity(w->other,w->other_id)||
       !lop_read_span(w->component,0x128,&ctx,sizeof ctx)||ctx!=w->context||
       !lop_read_span(w->component,(size_t)w->cached_offset,&cached,sizeof cached)||cached!=ctx||
       !lop_durability_bp_generated(ctx,0x18cdc44,"BP_HitProcContext_C","/Game/Blueprints/BP_HitProcContext")||
       !lop_read_span(ctx,0x20,&outer,sizeof outer)||outer!=w->component||
       !lop_read_span(ctx,0x28,&attacker,sizeof attacker)||
       !lop_read_span(ctx,0x30,&victim,sizeof victim)||
       !lop_read_span(ctx,0x2e8,&attacker_comp,sizeof attacker_comp)||
       !lop_read_span(ctx,0x310,&victim_comp,sizeof victim_comp)||
       !lop_read_span(w->component,LOP_STAT_COMPONENT_OWNER_OFFSET,&component_owner,sizeof component_owner)||
       !lop_read_span(w->component,LOP_STAT_COMPONENT_FLAGS_OFFSET,&component_flags,sizeof component_flags)||
       (component_flags&((1u<<24)|(1u<<25)))!=(1u<<24))return false;
    bool local_attacker=w->role==LOP_DURABILITY_MELEE_ATTACKER;
    void *local=local_attacker?attacker:victim,*other=local_attacker?victim:attacker;
    void *local_comp=local_attacker?attacker_comp:victim_comp,*local_component_owner=NULL;
    uint32_t local_component_flags=0;
    if(local!=w->owner.player||other!=w->other||local==other||
       local_comp!=w->local_component||!lop_durability_bp_identity(local_comp,w->local_component_id)||
       !lop_durability_bp_generated(local_comp,0x18cc174,"BP_HitProcComponent_C","/Game/Blueprints/BP_HitProcComponent")||
       !lop_read_span(local_comp,LOP_STAT_COMPONENT_OWNER_OFFSET,&local_component_owner,sizeof local_component_owner)||
       local_component_owner!=local||
       !lop_read_span(local_comp,LOP_STAT_COMPONENT_FLAGS_OFFSET,&local_component_flags,sizeof local_component_flags)||
       (local_component_flags&((1u<<24)|(1u<<25)))!=(1u<<24)||
       !((component_owner==attacker&&w->component==attacker_comp)||(component_owner==victim&&w->component==victim_comp))||
       !lop_durability_bp_child(other,0x192079c)|| // actual hostile NPC, not a generic script or volume
       ((void *(*)(void*))(lop_durability_image+0x35edecc))(other)!=w->selection.stats.scope.world||
       !((bool (*)(void*,void*))(lop_durability_image+0x1322948))(local,other)||
       ((void *(*)(void*))(lop_durability_image+0x13020cc))(component_owner)!=w->component||
       ((void *(*)(void*))(lop_durability_image+0x13020cc))(local)!=local_comp||
       !lop_read_span(ctx,local_attacker?0x308:0x330,&weapon,sizeof weapon)||weapon!=w->owner.weapon||
       !lop_read_span(ctx,0x2d8,&skill,sizeof skill)||!skill||
       !lop_read_span(ctx,0x2e0,&row,sizeof row)||!row||
       !lop_read_span(row,0x28,&row_skill,sizeof row_skill)||row_skill!=skill||
       !lop_read_span(row,0x30,&hit_type,sizeof hit_type)||
       !lop_read_span(ctx,0x800,&guard,sizeof guard)||!lop_durability_bp_ordinary(w->role,hit_type,guard))return false;
    return lop_durability_scope_current(&w->selection)&&lop_durability_bp_identity(ctx,w->context_id)&&
        lop_durability_bp_identity(other,w->other_id)&&lop_durability_bp_identity(w->component,w->component_id)&&
        lop_durability_bp_identity(local_comp,w->local_component_id);
}
static bool lop_durability_bp_frame(LOPDurabilityBPWitness *w,bool final) {
    void *node=NULL,*object=NULL,*function=NULL,*locals=NULL,*native_fn=NULL;uintptr_t code=0;
    LOPDurabilityBPArray script={0};uint8_t shape[60];
    if(!lop_durability_bp_identity(w->node,w->node_id)||!lop_durability_bp_identity(w->component,w->component_id)||
       !lop_durability_bp_identity(w->function,w->function_id)||
       !lop_read_span(w->frame,0x10,&node,sizeof node)||node!=w->node||
       !lop_read_span(w->frame,0x18,&object,sizeof object)||object!=w->component||
       !lop_read_span(w->frame,0x20,&code,sizeof code)||code!=(final?w->code_end:w->code)||
       !lop_read_span(w->frame,0x28,&locals,sizeof locals)||locals!=w->locals||
       !lop_read_span(w->frame,0x88,&function,sizeof function)||function!=w->function||
       !lop_read_span(function,0xd8,&native_fn,sizeof native_fn)||native_fn!=(void*)(lop_durability_image+0x18e3b74)||
       !lop_read_span(node,0x60,&script,sizeof script)||!script.data||
       memcmp(&script,&w->script,sizeof script)||script.count<=0||script.count>4194304||
       script.capacity<script.count||script.capacity>4194304||
       w->code<script.data||w->code-script.data<9||w->code-script.data>(uintptr_t)script.count||
       (uintptr_t)script.count-(w->code-script.data)<51||w->code_end<script.data||
       w->code_end-script.data>(uintptr_t)script.count||
       !lop_read_span((void*)(w->code-9),0,shape,sizeof shape)||memcmp(shape,w->shape,sizeof shape))return false;
    int32_t cost=0,out_at=-1;
    return lop_durability_bp_bool(w->out_property)&&
        lop_read_span(w->out_property,0x4c,&out_at,4)&&out_at>=0&&
        (uintptr_t)w->locals<=UINTPTR_MAX-(uintptr_t)out_at&&
        (bool*)((uintptr_t)w->locals+(uintptr_t)out_at)==w->out&&
        lop_read_span(w->cost_property,0x4c,&cost,4)&&cost>=0&&
        lop_read_span(w->locals,(size_t)cost,&cost,4)&&cost==w->cost;
}
static bool lop_durability_bp_capture(void *item,void *frame,LOPDurabilityBPWitness *w) {
    if(!item||!frame||!lop_durability_bp_hook_ready()||!(atomic_load(&lop_stat_effects)&LOP_EFFECT_DURABILITY))return false;
    *w=(LOPDurabilityBPWitness){.frame=frame};
    if(!lop_durability_scope(&lop_durability_bindings,item,&w->selection,&w->owner))return false;
    void *component=NULL,*node=NULL,*function=NULL,*locals=NULL,*outer=NULL,*context=NULL,*native_fn=NULL;
    uintptr_t code=0;uint64_t name=0;LOPDurabilityBPArray script={0};
    if(!lop_read_span(frame,0x10,&node,sizeof node)||!lop_structural_class(&api,node,0x1cf09bc)||
       !lop_read_span(frame,0x18,&component,sizeof component)||
       !lop_durability_bp_generated(component,0x18cc174,"BP_HitProcComponent_C","/Game/Blueprints/BP_HitProcComponent")||
       !lop_read_span(frame,0x20,&code,sizeof code)||!code||
       !lop_read_span(frame,0x28,&locals,sizeof locals)||!locals||
       !lop_read_span(frame,0x88,&function,sizeof function)||!lop_structural_class(&api,function,0x1cf09bc)||
       !lop_durability_bp_name(&name,"ExecuteUbergraph_BP_HitProcComponent")||
       ((void *(*)(void*,uint64_t))(lop_durability_image+0x1e02780))(component,name)!=node||
       !lop_read_span(node,0x20,&outer,sizeof outer)||outer!=api.ue.get_class(component)||
       !lop_durability_bp_name(&name,"ConsumeSharpness")||
       ((void *(*)(void*,uint64_t))(lop_durability_image+0x1e02780))(item,name)!=function||
       !lop_read_span(function,0x20,&outer,sizeof outer)||
       outer!=((void *(*)(void))(lop_durability_image+0x18e45b0))()||
       !lop_read_span(function,0xd8,&native_fn,sizeof native_fn)||native_fn!=(void*)(lop_durability_image+0x18e3b74)||
       !lop_read_span(node,0x60,&script,sizeof script)||!script.data||
       script.count<=0||script.count>4194304||script.capacity<script.count||script.capacity>4194304||
       code<script.data||code-script.data<9||code-script.data>(uintptr_t)script.count||
       (uintptr_t)script.count-(code-script.data)<51)return false;
    int32_t ai=-1,vi=-1,ao=-1,vo=-1,co=-1,wo=-1;
    void *ac=lop_durability_bp_property(node,"CallFunc_CalcConsumeWeaponSharpness_Attacker_ReturnValue",0x1dd0b10,4,&ai);
    void *vc=lop_durability_bp_property(node,"CallFunc_CalcConsumeWeaponSharpness_Victim_ReturnValue",0x1dd0b10,4,&vi);
    void *ab=lop_durability_bp_property(node,"CallFunc_ConsumeSharpness_bIsConsumed",0x1dc0a90,1,&ao);
    void *vb=lop_durability_bp_property(node,"CallFunc_ConsumeSharpness_bIsConsumed_1",0x1dc0a90,1,&vo);
    void *cache=lop_durability_bp_property(api.ue.get_class(component),"Cached_BP_HitProcContext",0x1dc4414,8,&co);
    void *context_base=((void *(*)(void))(lop_durability_image+0x18cdc44))();
    void *weapon_field=lop_durability_bp_property(context_base,"Attacker_Weapon",0x1dc4414,8,&wo);
    uint8_t shape[60];
    if(!ac||!vc||!ab||!vb||!lop_durability_bp_bool(ab)||!lop_durability_bp_bool(vb)||!cache||!weapon_field||wo!=0x308||
       !lop_read_span((void*)(code-9),0,shape,sizeof shape))return false;
    LOPDurabilityAdmission role=lop_durability_bp_shape(shape,sizeof shape,(LOPDurabilityBPProperties){
        (uintptr_t)function,(uintptr_t)ac,(uintptr_t)vc,(uintptr_t)ab,(uintptr_t)vb,(uintptr_t)cache,(uintptr_t)weapon_field});
    bool attacker=role==LOP_DURABILITY_MELEE_ATTACKER;
    if(!attacker&&role!=LOP_DURABILITY_MELEE_VICTIM)return false;
    int32_t cost_at=attacker?ai:vi,out_at=attacker?ao:vo;
    if(!lop_read_span(locals,(size_t)cost_at,&w->cost,4)||w->cost<=0||
       (uintptr_t)locals>UINTPTR_MAX-(uintptr_t)out_at||
       !lop_read_span(component,0x128,&context,sizeof context)||
       !lop_durability_bp_generated(context,0x18cdc44,"BP_HitProcContext_C","/Game/Blueprints/BP_HitProcContext"))return false;
    void *other=NULL,*local_component=NULL;
    if(!lop_read_span(context,attacker?0x30:0x28,&other,sizeof other)||!lop_durability_bp_child(other,0x192079c)||
       !lop_read_span(context,attacker?0x2e8:0x310,&local_component,sizeof local_component)||
       local_component!=((void *(*)(void*))(lop_durability_image+0x13020cc))(w->owner.player)||
       !lop_durability_bp_generated(local_component,0x18cc174,"BP_HitProcComponent_C","/Game/Blueprints/BP_HitProcComponent"))return false;
    w->node=node;w->function=function;w->component=component;w->context=context;w->other=other;w->locals=locals;
    w->local_component=local_component;w->local_component_id=mgt_unreal_identity(&api.ue,local_component);
    w->script=script;memcpy(w->shape,shape,sizeof shape);
    w->cost_property=attacker?ac:vc;w->out_property=attacker?ab:vb;w->cached_property=cache;w->cached_offset=co;
    w->code=code;w->code_end=code+(attacker?51:21);w->out=(bool*)((uintptr_t)locals+(uintptr_t)out_at);w->role=role;
    w->node_id=mgt_unreal_identity(&api.ue,node);w->function_id=mgt_unreal_identity(&api.ue,function);
    w->component_id=mgt_unreal_identity(&api.ue,component);w->context_id=mgt_unreal_identity(&api.ue,context);w->other_id=mgt_unreal_identity(&api.ue,other);
    return w->node_id&&w->function_id&&w->component_id&&w->context_id&&w->other_id&&w->local_component_id&&
        lop_durability_bp_frame(w,false)&&lop_durability_bp_role_context(w);
}
static bool lop_durability_bp_preserve(void *item,int32_t cost,bool can_break,bool *consumed,void *weapon) {
    if(!MGT_MAILBOX_ON_GAME_THREAD()||!lop_durability_bp_hook_ready())return false;
    LOPDurabilityBPWitness *w=lop_durability_bp_context;
    if(!w||w->used)return false;
    w->used=true; // one original exec frame, at most its own debit
    if(item!=w->owner.item||!lop_durability_bp_arguments(w->role,w->cost,cost,can_break,w->out,consumed,w->owner.weapon,weapon)||
       !lop_durability_bp_frame(w,true)||!lop_durability_bp_role_context(w))return false;
    return lop_durability_normal_cost(&lop_durability_bindings.policy,true,w->owner,w->role,item,cost,consumed,weapon)==0&&
        lop_durability_bp_frame(w,true)&&lop_durability_bp_role_context(w)&&
        lop_stat_effect_current(w->selection.stats.binding,LOP_EFFECT_DURABILITY);
}
__attribute__((used,naked,noinline)) static void lop_durability_bp_original(void *item,void *frame,void *result) {
    __asm__ volatile(".long 0xd10143ff\n" ".long 0xa90257f6\n" ".long 0xa9034ff4\n" ".long 0xa9047bfd\n"
        "adrp x16, _lop_durability_bp_resume@PAGE\n" "ldr x16, [x16, _lop_durability_bp_resume@PAGEOFF]\n" "br x16\n");
}
__attribute__((used,noinline)) static void lop_durability_bp_entry(void *item,void *frame,void *result) {
    if(!MGT_MAILBOX_ON_GAME_THREAD()) {lop_durability_bp_original(item,frame,result);return;}
    LOPDurabilityBPWitness current,*prior=lop_durability_bp_context;
    lop_durability_bp_context=NULL; // nested unrelated reflected call never inherits prior
    if(lop_durability_bp_capture(item,frame,&current))lop_durability_bp_context=&current;
    lop_durability_bp_original(item,frame,result);
    lop_durability_bp_context=prior;
}
__attribute__((used)) static int lop_install_durability_bp_entry(uintptr_t image,uint64_t deadline) {
    if(!MGT_MAILBOX_ON_GAME_THREAD()||!image||image!=lop_durability_image||!lop_durability_direct_hook_ready())return INSTALL_FAILURE;
    uint32_t call;
    if(!readSelf(image+0x18e3ce4,&call,sizeof call)||call!=UINT32_C(0x97ea4503))return INSTALL_RESTART_REQUIRED;
    const uint32_t words[]={0xd10143ff,0xa90257f6,0xa9034ff4,0xa9047bfd};
    int result=lop_install_or_verify_entry(image+0x18e3b74,words,(uintptr_t)lop_durability_bp_entry,
        &lop_durability_bp_resume,lop_durability_bp_installed,deadline);
    if(!result) lop_durability_bp_installed=true;
    return result;
}
#else
static inline bool lop_durability_bp_hook_ready(void) {return false;}
static inline bool lop_durability_direct_hook_ready(void) {return false;}
static inline bool lop_durability_observe(LOPScene *scene) {(void)scene;return false;}
static inline int lop_durability_set(LOPScene *scene,uint64_t expected,int32_t desired) {(void)scene;(void)expected;(void)desired;return LOP_NOT_READY;}
static inline int lop_durability_set_maximum(LOPScene *scene,uint64_t expected,int32_t desired) {(void)scene;(void)expected;(void)desired;return LOP_NOT_READY;}
#endif
#endif // !MGT_LOP_DURABILITY_BP_FIXTURE
#endif
