#ifndef MGT_LOP_SELECTED_ITEM_H
#define MGT_LOP_SELECTED_ITEM_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

// One-shot current inventory selection only. No hover/locker UI, polling,
// engine-global hook or arbitrary item ID. The resident keeps a weak-ID
// witness and exposes only fresh opaque nonce, finite UI rule and count/cap.
typedef struct {
    uint64_t epoch,session,world,player,save,ui,main,window,list,group,row,
             instance,system,inventory,item,locker,asset,code;
    unsigned rule; int32_t held,cap,stored;
} LOPSelectedSample;
typedef struct { uint64_t nonce; LOPSelectedSample sample; } LOPSelectedCache;
typedef enum {
    LOP_SELECTED_UNAVAILABLE,LOP_SELECTED_STALE,LOP_SELECTED_REFUSED,
    LOP_SELECTED_ALREADY_CLAIMED,LOP_SELECTED_UNKNOWN,LOP_SELECTED_LIVE_SAVE_PENDING
} LOPSelectedResult;
typedef struct {
    bool (*capture)(LOPSelectedSample *);
    LOPSelectedResult (*write)(const LOPSelectedSample *,int32_t,LOPSelectedSample *);
} LOPSelectedOps;
typedef bool (*LOPSelectedClaim)(void *,uint64_t,uint64_t);
static inline bool lop_selected_valid(const LOPSelectedSample *s) {
    return s&&s->epoch&&s->session&&s->world&&s->player&&s->save&&s->ui&&s->main&&
        s->window&&s->list&&s->group&&s->row&&s->instance&&s->system&&s->inventory&&
        s->item&&s->locker&&s->asset&&s->code&&s->rule&&s->rule<=29&&
        s->held>0&&s->held<=s->cap&&s->cap<=30&&s->stored>=0;
}
static inline bool lop_selected_same(const LOPSelectedSample *a,const LOPSelectedSample *b) {
    return a->epoch==b->epoch&&a->session==b->session&&a->world==b->world&&a->player==b->player&&
        a->save==b->save&&a->ui==b->ui&&a->main==b->main&&a->window==b->window&&
        a->list==b->list&&a->group==b->group&&a->row==b->row&&a->instance==b->instance&&
        a->system==b->system&&a->inventory==b->inventory&&a->item==b->item&&a->locker==b->locker&&
        a->asset==b->asset&&a->code==b->code&&a->rule==b->rule&&a->held==b->held&&
        a->cap==b->cap&&a->stored==b->stored;
}
static inline void lop_selected_clear(LOPSelectedCache *c){if(c)*c=(LOPSelectedCache){0};}
static inline bool lop_selected_query(const LOPSelectedOps *ops,LOPSelectedCache *c,uint64_t nonce) {
    if(!c)return false;
    uint64_t previous=c->nonce;lop_selected_clear(c);
    LOPSelectedSample s={0};
    if(!ops||!ops->capture||!nonce||nonce==previous||!ops->capture(&s)||!lop_selected_valid(&s))return false;
    *c=(LOPSelectedCache){nonce,s};return true;
}
static inline LOPSelectedResult lop_selected_set(const LOPSelectedOps *ops,LOPSelectedCache *c,
    uint64_t token,uint64_t nonce,uint64_t request,int32_t quantity,bool explicit_request,
    LOPSelectedClaim claim,void *ctx,LOPSelectedSample *out) {
    if(out)*out=(LOPSelectedSample){0};
    if(!out||!ops||!ops->capture||!ops->write||!c||!claim||!explicit_request||!request||
       !nonce||quantity<1||quantity>30)return LOP_SELECTED_REFUSED;
    if(c->nonce!=nonce||c->sample.session!=token||!lop_selected_valid(&c->sample))return LOP_SELECTED_STALE;
    LOPSelectedSample expected=c->sample,now={0};lop_selected_clear(c);
    if(!ops->capture(&now)||!lop_selected_valid(&now)||!lop_selected_same(&expected,&now))return LOP_SELECTED_STALE;
    if(quantity>now.cap||quantity==now.held)return LOP_SELECTED_REFUSED;
    if(!claim(ctx,request,token))return LOP_SELECTED_ALREADY_CLAIMED;
    // Writer independently rechecks after claim; at most one native call.
    return ops->write(&expected,quantity,out);
}
// Exact weak ID + pointer witness: resolve without ever dereferencing the
// saved raw pointer. A released or address-reused item cannot enter a native
// readback (including if a synchronous count-changed notification destroyed it).
typedef struct {
    bool (*ready)(void *);
    void *(*resolve)(void *,int32_t,int32_t);
    void (*set_count)(void *,void *,int32_t);
    bool (*readback)(void *,void *,LOPSelectedSample *);
} LOPSelectedMutationOps;
static inline bool lop_selected_item_current(const LOPSelectedMutationOps *m,void *ctx,
    uint64_t identity,const void *expected) {
    int32_t index=(int32_t)(uint32_t)identity,serial=(int32_t)(identity>>32);
    return expected&&m&&m->resolve&&index>=0&&serial>0&&m->resolve(ctx,index,serial)==expected;
}
static inline LOPSelectedResult lop_selected_mutate(const LOPSelectedMutationOps *m,void *ctx,
    const LOPSelectedSample *now,void *item,int32_t quantity,LOPSelectedSample *out) {
    if(!m||!m->ready||!m->set_count||!m->readback||!now||!out)return LOP_SELECTED_STALE;
    if(!m->ready(ctx)||!lop_selected_item_current(m,ctx,now->item,item))return LOP_SELECTED_STALE;
    m->set_count(ctx,item,quantity); // exactly one original, never replay
    if(!lop_selected_item_current(m,ctx,now->item,item)||!m->ready(ctx)||
       !lop_selected_item_current(m,ctx,now->item,item))return LOP_SELECTED_UNKNOWN;
    LOPSelectedSample after=*now;
    if(!m->readback(ctx,item,&after)||
       after.held!=quantity||after.cap!=now->cap||after.stored!=now->stored||after.item!=now->item||
       after.inventory!=now->inventory||after.system!=now->system||after.instance!=now->instance||
       after.locker!=now->locker||after.asset!=now->asset||after.code!=now->code||after.rule!=now->rule||
       !lop_selected_item_current(m,ctx,now->item,item))return LOP_SELECTED_UNKNOWN;
    *out=after;return LOP_SELECTED_LIVE_SAVE_PENDING;
}

