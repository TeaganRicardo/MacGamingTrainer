#ifndef MGT_LOP_LIGHT_DASH_HOOKS_H
#define MGT_LOP_LIGHT_DASH_HOOKS_H

#include <stdint.h>
#include <string.h>
#include <stdio.h>
#include "LiesOfPOwnerFence.h"

// Stock 1.14.0 ComboInfo c039d57e/235e29d0, FlagFilterInfo
// 502d78cb/b0a898fc, SkillInfo eb1ad846/9149d826. Every ordinary
// Dash group contains exactly 37 stock action/filter pairs for its posture.
// Never force a disabled, double-dash, get-up or unknown result.
typedef struct { uint64_t action,filter; } LOPLightDashRow;
enum { LOP_LIGHT_DASH_COUNT=37 };
typedef bool (*LOPLightDashPair)(void *,unsigned,unsigned,bool);
static inline bool lop_light_dash_exact_list(const LOPLightDashRow *actual,size_t n,
                                             const LOPLightDashRow *stock) {
    if(!actual || !stock || n!=LOP_LIGHT_DASH_COUNT)return false;
    uint64_t seen=0;
    for(size_t i=0;i<n;++i) {
        unsigned j=0;
        for(;j<n;++j)if(actual[i].action==stock[j].action && actual[i].filter==stock[j].filter)break;
        if(j==n || !actual[i].action || !actual[i].filter || (seen&(UINT64_C(1)<<j)))return false;
        seen|=UINT64_C(1)<<j;
    }
    return seen==(UINT64_C(1)<<LOP_LIGHT_DASH_COUNT)-1;
}
static inline uint64_t lop_light_dash_choose(uint64_t original,bool ordinary,
    const LOPLightDashRow *actual,size_t n,const LOPLightDashRow *stock,
    unsigned posture,LOPOwnerFence owner,LOPLightDashPair pair,void *ctx) {
    static const unsigned normal[]={0,7,14},light[]={1,8,15},heavy[]={2,9,16};
    if(!ordinary || !original || !owner.current || !pair || posture>=4 ||
       !lop_owner_current(owner) || !lop_light_dash_exact_list(actual,n,stock))return original;
    for(unsigned dir=0;dir<3;++dir) {
        bool fromHeavy=stock[heavy[dir]].action==original;
        if(!fromHeavy && stock[normal[dir]].action!=original)continue;
        // Pole lock-on rows all reference the same montage in the shipped
        // SkillInfo, so no claim of a changed light movement in this subset.
        if(posture==3 && dir==0)return original;
        return lop_owner_current(owner) && pair(ctx,posture,dir,fromHeavy) &&
            lop_owner_current(owner)?stock[light[dir]].action:original;
    }
    return original;
}
static inline bool lop_light_dash_started(uint64_t expected,uint64_t actual,bool native_success,
                                          bool playing,LOPOwnerFence owner) {
    return expected && expected==actual && native_success && playing &&
        owner.current && lop_owner_current(owner);
}