// Every ancestor must be a visible enabled widget in the exact current tree;
// simply finding the group in a stale retained list's ancestry is insufficient.
typedef struct {
    bool (*admissible)(void *,void *,void *);
    void *(*parent)(void *,void *);
} LOPSelectedTreeOps;
static inline bool lop_selected_tree_path(const LOPSelectedTreeOps *t,void *ctx,
    void *list,void *group,void *root,void *tree) {
    if(!t||!t->admissible||!t->parent||!list||!group||!root||!tree)return false;
    bool found_group=false;void *widget=list;
    for(unsigned depth=0;depth<32;++depth){
        if(!widget||!t->admissible(ctx,widget,tree))return false;
        if(widget==group)found_group=true;
        if(widget==root)return found_group;
        void *parent=t->parent(ctx,widget);
        if(!parent||parent==widget)return false;
        widget=parent;
    }
    return false;
}
#if !defined(MGT_LOP_SELECTED_ITEM_FIXTURE) && (defined(__arm64__) || defined(__aarch64__))
typedef struct {uintptr_t data;int32_t count,capacity;} LOPSelArray;
_Static_assert(sizeof(LOPSelArray)==16,"pinned stock selected-inventory TArray layout");
// Included after resident StatHooks, Structural and ItemHooks. Exact cooked
// main/inventory/window/list-data generated classes from stock PAK s5;
// no global object search, no loading assets, no invoking Blueprint script.
typedef enum {SEL_MAIN,SEL_WINDOW,SEL_BASE,SEL_ROW} LOPSelBP;
typedef enum {SEL_TOP,SEL_POPUP,SEL_OPEN,SEL_INPUT,SEL_ENABLED,SEL_ITEM,SEL_LIST,
    SEL_GROUP,SEL_ROW_OWNER,SEL_ROW_ITEM,SEL_WINDOW_ARRAY} LOPSelField;