#if !defined(MGT_LOP_LIGHT_DASH_FIXTURE) && (defined(__arm64__) || defined(__aarch64__))
#define LOP_LIGHT_DASH_EFFECT (UINT32_C(1)<<20)
enum { LOP_LIGHT_DASH_SELECT_RVA=0x13da6c4, LOP_LIGHT_DASH_START_RVA=0x138ee6c };
typedef struct { uintptr_t data;int32_t count,capacity; } LOPLightDashArray;
typedef struct {
    LOPLightDashRow rows[4][LOP_LIGHT_DASH_COUNT];
    uint64_t group[4],normal_class,light_class,heavy_class,common_dash;
} LOPLightDashNames;
typedef struct {
    LOPStatHookScope stat; void *actor,*table,*act,*movement; uint64_t table_id,act_id,movement_id;
} LOPLightDashScope;
typedef struct {
    LOPEventBinding binding;
    uint64_t skill,act_id,movement_id,selection,action_id;
} LOPLightDashWitness;
static uintptr_t lop_light_dash_image;
static bool lop_light_dash_select_installed,lop_light_dash_start_installed,lop_light_dash_names_ready;
static LOPLightDashNames lop_light_dash_names;
static LOPLightDashWitness lop_light_dash_pending,lop_light_dash_observed;
static uint64_t lop_light_dash_generation;
__attribute__((used)) static uintptr_t lop_light_dash_select_resume,lop_light_dash_start_resume;
static const unsigned lop_light_dash_normal[]={0,7,14},lop_light_dash_light[]={1,8,15},lop_light_dash_heavy[]={2,9,16};
static inline bool lop_light_dash_hook_ready(void) {
    return lop_light_dash_select_installed&&lop_light_dash_start_installed&&lop_light_dash_image&&
        resident_image==lop_light_dash_image&&!process_tainted;
}
static void lop_light_dash_clear(void) {
    lop_light_dash_pending=(LOPLightDashWitness){0};lop_light_dash_observed=(LOPLightDashWitness){0};
    ++lop_light_dash_generation;
}
static bool lop_light_dash_read(const void *base,size_t offset,void *out,size_t size) {
    return base&&(uintptr_t)base<=UINTPTR_MAX-offset&&size<=UINTPTR_MAX-((uintptr_t)base+offset)&&
        readSelf((uintptr_t)base+offset,out,size);
}
static bool lop_light_dash_name(uint64_t *out,const char *name) {
    if(!lop_light_dash_image)return false;
    *out=0;
    ((void (*)(uint64_t *,const char *,uint32_t))(lop_light_dash_image+0x1c40c60))(out,name,0); // Find, no insert
    return *out!=0;
}
static bool lop_light_dash_load_names(void) {
    if(lop_light_dash_names_ready)return true;
    static const char posture[]="BOTP";
    static const char *group[]={"ActionGroup_PC_Pino_Barehand","ActionGroup_PC_Pino_Common_OneHand",
        "ActionGroup_PC_Pino_Common_TwoHand","ActionGroup_PC_Pino_Common_Pole"};
    static const char *action[]={"Dash_L_F","Dash_L_F_Light","Dash_L_F_Heavy","Dash_L_F_Disable",
        "DoubleDash_F","DoubleDash_F","DoubleDash_F_Heavy",
        "Dash_C_F","Dash_C_F_Light","Dash_C_F_Heavy","Dash_C_F_Disable",
        "DoubleDash_F","DoubleDash_F","DoubleDash_F_Heavy",
        "Dash_B","Dash_B_Light","Dash_B_Heavy","Dash_B_Disable","DoubleDash_B","DoubleDash_B","DoubleDash_B_Heavy",
        "GetUpDash_F","GetUpDash_F_Light","GetUpDash_F_Heavy","GetUpDash_F_Heavy",
        "GetUpDash_B","GetUpDash_B_Light","GetUpDash_B_Heavy","GetUpDash_B_Heavy",
        "GetUpDash_F","GetUpDash_F_Light","GetUpDash_F_Heavy","GetUpDash_F_Heavy",
        "GetUpDash_B","GetUpDash_B_Light","GetUpDash_B_Heavy","GetUpDash_B_Heavy"};
    static const char *filter[]={"LockOnDash","LockOnDash_Light","LockOnDash_Heavy","LockOnDash_Disable",
        "LockOnDoubleDash","LockOnDoubleDash_Light","LockOnDoubleDash_Heavy",
        "LockOffDash","LockOffDash_Light","LockOffDash_Heavy","LockOffDash_Disable",
        "LockOffDoubleDash","LockOffDoubleDash_Light","LockOffDoubleDash_Heavy",
        "BackDash","BackDash_Light","BackDash_Heavy","BackDash_Disable","BackDoubleDash","BackDoubleDash_Light","BackDoubleDash_Heavy",
        "BackGetUpDash_F","BackGetUpDash_F_Light","BackGetUpDash_F_Heavy","BackGetUpDash_F_Disable",
        "BackGetUpDash_B","BackGetUpDash_B_Light","BackGetUpDash_B_Heavy","BackGetUpDash_B_Disable",
        "GetUpDash_F","GetUpDash_F_Light","GetUpDash_F_Heavy","GetUpDash_F_Disable",
        "GetUpDash_B","GetUpDash_B_Light","GetUpDash_B_Heavy","GetUpDash_B_Disable"};
    LOPLightDashNames names={0};
    uint64_t filters[LOP_LIGHT_DASH_COUNT];
    for(unsigned i=0;i<LOP_LIGHT_DASH_COUNT;++i)if(!lop_light_dash_name(&filters[i],filter[i]))return false;
    for(unsigned p=0;p<4;++p) {
        if(!lop_light_dash_name(&names.group[p],group[p]))return false;
        for(unsigned i=0;i<LOP_LIGHT_DASH_COUNT;++i) {
            char text[64];
            int len=snprintf(text,sizeof text,"%c_C_%s",posture[p],action[i]);
            if(len<0||(size_t)len>=sizeof text||!lop_light_dash_name(&names.rows[p][i].action,text))return false;
            names.rows[p][i].filter=filters[i];
        }
    }
    if(!lop_light_dash_name(&names.normal_class,"LockOnDash")||!lop_light_dash_name(&names.light_class,"LockOnDash_Light")||
       !lop_light_dash_name(&names.heavy_class,"LockOnDash_Heavy")||!lop_light_dash_name(&names.common_dash,"NormalDash"))return false;
    lop_light_dash_names=names;lop_light_dash_names_ready=true;return true;
}
static bool lop_light_dash_child(void *object,uintptr_t base_class) {
    uintptr_t raw_class=0,header=0;
    if(!lop_light_dash_read(object,0,&header,sizeof header)||!header||
       !lop_light_dash_read(object,0x10,&raw_class,sizeof raw_class)||!raw_class||
       !lop_light_dash_read((void*)raw_class,0,&header,sizeof header)||!header||
       !mgt_unreal_identity(&api.ue,object))return false;
    void *cls=api.ue.get_class(object);
    void *base=((void *(*)(void))(lop_light_dash_image+base_class))();
    return cls==(void*)raw_class&&base&&api.ue.is_child(cls,base);
}
static bool lop_light_dash_component(void *actor,void *component,uintptr_t cls,uint64_t *id) {
    void *owner=NULL;uint32_t flags=0;
    if(!(cls==0x17ea3c8?lop_stock_act_manager(actor,component):lop_structural_class(&api,component,cls))||
       !lop_light_dash_read(component,LOP_STAT_COMPONENT_OWNER_OFFSET,&owner,sizeof owner)||owner!=actor||
       !lop_light_dash_read(component,LOP_STAT_COMPONENT_FLAGS_OFFSET,&flags,sizeof flags)||
       (flags&((1u<<24)|(1u<<25)))!=(1u<<24))return false;
    *id=mgt_unreal_identity(&api.ue,component);return *id!=0;
}
static bool lop_light_dash_components(void *actor,LOPLightDashScope *s) {
    uintptr_t image=lop_light_dash_image;
    s->act=((void *(*)(void *))(image+0x12eec20))(actor);
    s->movement=((void *(*)(void *))(image+0x1301cc4))(actor);
    return lop_light_dash_component(actor,s->act,0x17ea3c8,&s->act_id)&&
        lop_light_dash_component(actor,s->movement,0x182befc,&s->movement_id);
}
static void *lop_light_dash_resolve(uint64_t identity) {
    MGTUnrealWeakObject weak={(int32_t)(uint32_t)identity,(int32_t)(identity>>32)};
    return identity&&weak.index>=0&&weak.serial>0?api.ue.weak_get(&weak):NULL;
}
static bool lop_light_dash_current(void *raw) {
    LOPLightDashScope *s=raw,next=*s;
    if(!lop_stat_hook_current(&s->stat)||!(atomic_load(&lop_stat_effects)&LOP_LIGHT_DASH_EFFECT)||
        !lop_light_dash_components(s->actor,&next)||next.act!=s->act||next.act_id!=s->act_id||
        next.movement!=s->movement||next.movement_id!=s->movement_id)return false;
    if(s->table) {
        void *actor=NULL;uint64_t command=0,expected=0;
        if(lop_light_dash_resolve(s->table_id)!=s->table||
           !lop_light_dash_read(s->table,0x38,&actor,sizeof actor)||actor!=s->actor||
           !lop_light_dash_read(s->table,0x40,&command,sizeof command)||
           !readSelf(lop_light_dash_image+0x6615ff0,&expected,sizeof expected)||!expected||command!=expected)return false;
    }
    return lop_stat_hook_current(&s->stat)&&(atomic_load(&lop_stat_effects)&LOP_LIGHT_DASH_EFFECT);
}
static bool lop_light_dash_scope(void *actor,void *table,LOPLightDashScope *scope) {
    if(!lop_light_dash_hook_ready()||!MGT_MAILBOX_ON_GAME_THREAD()||!(atomic_load(&lop_stat_effects)&LOP_LIGHT_DASH_EFFECT))return false;
    void *local=mgt_unreal_player(&api.ue,mgt_unreal_world(&api.ue),api.stats.player_class);
    if(!actor||actor!=local)return false;
    *scope=(LOPLightDashScope){.actor=actor,.table=table};
    LOPEventOwner owner;
    if(!lop_stat_hook_scope(&scope->stat,api.stats.stat_component(actor),&owner)||owner.player!=actor||
       !lop_light_dash_components(actor,scope))return false;
    if(table&&(!lop_light_dash_child(table,0x182e480)||!(scope->table_id=mgt_unreal_identity(&api.ue,table))))return false;
    return lop_light_dash_current(scope);
}
static bool lop_light_dash_no_script_disable(LOPLightDashScope *scope) {
    const uintptr_t states[]={0x66152c0,0x66152c8,0x6615150}; // Dash_Disable, SuperHeavy, GetUpDash_Disable
    for(unsigned i=0;i<sizeof states/sizeof states[0];++i) {
        uint64_t name=0;
        if(!lop_light_dash_current(scope)||!readSelf(lop_light_dash_image+states[i],&name,sizeof name)||!name||
           ((bool (*)(void *,uint64_t))(lop_light_dash_image+0x124729c))(scope->act,name))return false;
    }
    return lop_light_dash_current(scope);
}
// Native selector and reflected getter use this exact bounded TMap lookup.
// The returned map row must also be a real member of the current stock-
// sized FlagFilterInfo array, not a guessed address or fallback default.
static void *lop_light_dash_filter(void *asset,uint64_t name) {
    LOPLightDashArray all,map;
    int32_t free_count=0,buckets=0;
    uintptr_t hashes=0;
    if(!lop_light_dash_read(asset,0xf0,&all,sizeof all)||!all.data||all.count!=53||all.capacity<53||all.capacity>4096||
       !lop_light_dash_read(asset,0xa0,&map,sizeof map)||!map.data||map.count<=0||map.count>4096||
       map.capacity<map.count||map.capacity>4096||
       !lop_light_dash_read(asset,0xd4,&free_count,4)||free_count<0||free_count>=map.count||
       !lop_light_dash_read(asset,0xe8,&buckets,4)||buckets<=0||buckets>4096||(buckets&(buckets-1))||
       !lop_light_dash_read(asset,0xe0,&hashes,sizeof hashes))return NULL;
    if(!hashes) {
        if(buckets>2)return NULL;
        hashes=(uintptr_t)asset+0xd8;
    }
    uint32_t hash=((uint32_t (*)(uint32_t))(lop_light_dash_image+0x1c3cd28))((uint32_t)name)+(uint32_t)(name>>32);
    int32_t index=-1;
    uint32_t bucket=hash&(uint32_t)(buckets-1);
    if(!lop_light_dash_read((void*)hashes,(size_t)bucket*4,&index,4))return NULL;
    for(int32_t i=0;i<map.count&&index>=0&&index<map.count;++i) {
        struct {uint64_t name;uintptr_t row;int32_t next,padding;} node;
        if(!lop_light_dash_read((void*)map.data,(size_t)index*24,&node,sizeof node))return NULL;
        if(node.name==name) {
            if(node.row<all.data||node.row-all.data>=(uintptr_t)53*0x78||(node.row-all.data)%0x78)return NULL;
            return (void*)node.row;
        }
        index=node.next;
    }
    return NULL;
}
static bool lop_light_dash_filter_stock(void *row,uint64_t name,unsigned dir,bool heavy,bool light) {
    uint8_t b[0x78];uint64_t code=0;
    if(dir>=3||!lop_light_dash_read(row,0,b,sizeof b))return false;
    memcpy(&code,b+0x28,8);if(code!=name)return false;
    static const int32_t priority[]={11,18,33};
    int32_t want[]={priority[dir]+(heavy?2:light?1:0),dir==2?3:1,0,2,2,dir==2?1:2,2,
        dir==0?3:dir==1?1:2,2,1,1,heavy?1:light?3:2,heavy?3:light?1:2,2,2,2,2,1};
    // +38 is a byte enum, remaining fields are reflected four-byte ints.
    for(unsigned i=0;i<sizeof want/sizeof want[0];++i) {
        int32_t v=0;
        if(i==2)v=b[0x38];else memcpy(&v,b+0x30+i*4,4);
        if(v!=want[i])return false;
    }
    return true;
}
static bool lop_light_dash_string(const uint8_t *b,size_t offset,const char *literal) {
    LOPLightDashArray a;memcpy(&a,b+offset,sizeof a);size_t len=strlen(literal);
    if(!len)return a.count==0;
    if(!a.data||a.count!=(int32_t)len+1||a.capacity<a.count||a.capacity>4096||len>=96)return false;
    uint16_t v[96];
    if(!lop_light_dash_read((void*)a.data,0,v,(len+1)*2)||v[len]!=0)return false;
    for(size_t i=0;i<len;++i)if(v[i]!=(uint8_t)literal[i])return false;
    return true;
}
static bool lop_light_dash_skill_stock(void *from,void *to,unsigned p,unsigned dir,bool heavy) {
    uint8_t a[0x1f0],b[0x1f0];if(!lop_light_dash_read(from,0,a,sizeof a)||!lop_light_dash_read(to,0,b,sizeof b))return false;
    uint64_t ac,bc,ag,bg,ak,bk,aa,ba;
    int32_t acs,bcs,ar,br,abl,bbl;
    memcpy(&ac,a+0x28,8);memcpy(&bc,b+0x28,8);
    memcpy(&ak,a+0x60,8);memcpy(&bk,b+0x60,8);
    memcpy(&ag,a+0x84,8);memcpy(&bg,b+0x84,8);
    memcpy(&acs,a+0xdc,4);memcpy(&bcs,b+0xdc,4);memcpy(&ar,a+0x154,4);memcpy(&br,b+0x154,4);
    memcpy(&abl,a+0xfc,4);memcpy(&bbl,b+0xfc,4);
    memcpy(&aa,a+0x1e0,8);memcpy(&ba,b+0x1e0,8);
    static const uint8_t cat[]={37,32,33};
    unsigned old=heavy?lop_light_dash_heavy[dir]:lop_light_dash_normal[dir],next=lop_light_dash_light[dir];
    if(ac!=lop_light_dash_names.rows[p][old].action||bc!=lop_light_dash_names.rows[p][next].action||
       ag!=lop_light_dash_names.group[p]||bg!=ag||a[0x78]!=cat[dir]||b[0x78]!=cat[dir]||acs!=18||bcs!=18||ar!=1||br!=1||
       ak!=(dir==0?(heavy?lop_light_dash_names.heavy_class:lop_light_dash_names.normal_class):lop_light_dash_names.common_dash)||
       bk!=(dir==0?lop_light_dash_names.light_class:lop_light_dash_names.common_dash)||
       abl!=(heavy&&dir!=1?250:0)||bbl!=0)return false;
    if(dir==0) {
        if(aa!=lop_light_dash_names.rows[p][heavy?9:7].action||ba!=lop_light_dash_names.rows[p][8].action)return false;
    } else if(aa!=ba)return false;
    static const char *motion[]={"MT_Dash_L_F","MT_Dash_C_F","MT_Dash_B"};
    char initial[64],light[64];
    snprintf(initial,sizeof initial,"%s%s",motion[dir],heavy?"_Heavy":"");snprintf(light,sizeof light,"%s_Light",motion[dir]);
    if(!lop_light_dash_string(a,0x90,initial)||!lop_light_dash_string(b,0x90,light))return false;
    // All other reflected FStrings are empty in these exact shipped
    // ordinary rows. Compare every remaining scalar and packed bool byte
    // conservatively, excluding only proven action/animation/rotation fields.
    const size_t strings[]={0x30,0x48,0xa0,0xb0,0x108,0x120};
    for(unsigned i=0;i<sizeof strings/sizeof strings[0];++i) {
        if(!lop_light_dash_string(a,strings[i],"")||!lop_light_dash_string(b,strings[i],""))return false;
        memset(a+strings[i],0,16);memset(b+strings[i],0,16);
    }
    const struct{size_t at,len;} differences[]={{0x28,8},{0x60,8},{0x90,16},{0xfc,4},{0x1e0,8}};
    for(unsigned i=0;i<sizeof differences/sizeof differences[0];++i) {
        memset(a+differences[i].at,0,differences[i].len);memset(b+differences[i].at,0,differences[i].len);
    }
    return !memcmp(a+0x28,b+0x28,0x1f0-0x28);
}
static bool lop_light_dash_pair(void *raw,unsigned p,unsigned dir,bool heavy) {
    LOPLightDashScope *scope=raw;
    uintptr_t image=lop_light_dash_image;
    void *filter=NULL,*skill=NULL;
    if(!lop_light_dash_no_script_disable(scope)||
       !readSelf(image+0x67525f8,&filter,sizeof filter)||!lop_structural_class(&api,filter,0x4753960)||
       !readSelf(image+0x6755258,&skill,sizeof skill)||!lop_structural_class(&api,skill,0x472a724))return false;
    uint64_t fi=mgt_unreal_identity(&api.ue,filter),si=mgt_unreal_identity(&api.ue,skill);
    unsigned old=heavy?lop_light_dash_heavy[dir]:lop_light_dash_normal[dir],next=lop_light_dash_light[dir];
    LOPLightDashRow from=lop_light_dash_names.rows[p][old],to=lop_light_dash_names.rows[p][next];
    if(!fi||!si||!lop_light_dash_filter_stock(lop_light_dash_filter(filter,from.filter),from.filter,dir,heavy,false)||
       !lop_light_dash_filter_stock(lop_light_dash_filter(filter,to.filter),to.filter,dir,false,true)||
       !lop_light_dash_current(scope))return false;
    void *(*find_skill)(const uint64_t*)=(void *(*)(const uint64_t*))(image+0x1231144);
    void *a=find_skill(&from.action),*b=find_skill(&to.action);
    void *current_filter=NULL,*current_skill=NULL;
    return lop_light_dash_skill_stock(a,b,p,dir,heavy)&&
        readSelf(image+0x67525f8,&current_filter,sizeof current_filter)&&current_filter==filter&&mgt_unreal_identity(&api.ue,filter)==fi&&
        readSelf(image+0x6755258,&current_skill,sizeof current_skill)&&current_skill==skill&&mgt_unreal_identity(&api.ue,skill)==si&&
        lop_light_dash_no_script_disable(scope);
}
__attribute__((used,naked,noinline)) static uint64_t lop_light_dash_select_original(void *self,void *table,void *actor,const void *list) {
    __asm__ volatile(".long 0xd10243ff\n" ".long 0xa9036ffc\n" ".long 0xa90467fa\n" ".long 0xa9055ff8\n"
        "adrp x16, _lop_light_dash_select_resume@PAGE\n" "ldr x16, [x16, _lop_light_dash_select_resume@PAGEOFF]\n" "br x16\n");
}
__attribute__((used,naked,noinline)) static bool lop_light_dash_start_original(void *action) {
    __asm__ volatile(".long 0xd10283ff\n" ".long 0xa9065ff8\n" ".long 0xa90757f6\n" ".long 0xa9084ff4\n"
        "adrp x16, _lop_light_dash_start_resume@PAGE\n" "ldr x16, [x16, _lop_light_dash_start_resume@PAGEOFF]\n" "br x16\n");
}
static bool lop_light_dash_select_site(uintptr_t lr) {
    static const uintptr_t sites[]={0x13db61c,0x13db64c,0x13db454,0x13db48c,0x13db4c0,0x13db4ec};
    for(unsigned i=0;i<sizeof sites/sizeof sites[0];++i)if(lr==lop_light_dash_image+sites[i])return true;
    return false;
}
__attribute__((used,noinline)) static uint64_t lop_light_dash_select_entry(void *self,void *table,void *actor,const void *list) {
    uintptr_t lr=(uintptr_t)__builtin_return_address(0);
    LOPLightDashScope scope;LOPLightDashArray before,after;
    LOPLightDashRow rows[LOP_LIGHT_DASH_COUNT],fresh[LOP_LIGHT_DASH_COUNT];
    uint64_t generation=0;bool admitted=false;
    // Capture the owner and actual list BEFORE calling native selection.
    // A replacement/reentrant query during the original cannot carry an
    // old selected action into a newly admitted character generation.
    if(MGT_MAILBOX_ON_GAME_THREAD()&&lop_light_dash_hook_ready()&&(atomic_load(&lop_stat_effects)&LOP_LIGHT_DASH_EFFECT)&&
       lop_light_dash_select_site(lr)&&self==(void*)(lop_light_dash_image+0x6615650)) {
        void *local=mgt_unreal_player(&api.ue,mgt_unreal_world(&api.ue),api.stats.player_class);
        if(actor&&actor==local) {
            lop_light_dash_pending=(LOPLightDashWitness){0};lop_light_dash_observed=(LOPLightDashWitness){0};
            generation=++lop_light_dash_generation;
            admitted=lop_light_dash_scope(actor,table,&scope)&&
                lop_light_dash_read(list,0,&before,sizeof before)&&before.count==LOP_LIGHT_DASH_COUNT&&
                before.capacity>=before.count&&before.capacity<=4096&&
                lop_light_dash_read((void*)before.data,0,rows,sizeof rows)&&lop_light_dash_current(&scope);
        }
    }
    // Native evaluates all original script, direction and priority
    // predicates exactly once, even for every negative/unknown scope.
    uint64_t original=lop_light_dash_select_original(self,table,actor,list);
    if(!admitted||generation!=lop_light_dash_generation||!lop_light_dash_current(&scope)||
       !lop_light_dash_load_names())return original;
    for(unsigned p=0;p<4;++p) {
        uint64_t chosen=lop_light_dash_choose(original,true,rows,LOP_LIGHT_DASH_COUNT,lop_light_dash_names.rows[p],
            p,(LOPOwnerFence){lop_light_dash_current,&scope},lop_light_dash_pair,&scope);
        if(chosen!=original&&generation==lop_light_dash_generation&&
            lop_light_dash_read(list,0,&after,sizeof after)&&!memcmp(&before,&after,sizeof before)&&
            lop_light_dash_read((void*)after.data,0,fresh,sizeof fresh)&&!memcmp(rows,fresh,sizeof rows)&&
            lop_light_dash_no_script_disable(&scope)&&lop_stat_effect_current(scope.stat.binding,LOP_LIGHT_DASH_EFFECT)&&
            generation==lop_light_dash_generation) {
            lop_light_dash_pending=(LOPLightDashWitness){scope.stat.binding,chosen,scope.act_id,scope.movement_id,generation,0};
            return chosen;
        }
    }
    return original;
}
static bool lop_light_dash_action(void *action,LOPLightDashScope *scope,uint64_t *identity,uint64_t *skill,bool *playing) {
    void *actor=NULL,*act=NULL;uint8_t active=0;
    if(!lop_light_dash_child(action,0x17beab8)||
       !lop_light_dash_read(action,0x38,&actor,sizeof actor)||actor!=scope->actor||
       !lop_light_dash_read(action,0x40,&act,sizeof act)||act!=scope->act||
       !lop_light_dash_read(action,0x60,skill,sizeof *skill)||!lop_light_dash_read(action,0xc0,&active,1)||active>1||
       !(*identity=mgt_unreal_identity(&api.ue,action))||!lop_light_dash_current(scope))return false;
    *playing=active!=0;return true;
}
__attribute__((used,noinline)) static bool lop_light_dash_start_entry(void *action) {
    LOPLightDashWitness candidate={0};LOPLightDashScope scope;uint64_t id=0,skill=0;bool playing=false;
    if(MGT_MAILBOX_ON_GAME_THREAD()&&lop_light_dash_pending.skill&&lop_light_dash_hook_ready()) {
        void *actor=mgt_unreal_player(&api.ue,mgt_unreal_world(&api.ue),api.stats.player_class);
        void *actual_actor=NULL;
        // Consume the expectation on the first positively local Start,
        // including a refused/mismatched start; never let it migrate into
        // a later unrelated action with the same skill FName.
        if(actor&&lop_light_dash_child(action,0x17beab8)&&
           lop_light_dash_read(action,0x38,&actual_actor,sizeof actual_actor)&&actual_actor==actor) {
            candidate=lop_light_dash_pending;lop_light_dash_pending=(LOPLightDashWitness){0};
            lop_light_dash_observed=(LOPLightDashWitness){0};
            if(lop_light_dash_scope(actor,NULL,&scope)&&lop_light_dash_action(action,&scope,&id,&skill,&playing)&&
               !playing&&skill==candidate.skill&&scope.stat.binding.token==candidate.binding.token&&
               scope.stat.binding.epoch==candidate.binding.epoch&&scope.act_id==candidate.act_id&&scope.movement_id==candidate.movement_id)
                candidate.action_id=id;
        }
    }
    bool started=lop_light_dash_start_original(action);
    // Start returns true only after NoticeActionStarted, ApplyInitActionState
    // and OnStart. Re-resolve exact weak identity; action can end/reenter.
    if(candidate.action_id&&candidate.selection==lop_light_dash_generation&&
       lop_light_dash_resolve(candidate.action_id)==action&&
       lop_light_dash_action(action,&scope,&id,&skill,&playing)&&id==candidate.action_id&&
       lop_light_dash_started(candidate.skill,skill,started,playing,(LOPOwnerFence){lop_light_dash_current,&scope})&&
       lop_stat_effect_current(scope.stat.binding,LOP_LIGHT_DASH_EFFECT))
        lop_light_dash_observed=candidate;
    return started;
}
static inline bool lop_light_dash_readback(void) {
    // Actual currently playing validated native light action, not merely
    // the requested switch. No polling: explicit report/ready uses this.
    if(!MGT_MAILBOX_ON_GAME_THREAD()||!lop_light_dash_observed.action_id||!lop_light_dash_hook_ready()||
       lop_light_dash_observed.selection!=lop_light_dash_generation)return false;
    LOPLightDashScope scope;uint64_t id=0,skill=0;bool playing=false;
    void *actor=mgt_unreal_player(&api.ue,mgt_unreal_world(&api.ue),api.stats.player_class);
    if(!lop_light_dash_scope(actor,NULL,&scope)||scope.stat.binding.token!=lop_light_dash_observed.binding.token||
       scope.stat.binding.epoch!=lop_light_dash_observed.binding.epoch||scope.act_id!=lop_light_dash_observed.act_id||
       scope.movement_id!=lop_light_dash_observed.movement_id)return false;
    void *action=lop_light_dash_resolve(lop_light_dash_observed.action_id);
    // The game's own current-action getter (not only the old Start receipt)
    // must still name this actual action in this movement owner.
    void *current=((void *(*)(void *,bool))(lop_light_dash_image+0x13024cc))(actor,true);
    return action&&current==action&&lop_light_dash_action(action,&scope,&id,&skill,&playing)&&id==lop_light_dash_observed.action_id&&
        lop_light_dash_started(lop_light_dash_observed.skill,skill,true,playing,(LOPOwnerFence){lop_light_dash_current,&scope});
}
__attribute__((used)) static int lop_install_light_dash_entries(uintptr_t image,uint64_t deadline) {
    if(!MGT_MAILBOX_ON_GAME_THREAD()||!image||resident_image!=image||(lop_light_dash_image&&lop_light_dash_image!=image))return INSTALL_FAILURE;
    static const struct {uintptr_t rva;uint32_t word;} calls[]={{0x13db618,0x97fffc2b},{0x13db648,0x97fffc1f},{0x13db700,0x17fffbf1},
        {0x13db450,0x9400002a},{0x13db488,0x9400001c},{0x13db4bc,0x9400000f},{0x13db4e8,0x94000004}};
    for(unsigned i=0;i<sizeof calls/sizeof calls[0];++i) {
        uint32_t word=0;if(!readSelf(image+calls[i].rva,&word,4)||word!=calls[i].word)return INSTALL_RESTART_REQUIRED;
    }
    lop_light_dash_image=image;
    const struct {uintptr_t rva;uint32_t prefix[4];uintptr_t entry,*resume;bool *installed;} entries[]={
        {LOP_LIGHT_DASH_SELECT_RVA,{0xd10243ff,0xa9036ffc,0xa90467fa,0xa9055ff8},(uintptr_t)lop_light_dash_select_entry,&lop_light_dash_select_resume,&lop_light_dash_select_installed},
        {LOP_LIGHT_DASH_START_RVA,{0xd10283ff,0xa9065ff8,0xa90757f6,0xa9084ff4},(uintptr_t)lop_light_dash_start_entry,&lop_light_dash_start_resume,&lop_light_dash_start_installed}};
    for(unsigned i=0;i<sizeof entries/sizeof entries[0];++i) {
        if(*entries[i].installed) {
            uint8_t actual[16],expected[16];mgtArm64AbsoluteJump(expected,entries[i].entry);
            if(!readSelf(image+entries[i].rva,&actual,sizeof actual)||memcmp(expected,actual,sizeof actual))return INSTALL_RESTART_REQUIRED;
        } else {
            uint8_t original[16];memcpy(original,entries[i].prefix,sizeof original);
            int result=lop_install_pinned_entry(image+entries[i].rva,original,entries[i].entry,entries[i].resume,deadline);
            if(result)return result;
            *entries[i].installed=true;
        }
    }
    return 0;
}
#endif
#endif