typedef struct {const char *name,*package;uintptr_t meta,base;} LOPSelBPDef;
static const LOPSelBPDef lop_sel_bp_def[]={
    {"UIW_Main_C","/Game/UI/Widget/UIW_Main",0x335c4cc,0x19c45dc},
    {"UIW_Inventory_C","/Game/UI/Widget/Inventory/UIW_Inventory",0x335c4cc,0x19c45dc},
    {"UIW_Window_C","/Game/UI/Widget/Common/UIW_Window",0x335c4cc,0x19c45dc},
    {"UIBP_ListData_Item_C","/Game/UI/Blueprints/UIBP_ListData_Item",0x3eec63c,0x1e4a548}
};
typedef struct {LOPSelBP owner;const char *name;uintptr_t field_class;int32_t size;} LOPSelFieldDef;
static const LOPSelFieldDef lop_sel_field_def[]={
    {SEL_MAIN,"TopWindow",0x64ce2f0,8},{SEL_MAIN,"OpenPopupNum",0x64ce130,4},
    {SEL_MAIN,"IsOpenedWindow",0x64cddb0,1},{SEL_MAIN,"IsEnabledUIInput",0x64cddb0,1},
    {SEL_BASE,"IsEnabledWindow",0x64cddb0,1},{SEL_WINDOW,"SelectedItem",0x64ce2f0,8},
    {SEL_WINDOW,"SelectedList",0x64ce2f0,8},{SEL_WINDOW,"SelectedListGroup",0x64ce2f0,8},
    {SEL_ROW,"OwnerWindow",0x64ce2f0,8},{SEL_ROW,"Litem",0x64ce2f0,8},
    {SEL_MAIN,"AddWidgetList",0x64cdd30,16}
};
static inline bool lop_sel_ptr(void *p,size_t off,const void *want){
    void *q=NULL;return want&&lop_read_field(p,off,&q,8)&&q==want;
}
static inline bool lop_sel_header(void *obj,void **cls){
    uintptr_t vp=0;uint32_t flags=0;
    return obj&&lop_read_field(obj,0,&vp,8)&&vp&&lop_read_field(obj,8,&flags,4)&&
        !(flags&0x30u)&&lop_read_field(obj,0x10,cls,8)&&*cls; // CDO/archetype excluded
}
static inline bool lop_sel_native(void *obj,uintptr_t getter){
    void *cls=NULL;return lop_sel_header(obj,&cls)&&lop_structural_class(&api,obj,getter);
}
static inline bool lop_sel_bp_class(void *cls,LOPSelBP k){
    const LOPSelBPDef *d=&lop_sel_bp_def[k];void *pkg=NULL;uint64_t n=0,p=0;
    if(!lop_sel_native(cls,d->meta)||!lop_read_field(cls,0x18,&n,8)||
       !lop_read_field(cls,0x20,&pkg,8)||!lop_sel_native(pkg,0x1db7550)||
       !lop_read_field(pkg,0x18,&p,8))return false;
    uint64_t want=lop_item_native_find(d->name),pack=lop_item_native_find(d->package);
    void *base=((void *(*)(void))(resident_image+d->base))();
    return want&&pack&&n==want&&p==pack&&base&&api.ue.is_child(cls,base);
}
static inline bool lop_sel_bp(void *obj,LOPSelBP k){
    void *cls=NULL;return lop_sel_header(obj,&cls)&&lop_sel_bp_class(cls,k)&&
        mgt_unreal_identity(&api.ue,obj)&&api.ue.get_class(obj)==cls;
}
// Native UStruct::FindPropertyByName 1dbc604 is property-link +70/+58
// with name+28; FField owner+10/tag+18, class+8, SetupOffset 1dbac18
// proves dim+34/size+38/offset+4c and UStruct PropertiesSize+58.
// Read only eleven whitelisted fields; verify actual owner/type/shape/bounds.
static inline bool lop_sel_field(void *obj,LOPSelField f,void *out){
    const LOPSelFieldDef *d=&lop_sel_field_def[f];void *cls=NULL,*prop=NULL,*owner=NULL,*fc=NULL;
    uint64_t key=lop_item_native_find(d->name),name=0;uint8_t kind=0,mask[4];
    int32_t dim=0,size=0,off=0,bound=0;
    if(!key||!lop_sel_header(obj,&cls)||!mgt_unreal_identity(&api.ue,obj)||
       !lop_read_field(cls,0x70,&prop,8)||!lop_read_field(cls,0x58,&bound,4)||bound<=0||bound>0x100000)return false;
    for(unsigned i=0;prop&&i<1024;++i){
        if(!lop_read_field(prop,0x28,&name,8))return false;
        if(name==key)break;
        if(!lop_read_field(prop,0x58,&prop,8))return false;
    }
    if(!prop||name!=key||!lop_read_field(prop,8,&fc,8)||fc!=(void *)(resident_image+d->field_class)||
       !lop_read_field(prop,0x10,&owner,8)||!lop_read_field(prop,0x18,&kind,1)||kind!=1||
       !lop_sel_bp_class(owner,d->owner)||!(owner==cls||api.ue.is_child(cls,owner))||
       !lop_read_field(prop,0x34,&dim,4)||dim!=1||!lop_read_field(prop,0x38,&size,4)||
       size!=d->size||!lop_read_field(prop,0x4c,&off,4)||off<0x28||off>bound-size)return false;
    if(size==16){
        void *inner=NULL,*ic=NULL;int32_t idim=0,isz=0;
        if(!lop_read_field(prop,0x78,&inner,8)||!lop_read_field(inner,8,&ic,8)||
           ic!=(void*)(resident_image+0x64ce2f0)||!lop_read_field(inner,0x34,&idim,4)||idim!=1||
           !lop_read_field(inner,0x38,&isz,4)||isz!=8)return false;
    }
    if(size==1){
        uint8_t value=0; // FBoolProperty::Identical 1dc211c uses byte+79/mask+7b.
        if(!lop_read_field(prop,0x78,mask,4)||mask[0]!=1||mask[1]!=0||mask[2]!=1||mask[3]!=0xff||
           !lop_read_field(obj,(size_t)off,&value,1)||value>1)return false;
        *(bool*)out=value!=0;return true;
    }
    return lop_read_field(obj,(size_t)off,out,(size_t)size);
}
static inline bool lop_sel_widget(void *obj){
    void *cls=NULL,*base=((void *(*)(void))(resident_image+0x3359750))();
    return base&&lop_sel_header(obj,&cls)&&mgt_unreal_identity(&api.ue,obj)&&
        api.ue.get_class(obj)==cls&&api.ue.is_child(cls,base);
}
static inline bool lop_sel_visible(void *obj){
    return lop_sel_widget(obj)&&((bool(*)(const void*))(resident_image+0x3253a70))(obj)&&
        ((bool(*)(const void*))(resident_image+0x32a0c7c))(obj);
}
static inline bool lop_sel_tree_admissible(void *ctx,void *widget,void *tree){
    (void)ctx;return lop_sel_visible(widget)&&lop_sel_ptr(widget,0x20,tree);
}
static inline void *lop_sel_parent(void *ctx,void *widget){
    (void)ctx;return ((void*(*)(const void*))(resident_image+0x328821c))(widget);
}
static inline bool lop_sel_path(void *window,void *list,void *group,void *tree){
    static const LOPSelectedTreeOps ops={lop_sel_tree_admissible,lop_sel_parent};
    void *root=NULL;
    // UUserWidget::RebuildWidget 32c0dd8 and 32c0e30 read current
    // WidgetTree+1d8, then its RootWidget+28 (32c0df0/32c0e34).
    return lop_sel_native(tree,0x3369970)&&mgt_unreal_identity(&api.ue,tree)&&
        lop_sel_ptr(window,0x1d8,tree)&&lop_sel_ptr(tree,0x20,window)&&
        lop_read_field(tree,0x28,&root,8)&&root&&
        lop_selected_tree_path(&ops,NULL,list,group,root,tree);
}
static inline bool lop_sel_instance(LOPStatHookScope *s,void **instance){
    MGTUnrealWeakObject w={-1,0};uint8_t mode=0;
    return lop_stat_hook_current(s)&&lop_read_field(s->scope.data,0x38,instance,8)&&*instance&&
        readSelf(resident_image+0x644d1b0,&w,sizeof w)&&w.index>=0&&w.serial>0&&api.ue.weak_get(&w)==*instance&&
        lop_read_field(*instance,0x1d9,&mode,1)&&mode==6&&lop_stat_hook_current(s);
}
static inline bool lop_sel_contains(LOPSelArray a,void *member){
    unsigned count=0;
    if(a.count<1||a.count>4096||a.capacity<a.count||
       a.capacity>8192||!a.data||a.data>UINTPTR_MAX-(size_t)a.count*8)return false;
    for(int32_t i=0;i<a.count;++i){
        void *p=NULL;if(!readSelf(a.data+(size_t)i*8,&p,8)||!p)return false;count+=p==member;
    }
    return count==1;
}
static inline bool lop_sel_member(void *holder,size_t off,void *member){
    LOPSelArray a;return lop_read_field(holder,off,&a,sizeof a)&&lop_sel_contains(a,member);
}
static inline bool lop_sel_unique_stack(void *inventory,void *item,uint64_t code){
    LOPSelArray a;if(!lop_read_field(inventory,0x1e8,&a,sizeof a)||!lop_sel_contains(a,item))return false;
    unsigned found=0;
    for(int32_t i=0;i<a.count;++i){
        void *p=NULL,*common=NULL;uint64_t n=0;
        if(!readSelf(a.data+(size_t)i*8,&p,8)||!p||!lop_read_field(p,0x38,&common,8)||
           !common||!lop_read_field(common,0x28,&n,8))return false;
        if(n==code){if(p!=item)return false;++found;}
    }
    return found==1;
}
// Stock ordinary item scope independent of persistent no-consume switch.
// SetCount uses normal item interface when ConsumeInfo+40==0, not the
// complex parent path. AddGeneralItem 1362de4/8 writes inventory+28 owner
// and OnUpdateContainedItem thunk 13624e8 broadcasts inventory+158.
static inline bool lop_sel_item(LOPStatHookScope *current,void *instance,void *item,LOPSelectedSample *s){
    const LOPItemHookBindings *b=&lop_item_native_bindings;
    LOPItemUseScope u={.stats=*current,.bindings=b,.item=item};
    void *sys=NULL,*inventory=NULL,*locker=NULL,*asset=NULL,*buff=NULL,*iface=NULL,*vt=NULL,*method=NULL;
    if(!lop_sel_native(item,0x18e2cb0)||!b->story(b)||
       !readSelf(resident_image+0x6302220,&sys,8)||!lop_sel_native(sys,0x18ed748)||!lop_sel_ptr(sys,0x38,instance)||
       !lop_read_field(sys,0x180,&inventory,8)||!lop_sel_native(inventory,0x18dc1d0)||!lop_sel_ptr(inventory,0x20,sys)||
       !lop_read_field(sys,0x190,&locker,8)||!lop_sel_native(locker,0x19649a8)||inventory==locker||
       !lop_sel_ptr(locker,0x20,sys)||!readSelf(resident_image+0x6752898,&asset,8)||!lop_sel_native(asset,0x4909bbc)||
       !readSelf(resident_image+0x6302268,&buff,8)||!lop_sel_native(buff,0x19a36c8)||!lop_sel_ptr(buff,0x38,instance)||
       !lop_sel_member(inventory,0x1e8,item)||!b->inventory_has_item(inventory,item)||!lop_read_field(item,0xa0,&iface,8)||
       (uintptr_t)iface!=(uintptr_t)inventory+0x28||!lop_read_field(iface,0,&vt,8)||!lop_read_field(vt,0,&method,8)||
       method!=(void*)(resident_image+0x13624e8)||!lop_read_field(item,0x38,&u.common,8)||
       !u.common||b->common_info(item)!=u.common||!lop_read_field(u.common,0x28,&u.code_id,8)||!(uint32_t)u.code_id)return false;
    if(((const void*(*)(const uint64_t*))(resident_image+0x136a020))(&u.code_id)!=u.common||
       ((const void*(*)(const void*))(resident_image+0x13696bc))(item)!=NULL)return false;
    for(unsigned k=0;k<sizeof lop_ordinary_items/sizeof lop_ordinary_items[0];++k)
        if(b->find_name(lop_ordinary_items[k].code)==u.code_id){u.rule=k+1;break;}
    if(!u.rule||u.rule>sizeof lop_ordinary_items/sizeof lop_ordinary_items[0]||!lop_stat_hook_current(current))return false;
    u.system=sys;u.inventory=inventory;u.system_id=mgt_unreal_identity(&api.ue,sys);
    u.inventory_id=mgt_unreal_identity(&api.ue,inventory);u.item_id=mgt_unreal_identity(&api.ue,item);
    u.consume=b->consume_info(item);
    if(!u.system_id||!u.inventory_id||!u.item_id||!u.consume||!lop_sel_unique_stack(inventory,item,u.code_id)||!lop_item_stock_flags(&u)||
       b->altered_item(item)||b->complex_use_main(item)||b->complex_unit(item))return false;
    int32_t cap=((int32_t(*)(void*))(resident_image+0x1365944))(item);
    int32_t count=((int32_t(*)(void*,uint64_t))(resident_image+0x1364a70))(inventory,u.code_id);
    int32_t stored=((int32_t(*)(void*,uint64_t))(resident_image+0x1388108))(locker,u.code_id);
    int32_t(*pending)(const void*,uint64_t)=(int32_t(*)(const void*,uint64_t))(resident_image+0x162e740);
    if(cap>lop_ordinary_items[u.rule-1].stock_cap)cap=lop_ordinary_items[u.rule-1].stock_cap;
    if(cap<u.held||count!=u.held||stored<0||pending((const unsigned char*)sys+0x90,u.code_id)||
       pending((const unsigned char*)sys+0x108,u.code_id)||!lop_item_use_current(&u)||
       !lop_sel_ptr(item,0xa0,iface)||!lop_stat_hook_current(current))return false;
    s->instance=mgt_unreal_identity(&api.ue,instance);s->system=u.system_id;s->inventory=u.inventory_id;s->item=u.item_id;
    s->locker=mgt_unreal_identity(&api.ue,locker);s->asset=mgt_unreal_identity(&api.ue,asset);
    s->code=u.code_id;s->rule=u.rule;s->held=u.held;s->cap=cap;s->stored=stored;
    return s->instance&&s->locker&&s->asset&&lop_stat_hook_current(current);
}
static inline void *lop_sel_resolve(void *ctx,int32_t index,int32_t serial){
    (void)ctx;MGTUnrealWeakObject weak={index,serial};
    return MGT_MAILBOX_ON_GAME_THREAD()&&mgt_unreal_running(&api.ue)&&!*api.ue.collecting?
        api.ue.weak_get(&weak):NULL;
}
static inline void *lop_sel_resolve_identity(uint64_t identity){
    int32_t index=(int32_t)(uint32_t)identity,serial=(int32_t)(identity>>32);
    return index>=0&&serial>0?lop_sel_resolve(NULL,index,serial):NULL;
}
static inline bool lop_sel_capture(LOPSelectedSample *out,void **actual_item,LOPStatHookScope *current,
    uint64_t expected_identity,const void *expected_item){
    LOPSelectedSample s={0};LOPEventOwner owner;
    void *instance=NULL,*ui=NULL,*main=NULL,*window=NULL,*list=NULL,*group=NULL,*row=NULL,*item=NULL,*tree=NULL;
    MGTUnrealWeakObject mw={-1,0};LOPSelArray windows={0};bool opened=false,input=false,enabled=false;uint8_t visible=0;
    int32_t popup=-1;void *scroll_cls=NULL;
    if(!out||!actual_item||!current||!MGT_MAILBOX_ON_GAME_THREAD()||!lop_item_bind_native(resident_image)||
       !lop_item_base_scope(current,&owner)||!lop_sel_instance(current,&instance)||
       !readSelf(resident_image+0x63021d8,&ui,8)||!lop_sel_native(ui,0x19b892c)||
       !lop_sel_ptr(ui,0x38,instance)||!lop_read_field(ui,0x1e8,&visible,1)||visible!=1||
       !lop_read_field(ui,0x1d8,&mw,sizeof mw)||mw.index<0||mw.serial<=0||
       !(main=api.ue.weak_get(&mw))||!lop_sel_bp(main,SEL_MAIN)||!lop_sel_visible(main)||
       !((bool(*)(const void*))(resident_image+0x32c3218))(main)||
       ((void*(*)(const void*))(resident_image+0x32bfddc))(main)!=current->scope.world||
       !lop_sel_field(main,SEL_TOP,&window)||!lop_sel_bp(window,SEL_WINDOW)||!lop_sel_visible(window)||
       ((void*(*)(const void*))(resident_image+0x32bfddc))(window)!=current->scope.world||
       !lop_sel_field(main,SEL_WINDOW_ARRAY,&windows)||!lop_sel_contains(windows,window)||
       !lop_sel_field(main,SEL_POPUP,&popup)||popup!=0||!lop_sel_field(main,SEL_OPEN,&opened)||!opened||
       !lop_sel_field(main,SEL_INPUT,&input)||!input||!lop_sel_field(window,SEL_ENABLED,&enabled)||!enabled||
       !lop_sel_field(window,SEL_ITEM,&item)||!item||
       !lop_sel_field(window,SEL_LIST,&list)||!lop_sel_native(list,0x19b132c)||!lop_sel_visible(list)||
       !lop_sel_field(window,SEL_GROUP,&group)||!lop_sel_widget(group)||
       !readSelf(resident_image+0x654b008,&scroll_cls,8)||!scroll_cls||api.ue.get_class(group)!=scroll_cls||
       !lop_sel_visible(group)||!lop_read_field(list,0x20,&tree,8)||!lop_sel_path(window,list,group,tree)||
       ((bool(*)(const void*))(resident_image+0x327ef50))(list)||
       ((int32_t(*)(const void*))(resident_image+0x327e9e4))(list)!=1||
       !(row=((void*(*)(const void*))(resident_image+0x327eaf0))(list))||
       !lop_sel_bp(row,SEL_ROW)||!lop_sel_member(list,0x2e8,row))return false;
    void *row_owner=NULL,*row_item=NULL;
    if(!lop_sel_field(row,SEL_ROW_OWNER,&row_owner)||row_owner!=window||
       !lop_sel_field(row,SEL_ROW_ITEM,&row_item)||row_item!=item||
       (expected_identity&&item!=expected_item))return false;
    uint64_t item_identity=expected_identity?expected_identity:mgt_unreal_identity(&api.ue,item);
    if(lop_sel_resolve_identity(item_identity)!=item||
       !lop_sel_item(current,instance,item,&s)||s.item!=item_identity||
       lop_sel_resolve_identity(item_identity)!=item||!lop_stat_hook_current(current))return false;
    s.epoch=current->epoch;s.session=current->binding.token;s.world=current->binding.world;
    s.player=current->binding.pawn;s.save=current->binding.save;
    s.ui=mgt_unreal_identity(&api.ue,ui);s.main=mgt_unreal_identity(&api.ue,main);
    s.window=mgt_unreal_identity(&api.ue,window);s.list=mgt_unreal_identity(&api.ue,list);
    s.group=mgt_unreal_identity(&api.ue,group);s.row=mgt_unreal_identity(&api.ue,row);
    // Reconfirm all actual selected fields after native inventory/cap
    // readers; no stale UI snapshot or read-triggered native callback can
    // admit another item. AddWidgetList prevents detached retained windows.
    void *fresh_ui=NULL,*fresh_window=NULL,*fresh_list=NULL,*fresh_group=NULL,*fresh_item=NULL;
    MGTUnrealWeakObject fresh_main={-1,0};LOPSelArray fresh_windows={0};
    if(!lop_selected_valid(&s)||!readSelf(resident_image+0x63021d8,&fresh_ui,8)||fresh_ui!=ui||
       !lop_read_field(ui,0x1d8,&fresh_main,sizeof fresh_main)||fresh_main.index<0||
       fresh_main.serial<=0||api.ue.weak_get(&fresh_main)!=main||!lop_sel_visible(main)||
       !((bool(*)(const void*))(resident_image+0x32c3218))(main)||
       ((void*(*)(const void*))(resident_image+0x32bfddc))(main)!=current->scope.world||
       !lop_sel_field(main,SEL_TOP,&fresh_window)||fresh_window!=window||!lop_sel_visible(window)||
       ((void*(*)(const void*))(resident_image+0x32bfddc))(window)!=current->scope.world||
       !lop_sel_field(main,SEL_WINDOW_ARRAY,&fresh_windows)||!lop_sel_contains(fresh_windows,window)||
       !lop_sel_field(main,SEL_POPUP,&popup)||popup||!lop_sel_field(main,SEL_OPEN,&opened)||!opened||
       !lop_sel_field(main,SEL_INPUT,&input)||!input||!lop_sel_field(window,SEL_ENABLED,&enabled)||!enabled||
       !lop_sel_field(window,SEL_ITEM,&fresh_item)||fresh_item!=item||
       !lop_sel_field(window,SEL_LIST,&fresh_list)||fresh_list!=list||
       !lop_sel_field(window,SEL_GROUP,&fresh_group)||fresh_group!=group||
       !lop_sel_path(window,list,group,tree)||
       ((bool(*)(const void*))(resident_image+0x327ef50))(list)||
       ((int32_t(*)(const void*))(resident_image+0x327e9e4))(list)!=1||
       ((void*(*)(const void*))(resident_image+0x327eaf0))(list)!=row||!lop_sel_member(list,0x2e8,row)||
       !lop_sel_field(row,SEL_ROW_OWNER,&row_owner)||row_owner!=window||
       !lop_sel_field(row,SEL_ROW_ITEM,&row_item)||row_item!=item||
       mgt_unreal_identity(&api.ue,ui)!=s.ui||mgt_unreal_identity(&api.ue,main)!=s.main||
       mgt_unreal_identity(&api.ue,window)!=s.window||mgt_unreal_identity(&api.ue,list)!=s.list||
       mgt_unreal_identity(&api.ue,group)!=s.group||mgt_unreal_identity(&api.ue,row)!=s.row||
       lop_sel_resolve_identity(s.item)!=item||!lop_stat_hook_current(current))return false;
    *out=s;*actual_item=item;return true;
}
static inline bool lop_selected_capture_native(LOPSelectedSample *out){
    void *item=NULL;LOPStatHookScope current;return lop_sel_capture(out,&item,&current,0,NULL);
}
typedef struct {LOPStatHookScope *scope;void *instance;} LOPSelectedNativeMutation;
static inline bool lop_sel_mutation_ready(void *ctx){
    LOPSelectedNativeMutation *m=ctx;
    return lop_sel_instance(m->scope,&m->instance)&&lop_stat_hook_current(m->scope)&&
        lop_producer_current(live_producer)&&lop_stat_lease_flags_current(m->scope->epoch);
}
static inline void lop_sel_set_count(void *ctx,void *item,int32_t quantity){
    (void)ctx;((void(*)(void*,int32_t))(resident_image+0x1363fb4))(item,quantity);
}
static inline bool lop_sel_readback(void *ctx,void *item,LOPSelectedSample *after){
    LOPSelectedNativeMutation *m=ctx;
    // The transaction resolves the exact original weak ID directly before
    // arriving here. Native notification may refresh the UI row; verify
    // the same inventory item and amount, independently of that row.
    return lop_sel_item(m->scope,m->instance,item,after)&&lop_stat_hook_current(m->scope);
}
static inline LOPSelectedResult lop_selected_write_native(const LOPSelectedSample *expected,int32_t quantity,LOPSelectedSample *out){
    static const LOPSelectedMutationOps ops={lop_sel_mutation_ready,lop_sel_resolve,lop_sel_set_count,lop_sel_readback};
    LOPStatHookScope current;LOPSelectedSample now={0};void *item=NULL;
    // Resolve the saved index+serial before the final prewrite selection
    // capture can read that item; do not accept a new object at its address.
    void *expected_item=expected?lop_sel_resolve_identity(expected->item):NULL;
    if(!expected_item||!lop_sel_capture(&now,&item,&current,expected->item,expected_item)||
       !lop_selected_same(expected,&now))return LOP_SELECTED_STALE;
    if(quantity<1||quantity>now.cap||quantity==now.held)return LOP_SELECTED_REFUSED;
    LOPSelectedNativeMutation mutation={.scope=&current};
    return lop_selected_mutate(&ops,&mutation,&now,item,quantity,out);
}
static const LOPSelectedOps lop_selected_native_ops={lop_selected_capture_native,lop_selected_write_native};
#endif
#endif
