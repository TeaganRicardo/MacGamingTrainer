#import <Foundation/Foundation.h>
#include <Block.h>
#include <assert.h>
// Exercise the actual consumer and UE runtime; explicit Direct startup is
// covered separately by unreal_direct.m.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunused-function"
#define MGT_LOP_RUNTIME_FIXTURE 1
#include "../../native/CommandMailbox.c"
#pragma clang diagnostic pop
#include "CombatFixture.h"
#include "../../native/Unreal/UnrealEventGate.h"
#include "../../native/Unreal/Arm64EventEntry.h"

static bool fixture_read_turn(const LOPFunctions *api,LOPSession *session,LOPScene *scene) {
    LOPPacket read={.operation=LOP_READ,.speed=1, .ergo_gain=1,.damage=1,.defense=1,.movement=1,.guard=1,.attack_speed=1,.enemy_anim=1};
    return lop_command(api,session,&read,scene)==0;
}

/* A tiny Objective-C queue with UE's copy and completion semantics. */
static bool (^pending)(void);

@interface FAppleAsyncTask : NSObject
+ (void)CreateTaskWithBlock:(bool (^)(void))task;
@end

@implementation FAppleAsyncTask
+ (void)CreateTaskWithBlock:(bool (^)(void))task {
    assert(!pending);
    pending = Block_copy(task);
}
@end

typedef struct {
    int32_t serial;
    bool dying;
} Object;

static Object objects[] = {{11, false}, {12, false}, {13, false},
                           {21, false}, {22, false}, {23, false}, {31, false}, {32, false}, {41,false},{42,false},{43,false},{44,false},{51,false},{52,false},{53,false},{54,false},{55,false},{56,false},{57,false},{58,false},{59,false}};
static Object durability_weapon;
static unsigned char fdrop[0x300], fenemy[0x1500], fdeath[0x300], fmanager[0x400], fsystem[0x300], finventory[0x300], fitem[0x100], fpulse[0x100], fcommon[0x1c0], fconsume[0x110], fpcommon[0x1c0], fpconsume[0x110], fchanged_consume[0x110];
// Fake only the selected-item adapter's UE-facing operations. The actual
// native packet decode, owner-bound dispatcher, SDK request claim, nonce
// cache, receipt serialization, lifecycle/lease retirement and poison run.
static bool selected_supported,selected_visible,selected_uncertain,selected_owner_lost;
static unsigned selected_captures,selected_writes;
static int32_t selected_held;
static uint64_t selected_row;
bool fixtureLopSelectedSupported(void){return selected_supported;}
static LOPSelectedSample fixture_selected_sample(void){
    return (LOPSelectedSample){.epoch=lop_event_binding.epoch,.session=lop_event_binding.token,
        .world=lop_event_binding.world,.player=lop_event_binding.pawn,.save=lop_event_binding.save,
        .ui=6,.main=7,.window=8,.list=9,.group=10,.row=selected_row,
        .instance=12,.system=13,.inventory=14,.item=15,.locker=16,.asset=17,
        .code=18,.rule=18,.held=selected_held,.cap=30,.stored=20};
}
static bool fixture_selected_capture(LOPSelectedSample *out){
    ++selected_captures;
    if(!selected_visible)return false;
    *out=fixture_selected_sample();return true;
}
static LOPSelectedResult fixture_selected_write(const LOPSelectedSample *expected,int32_t quantity,LOPSelectedSample *out){
    LOPSelectedSample now=fixture_selected_sample();
    assert(active_lease.slot&&mgt_mailbox_state(active_lease.slot)==MGT_MAILBOX_EXECUTING&&!lop_selected_cache.nonce);
    if(!selected_visible||!lop_selected_same(expected,&now))return LOP_SELECTED_STALE;
    ++selected_writes;selected_held=quantity;
    if(selected_uncertain)return LOP_SELECTED_UNKNOWN;
    *out=fixture_selected_sample();
    if(selected_owner_lost)lop_lifecycle_reset(true);
    return LOP_SELECTED_LIVE_SAVE_PENDING;
}
const LOPSelectedOps *fixtureLopSelectedOps(void){
    static const LOPSelectedOps ops={fixture_selected_capture,fixture_selected_write};
    return &ops;
}
// Only UE acquisition adapter replaced by an owned synthetic source. Its
// typed query provenance is distinct from the selected-inventory adapter.
static bool acquisition_supported,acquisition_visible,acquisition_unknown,acquisition_owner_lost,acquisition_refused;
static unsigned acquisition_begins,humanity_queries,wheel_queries,humanity_writes,wheel_writes;
static uint64_t acquisition_data_id,acquisition_instance_id;
static LOPHumanityValue humanity_live;
static LOPGrantValue wheel_live;
bool fixtureLopAcquisitionSupported(void){return acquisition_supported;}
static bool fixture_acq_begin(LOPAcqResidentScope *r){
    ++acquisition_begins;
    if(!acquisition_visible)return false;
    r->stat.binding=lop_event_binding;r->data_id=acquisition_data_id;r->instance_id=acquisition_instance_id;
    return true;
}
static bool fixture_acq_current(void *p){
    LOPAcqResidentScope*r=p;
    return acquisition_visible&&lop_event_binding_current(r->stat.binding)&&
        r->data_id==acquisition_data_id&&r->instance_id==acquisition_instance_id;
}
static bool fixture_humanity_query(LOPAcqResidentScope*r,LOPAcqResidentHumanityQuery*out){
    ++humanity_queries;if(!fixture_acq_current(r))return false;
    *out=(LOPAcqResidentHumanityQuery){lop_acq_resident_owner_value(r),humanity_live};return true;
}
static bool fixture_wheel_query(LOPAcqResidentScope*r,LOPAcqResidentGrantQuery*out){
    ++wheel_queries;if(!fixture_acq_current(r))return false;
    *out=(LOPAcqResidentGrantQuery){lop_acq_resident_owner_value(r),wheel_live};return true;
}
static LOPAcqResult fixture_humanity_increase(LOPAcqResidentScope*r,const LOPAcqResidentHumanityQuery*expected,
    const LOPHumanityRequest*p,bool confirmed,LOPAcqClaim claim,void*ctx,LOPHumanityValue*out){
    assert(!lop_humanity_cache.nonce&&!lop_wheel_cache.nonce&&!lop_selected_cache.nonce);
    if(!fixture_acq_current(r)||!lop_acq_resident_owner_same(expected->owner,lop_acq_resident_owner_value(r))||
       !lop_acq_humanity_value_same(expected->value,humanity_live))return LOP_ACQ_STALE;
    assert(confirmed&&p->before_points==humanity_live.points&&p->before_band==humanity_live.band&&
        p->target_band==lop_acq_band(humanity_live.points+p->delta)&&
        p->accepted_band_change==(p->target_band!=p->before_band));
    if(!claim(ctx,p->request,p->token))return LOP_ACQ_ALREADY_CLAIMED;
    assert(!claim(ctx,p->request,p->token)); // existing actual slot claim cannot be repeated
    if(acquisition_refused)return LOP_ACQ_REFUSED;
    ++humanity_writes;humanity_live.points+=p->delta;humanity_live.band=p->target_band;if(p->delta>0)++humanity_live.timer;
    if(acquisition_unknown)return LOP_ACQ_UNKNOWN;
    *out=humanity_live;
    if(acquisition_owner_lost)lop_lifecycle_reset(true);
    return LOP_ACQ_LIVE_DEFERRED_SAVE_PENDING;
}
static LOPAcqResult fixture_wheel_grant(LOPAcqResidentScope*r,const LOPAcqResidentGrantQuery*expected,
    const LOPGrantRequest*p,bool confirmed,LOPAcqClaim claim,void*ctx,LOPGrantValue*out){
    assert(!lop_humanity_cache.nonce&&!lop_wheel_cache.nonce&&!lop_selected_cache.nonce);
    if(!fixture_acq_current(r)||!lop_acq_resident_owner_same(expected->owner,lop_acq_resident_owner_value(r))||
       !lop_acq_grant_value_same(expected->value,wheel_live))return LOP_ACQ_STALE;
    assert(confirmed&&p->stack_identity==wheel_live.stack&&p->occupied==wheel_live.occupied&&
        p->stored==wheel_live.stored&&p->capacity==wheel_live.capacity&&p->amount<=wheel_live.capacity-wheel_live.occupied);
    if(!claim(ctx,p->request,p->token))return LOP_ACQ_ALREADY_CLAIMED;
    assert(!claim(ctx,p->request,p->token));
    if(acquisition_refused)return LOP_ACQ_REFUSED;
    ++wheel_writes;wheel_live.occupied+=p->amount;
    if(acquisition_unknown)return LOP_ACQ_UNKNOWN;
    *out=wheel_live;
    if(acquisition_owner_lost)lop_lifecycle_reset(true);
    return LOP_ACQ_LIVE_NORMAL_SAVE_PENDING;
}
const LOPAcqCommandOps *fixtureLopAcquisitionOps(void){
    static const LOPAcqCommandOps ops={fixture_acq_begin,fixture_acq_current,lop_acq_resident_owner_value,
        fixture_humanity_query,fixture_wheel_query,fixture_humanity_increase,fixture_wheel_grant};
    return &ops;
}
static void *world = &objects[0], *player = &objects[1], *settings = &objects[2];
static uint32_t thread_id;
static uint8_t initialized, running, exiting, collecting;
static bool playing, local, right_class;
static float dilation;
static int writes, dilation_reads, completed;
static int base_class, derived_class;

static void *object_at(unsigned index) {
    switch (index) {
        case 3: return lop_fighter.player;
        case 4: return &lop_fighter.save;
        case 5: return &lop_fighter.alternate_save;
        case 6: return lop_fixture.component;
        case 7: return lop_fixture.values;
        case 8: return lop_fighter.equipment;
        case 9: return &durability_weapon;
        case 10: return lop_fighter.weapon;
        case 11: return lop_fighter.data;
        case 12: return fdrop; case 13: return fenemy; case 14: return fdeath; case 15: return fmanager;
        case 16: return fsystem; case 17: return finventory; case 18: return fitem; case 19: return fpulse; case 20:return lop_fighter.alternate_weapon;
        default: return &objects[index];
    }
}
static void make_weak(MGTUnrealWeakObject *ref, const void *object) {
    ref->index = -1;
    ref->serial = 0;
    for (unsigned i = 0; i < sizeof objects / sizeof objects[0]; ++i) {
        if (object == object_at(i)) {
            ref->index = (int32_t)i;
            ref->serial = objects[i].serial;
            return;
        }
    }
}
static void *resolve(const MGTUnrealWeakObject *ref) {
    if (ref->index < 0 || (unsigned)ref->index >= sizeof objects / sizeof objects[0]) return NULL;
    Object *obj = &objects[ref->index];
    return !obj->dying && obj->serial == ref->serial ? object_at((unsigned)ref->index) : NULL;
}
bool fixtureLopStructuralClass(void *object,uintptr_t rva) {
    return (rva==0x19acdd4 && object==lop_fixture.component) ||
           (rva==0x19ac364 && object==lop_fixture.values) ||
           (rva==0x1987b6c && (object==&lop_fighter.save || object==&lop_fighter.alternate_save));
}
static bool is_game_world(const void *obj) { return obj == world; }
static bool has_begun(const void *obj) { return obj == world && playing; }
static void *get_player(const void *obj, int32_t index) {
    assert(obj == world && index == 0);
    return player;
}
static bool is_local(const void *obj) { return obj == player && local; }
static void *player_class(void) { return &base_class; }
static void *get_class(const void *obj) { return obj == player ? &derived_class : NULL; }
static bool is_child(void *child, void *parent) {
    return child == &derived_class && parent == &base_class && right_class;
}
static void *world_settings(const void *obj, bool persistent, bool check) {
    assert(obj == world && !persistent && check);
    return settings;
}
static float get_dilation(const void *obj) {
    assert(obj == world && settings);
    ++dilation_reads;
    return dilation;
}
static void set_dilation(const void *obj, float factor) {
    assert(obj == world && settings);
    ++writes;
    dilation = fminf(factor, 2.0f);
}

static void set_dilation_then_lose_settings(const void *obj,float factor) {
    set_dilation(obj,factor);
    settings=NULL;
}

static void deliver(void) {
    assert(pending);
    bool (^block)(void) = pending;
    pending = NULL;
    assert(block());
    Block_release(block);
}

static MGTUnrealEventGate event_gate;
static unsigned event_services;
static bool signal_during_service;
static void event_service(void) {
    assert(mgt_unreal_is_game_thread(event_gate.api));
    ++event_services;
    if (signal_during_service) {
        signal_during_service = false;
        assert(mgt_unreal_event_request(&event_gate));
        // In-flight demands cannot immediately enqueue a second block.
        assert(!pending);
    }
}

static void event_gate_journey(MGTUnrealAPI *api) {
    event_gate.api = api;
    event_gate.service = event_service;
    assert(!pending && !event_services && !atomic_load(&event_gate.ready));
    // One readiness request; multiple arrivals before delivery coalesce.
    assert(mgt_unreal_event_request(&event_gate));
    assert(mgt_unreal_event_request(&event_gate));
    assert(pending && atomic_load(&event_gate.queued));
    deliver();
    assert(!pending && event_services == 1 && atomic_load(&event_gate.ready));
    assert(atomic_load(&event_gate.requested) == atomic_load(&event_gate.consumed));
    // No event means never schedule. In-flight arrivals get exactly one
    // later callback after ownership is released, not an idle retry.
    assert(mgt_unreal_event_schedule(&event_gate));
    assert(!pending && event_services == 1);
    signal_during_service = true;
    assert(mgt_unreal_event_request(&event_gate));
    deliver();
    assert(pending && event_services == 2);
    deliver();
    assert(!pending && event_services == 3);
    // Stopped UE refuses enqueue without spoofing success or polling.
    running = 0;
    assert(!mgt_unreal_event_request(&event_gate));
    assert(!pending && event_services == 3 && !atomic_load(&event_gate.queued));
    running = 1;
    assert(mgt_unreal_event_request(&event_gate));
    deliver();
    assert(!pending && event_services == 4);
    assert(atomic_load(&event_gate.requested) == atomic_load(&event_gate.consumed));
    puts("lies_of_p_event_gate_ok");
}

#if defined(__arm64__) || defined(__aarch64__)
// An owned, exact-prologue fixture. Both original and static trampoline
// explicitly encode the same four position-independent ARM64 instructions.
__attribute__((used)) static uintptr_t fixture_resume;
__attribute__((used)) static atomic_int fixture_spinning;
static atomic_bool fixture_effect;
__attribute__((used,naked,noinline,aligned(16384))) static int fixture_entry(int value, int spin) {
    __asm__ volatile(".long 0x11000800\n" "nop\n" "nop\n" "nop\n"
                     "cbz w1, 2f\n"
                     "adrp x9, _fixture_spinning@PAGE\n"
                     "add x9, x9, _fixture_spinning@PAGEOFF\n"
                     "mov w10, #1\n" "stlr w10, [x9]\n"
                     "1: ldar w10, [x9]\n" "cbnz w10, 1b\n"
                     "2: ret\n");
}
__attribute__((used,naked,noinline)) static int fixture_trampoline(int value, int spin) {
    __asm__ volatile(".long 0x11000800\n" "nop\n" "nop\n" "nop\n"
                     "adrp x16, _fixture_resume@PAGE\n"
                     "ldr x16, [x16, _fixture_resume@PAGEOFF]\n" "br x16\n");
}
__attribute__((noinline)) static int fixture_wrapper(int value, int spin) {
    if (atomic_load(&fixture_effect)) value *= 2;
    return fixture_trampoline(value,spin);
}
static void *fixture_peer(void *unused) {
    (void)unused;
    assert(fixture_entry(3,1) == 5);
    return NULL;
}
static int fixture_slot_original(int n) {return n+1;}
static int fixture_slot_wrapper(int n) {return n+2;}
static void pinned_slots_journey(void) {
    uintptr_t *page=mmap(NULL,vm_page_size,PROT_READ|PROT_WRITE,MAP_PRIVATE|MAP_ANON,-1,0);
    assert(page!=MAP_FAILED);
    page[0]=page[1]=(uintptr_t)fixture_slot_original;
    assert(mprotect(page,vm_page_size,PROT_READ)==0);
    LOPPinnedSlot slots[]={{(uintptr_t)&page[0],(uintptr_t)fixture_slot_original,(uintptr_t)fixture_slot_wrapper},
                         {(uintptr_t)&page[1],(uintptr_t)fixture_slot_original,(uintptr_t)fixture_slot_wrapper}};
    LOPPinnedSlot invalid[]={slots[0],slots[1]};
    invalid[1].original=(uintptr_t)fixture_slot_wrapper;
    assert(lop_install_pinned_slots(invalid,2,mgt_mailbox_monotonic_ns()+UINT64_C(100000000))==INSTALL_RESTART_REQUIRED);
    assert(page[0]==slots[0].original && page[1]==slots[1].original);
    assert(lop_install_pinned_slots(slots,2,mgt_mailbox_monotonic_ns())==INSTALL_NOT_READY);
    assert(page[0]==slots[0].original && page[1]==slots[1].original);
    assert(lop_install_pinned_slots(slots,2,mgt_mailbox_monotonic_ns()+UINT64_C(1000000000))==0);
    assert(((int(*)(int))page[0])(3)==5 && ((int(*)(int))page[1])(3)==5);
    MGTPatchPages protection;
    assert(mgtPatchPages((uintptr_t)page,2*sizeof(uintptr_t),&protection) && protection.protection==VM_PROT_READ);
    assert(munmap(page,vm_page_size)==0);
    puts("lies_of_p_pinned_data_slots_transaction_ok");
}
static void arm64_entry_journey(void) {
    const uint32_t words[4]={UINT32_C(0x11000800),UINT32_C(0xd503201f),UINT32_C(0xd503201f),UINT32_C(0xd503201f)};
    uint8_t expected[16],wrong[16]; memcpy(expected,words,sizeof expected); memcpy(wrong,expected,sizeof wrong); wrong[0]^=1;
    assert(!memcmp((const void *)fixture_entry,expected,sizeof expected));
    assert(fixture_entry(4,0)==6);
    assert(lop_install_pinned_entry((uintptr_t)fixture_entry,wrong,(uintptr_t)fixture_wrapper,&fixture_resume,
        mgt_mailbox_monotonic_ns()+UINT64_C(100000000))==INSTALL_RESTART_REQUIRED);
    assert(!memcmp((const void *)fixture_entry,expected,sizeof expected));
    pthread_t peer;
    assert(pthread_create(&peer,NULL,fixture_peer,NULL)==0);
    uint64_t end=mgt_mailbox_monotonic_ns()+UINT64_C(1000000000);
    while (!atomic_load(&fixture_spinning)) { assert(mgt_mailbox_monotonic_ns()<end);usleep(1000); }
    // The peer's PC sits on the exact target page; installing must refuse
    // even though its first 16 bytes match and debugging is possible.
    assert(lop_install_pinned_entry((uintptr_t)fixture_entry,expected,(uintptr_t)fixture_wrapper,&fixture_resume,
        mgt_mailbox_monotonic_ns()+UINT64_C(50000000))==INSTALL_NOT_READY);
    assert(!memcmp((const void *)fixture_entry,expected,sizeof expected));
    atomic_store(&fixture_spinning,0);
    assert(pthread_join(peer,NULL)==0);
    assert(lop_install_pinned_entry((uintptr_t)fixture_entry,expected,(uintptr_t)fixture_wrapper,&fixture_resume,
        mgt_mailbox_monotonic_ns()+UINT64_C(1000000000))==0);
    assert(lop_install_or_verify_entry((uintptr_t)fixture_entry,words,(uintptr_t)fixture_wrapper,&fixture_resume,true,0)==0);
    assert(lop_install_or_verify_entry((uintptr_t)fixture_entry,words,(uintptr_t)fixture_entry,&fixture_resume,true,0)==INSTALL_RESTART_REQUIRED);
    assert(!atomic_load(&fixture_effect) && fixture_entry(4,0)==6);
    atomic_store(&fixture_effect,true); assert(fixture_entry(4,0)==10);
    atomic_store(&fixture_effect,false); assert(fixture_entry(4,0)==6);
    puts("lies_of_p_pinned_arm64_entry_safe_point_ok");
}
#endif

static int32_t current_ergo = 1234;
static unsigned economy_reads, economy_writes;
static int32_t balance(void *data) { assert(data == lop_fighter.data); ++economy_reads; return current_ergo; }
static void acquire(void *data, int32_t n) { assert(data == lop_fighter.data && n > 0); ++economy_writes; current_ergo += n; }
static bool spend(void *data, int32_t n) { assert(data == lop_fighter.data && n > 0); ++economy_writes; current_ergo -= n; return true; }

// The production native runtime, not a duplicate routing model. No game
// binary, real character files, process discovery or input is involved.
static void acquire_then_replace_list(void *data, int32_t amount) {
    acquire(data, amount);
    ++objects[7].serial;
}

static int32_t balance_then_replace_save(void *data) {
    int32_t result = balance(data);
    lop_combat_fixture_link(lop_fighter.player, 0x1008, &lop_fighter.alternate_save);
    lop_combat_fixture_link(lop_fighter.data, 0xa0, &lop_fighter.alternate_save);
    return result;
}

static LOPFunctions fixture_runtime(MGTUnrealAPI *ue) {
    LOPFunctions api = {.ue = *ue, .economy = {balance, acquire, spend}};
    api.combat = lop_fixture_combat(&api.stats);
    api.stats.player_class = player_class;
    api.admit_owner=lop_admit_live_owner;
    player = lop_fighter.player;
    MGTUnrealWeakObject owner;
    make_weak(&owner,player);
    memcpy(lop_fixture.component+0xb0,&owner,sizeof owner);
    dilation = 1;
    return api;
}

// Each unknown result here is an independent synthetic scene/session. A
// production mailbox poisons the lease; it cannot replay that request.
static void interrupted_native_mutations(MGTUnrealAPI *ue) {
    LOPFunctions api = fixture_runtime(ue);
    LOPSession session = {0};
    LOPScene scene;
    assert(fixture_read_turn(&api, &session, &scene) && session.token);
    api.economy.balance = balance_then_replace_save;
    unsigned before = economy_writes;
    LOPPacket ergo = {.operation = LOP_ERGO, .speed = 1, .ergo_gain=1,.damage=1,.defense=1,.movement=1,.guard=1,.attack_speed=1,.enemy_anim=1, .value = current_ergo + 100, .binding = session.token};
    assert(lop_command(&api, &session, &ergo, &scene) == LOP_NOT_READY && economy_writes == before);

    api = fixture_runtime(ue);
    session = (LOPSession){0};
    assert(fixture_read_turn(&api, &session, &scene) && session.token);
    api.economy.acquire = acquire_then_replace_list;
    ergo.binding = session.token;
    assert(lop_command(&api, &session, &ergo, &scene) == LOP_UNCONFIRMED && economy_writes == before + 1);
    assert(current_ergo == ergo.value);
    current_ergo -= 100;
    player = &objects[1];
}

static void runtime_journey(MGTUnrealAPI *ue) {
    LOPFunctions api=fixture_runtime(ue);
    LOPSession session={0};
    LOPScene scene;
    unsigned before=economy_writes;
    assert(fixture_read_turn(&api,&session,&scene) && session.token && scene.stats.valid==15 && scene.ergo==1234);
    uint64_t first=session.token;
    assert(fixture_read_turn(&api,&session,&scene) && session.token==first && economy_writes==before);
    lop_fixture.dead=true;
    assert(fixture_read_turn(&api,&session,&scene) && !session.token);
    lop_fixture.dead=false;
    assert(fixture_read_turn(&api,&session,&scene) && session.token && session.token!=first);
    LOPPacket stale={.operation=LOP_ERGO,.speed=1, .ergo_gain=1,.damage=1,.defense=1,.movement=1,.guard=1,.attack_speed=1,.enemy_anim=1,.binding=first};
    assert(lop_command(&api,&session,&stale,&scene)==LOP_CHANGED);
    uint64_t old=session.token;
    lop_combat_fixture_link(player,0x1008,&lop_fighter.alternate_save);
    lop_combat_fixture_link(lop_fighter.data,0xa0,&lop_fighter.alternate_save);
    LOPPacket ergo={.operation=LOP_ERGO,.speed=1, .ergo_gain=1,.damage=1,.defense=1,.movement=1,.guard=1,.attack_speed=1,.enemy_anim=1,.value=11,.binding=old};
    assert(lop_command(&api,&session,&ergo,&scene)==LOP_CHANGED && economy_writes==before);
    assert(session.token && session.token!=old);
    ergo.binding=session.token;
    assert(lop_command(&api,&session,&ergo,&scene)==0 && scene.ergo==11 && economy_writes==before+1);
    player=&objects[1];
}

static void *wrong_mailbox_thread(void *unused) {
    (void)unused;
    assert(!MGT_MAILBOX_ON_GAME_THREAD());
    char diagnostic[128];
    assert(mgtMailboxBeginInstall(diagnostic, sizeof diagnostic) == INSTALL_FAILURE);
    mgtCommandMailboxPump();
    return NULL;
}

static bool fstory=true,fmember=true,fenemyworld=true,faltered=false;
static bool (*item_prior_dead)(void *);
static bool fi_dead(void *p) { return p==fenemy || item_prior_dead(p); }
static bool fi_kind(void *p,LOPItemHookKind kind) {
    switch(kind) {
        case LOP_ITEM_KIND_DROP:return p==fdrop;
        case LOP_ITEM_KIND_SYSTEM:return p==fsystem;
        case LOP_ITEM_KIND_INVENTORY:return p==finventory;
        case LOP_ITEM_KIND_ITEM:return p==fitem||p==fpulse;
        case LOP_ITEM_KIND_PULSE:return p==fpulse;
        case LOP_ITEM_KIND_NPC:return p==fenemy;
        case LOP_ITEM_KIND_DEATH_INFO:return p==fdeath;
        case LOP_ITEM_KIND_OBJECT_MANAGER:return p==fmanager;
        default:return false;
    }
}
static bool fi_story(const LOPItemHookBindings *b) {(void)b;return fstory;}
static void *fi_drop(void){return fdrop;}
static void *fi_system(void){return fsystem;}
static void *fi_manager(void){return fmanager;}
static void *fi_player(void *p){return p==fmanager?player:NULL;}
static void *fi_world(const void *p){return p==fenemy&&!fenemyworld?settings:world;}
static void *fi_death(void *p){return p==fenemy?fdeath:NULL;}
static bool fi_member(void *inv,void *p){return fmember&&inv==finventory&&(p==fitem||p==fpulse);}
static void *fi_common(const void *p){return p==fitem?fcommon:p==fpulse?fpcommon:NULL;}
static unsigned fi_consume_queries, fi_replace_at, fi_mutate_at;
static void *fi_consume(const void *p){
    ++fi_consume_queries;
    if(p==fitem && fi_replace_at==fi_consume_queries) return fchanged_consume;
    if(p==fitem && fi_mutate_at==fi_consume_queries) fconsume[0xe8]=1;
    return p==fitem?fconsume:p==fpulse?fpconsume:NULL;
}
static void *fi_altered(void *p){return faltered&&p==fitem?fpulse:NULL;}
static bool fi_complex(const void *p){(void)p;return false;}
static void *fi_unit(const void *p){(void)p;return NULL;}
static void *fi_pulse(void *p){return p==finventory?fpulse:NULL;}
static int32_t fi_max(const void *p){return p==fpulse?5:0;}
static const uint64_t fi_ordinary_code=UINT64_C(0x0000000100000044),fi_pulse_code=UINT64_C(0x0000000200000045);
static uint64_t fi_name(const char *p){return !strcmp(p,lop_ordinary_items[0].code)?fi_ordinary_code:!strcmp(p,LOP_PULSE_ITEM_CODE)?fi_pulse_code:0;}
static const LOPItemHookBindings fi_bindings={.kind=fi_kind,.story=fi_story,.drop_system=fi_drop,
    .item_system=fi_system,.object_manager=fi_manager,.local_player=fi_player,.actor_world=fi_world,
    .death_info=fi_death,.inventory_has_item=fi_member,.common_info=fi_common,.consume_info=fi_consume,
    .altered_item=fi_altered,.complex_use_main=fi_complex,.complex_unit=fi_unit,.pulse_item=fi_pulse,
    .max_recharge=fi_max,.find_name=fi_name};
static void fi_ptr(unsigned char *p,size_t off,void *v){memcpy(p+off,&v,sizeof v);}
static void fi_i32(unsigned char *p,size_t off,int32_t v){memcpy(p+off,&v,4);}
static int32_t fi_count(unsigned char *p){int32_t x;memcpy(&x,p+0x40,4);return x;}
static void fi_u64(unsigned char *p,size_t off,uint64_t v){memcpy(p+off,&v,8);}
static void fi_setup_item(unsigned char *p,unsigned char *common,unsigned char *consume,uint64_t code,bool pulse){
    fi_ptr(p,0x38,common);fi_i32(p,0x40,3);fi_u64(common,0x28,code);common[0x48]=2;
    common[0x49]=pulse?3:lop_ordinary_items[0].second_category;common[0x12c]=1;common[0x134]=pulse?0:1;
    fi_i32(common,0x138,pulse?99:lop_ordinary_items[0].stock_cap);
    fi_u64(consume,0x38,code);consume[0x9d]=pulse?1:0;fi_i32(consume,0xa0,pulse?0:1);fi_i32(consume,0xa4,pulse?15:1);
}
static int fi_drop_calls,fi_original_amount,fi_consume_calls,fi_approval_calls,fi_mode;
static void fi_original_drop(void *s,const void *n,void *a,int32_t amount){assert(s==fdrop&&n&&a==fenemy);++fi_drop_calls;fi_original_amount=amount;}
static void fi_original_consume(void *s,void *p,int32_t amount){assert(s==fsystem&&amount==1);++fi_consume_calls;fi_i32(p,0x40,fi_count(p)-1);}
static const uintptr_t fi_image=UINT64_C(0x100000000);
static void fi_original_approval(void *s,void *p,int32_t cost,void *actor,bool ui){
    (void)ui;++fi_approval_calls;
    if(fi_mode==1) fi_i32(p,0x40,fi_count(p)-1); // different actual held value before debit => fail closed
    if(fi_mode==2) {
        fi_mode=0;
        lop_item_approval_dispatch(fi_original_approval,&fi_bindings,fi_image,fi_image+0x162a19c,s,fpulse,cost,actor,false);
    }
    lop_item_consume_dispatch(fi_original_consume,&fi_bindings,fi_image,fi_image+LOP_ITEM_APPROVAL_DEBIT_RETURN_RVA,s,p,cost);
    if(fi_mode==3)lop_item_consume_dispatch(fi_original_consume,&fi_bindings,fi_image,fi_image+LOP_ITEM_APPROVAL_DEBIT_RETURN_RVA,s,p,cost);
}
static void item_dispatch_journey(void){
    assert(session.token&&lop_event_binding.token==session.token);
    item_prior_dead=api.stats.is_dead;api.stats.is_dead=fi_dead;
    fi_ptr(fsystem,0x180,finventory);fi_setup_item(fitem,fcommon,fconsume,fi_ordinary_code,false);
    fi_setup_item(fpulse,fpcommon,fpconsume,fi_pulse_code,true);
    MGTUnrealWeakObject w;make_weak(&w,fenemy);memcpy(fdeath+0x28,&w,8);make_weak(&w,player);memcpy(fdeath+0x1f0,&w,8);fdeath[0x261]=1;
    atomic_store(&lop_stat_effects,LOP_EFFECT_ERGO_GAIN);assert(!lop_item_ergo_factor_set(10.01f));assert(lop_item_ergo_factor_set(10));assert(lop_item_ergo_factor_set(2.5f));
    lop_enemy_ergo_dispatch(fi_original_drop,&fi_bindings,fi_image,fi_image+LOP_ITEM_ENEMY_RETURN_RVA,fdrop,&w,fenemy,42);
    assert(fi_drop_calls==1&&fi_original_amount==105);
    lop_enemy_ergo_dispatch(fi_original_drop,&fi_bindings,fi_image,fi_image+0x1527054,fdrop,&w,fenemy,42);assert(fi_drop_calls==2&&fi_original_amount==42);
    fdeath[0x261]=0;lop_enemy_ergo_dispatch(fi_original_drop,&fi_bindings,fi_image,fi_image+LOP_ITEM_ENEMY_RETURN_RVA,fdrop,&w,fenemy,42);assert(fi_drop_calls==3&&fi_original_amount==42);fdeath[0x261]=1;
    make_weak(&w,fenemy);memcpy(fdeath+0x1f0,&w,8);lop_enemy_ergo_dispatch(fi_original_drop,&fi_bindings,fi_image,fi_image+LOP_ITEM_ENEMY_RETURN_RVA,fdrop,&w,fenemy,42);assert(fi_drop_calls==4&&fi_original_amount==42);make_weak(&w,player);memcpy(fdeath+0x1f0,&w,8);
    fstory=false;lop_enemy_ergo_dispatch(fi_original_drop,&fi_bindings,fi_image,fi_image+LOP_ITEM_ENEMY_RETURN_RVA,fdrop,&w,fenemy,42);assert(fi_drop_calls==5&&fi_original_amount==42);fstory=true;
    fenemyworld=false;lop_enemy_ergo_dispatch(fi_original_drop,&fi_bindings,fi_image,fi_image+LOP_ITEM_ENEMY_RETURN_RVA,fdrop,&w,fenemy,42);assert(fi_drop_calls==6&&fi_original_amount==42);fenemyworld=true;
    lop_enemy_ergo_dispatch(fi_original_drop,&fi_bindings,fi_image,fi_image+LOP_ITEM_ENEMY_RETURN_RVA,fdrop,&w,fenemy,500000000);assert(fi_drop_calls==7&&fi_original_amount==500000000);
    float invalid=11.0f;uint32_t invalid_bits;memcpy(&invalid_bits,&invalid,4);
    atomic_store(&lop_enemy_ergo_factor_bits,invalid_bits);
    lop_enemy_ergo_dispatch(fi_original_drop,&fi_bindings,fi_image,fi_image+LOP_ITEM_ENEMY_RETURN_RVA,fdrop,&w,fenemy,42);
    assert(fi_drop_calls==8&&fi_original_amount==42);assert(lop_item_ergo_factor_set(2.5f));
    atomic_store(&lop_stat_effects,LOP_EFFECT_CONSUMABLE|LOP_EFFECT_PULSE);
    lop_item_approval_dispatch(fi_original_approval,&fi_bindings,fi_image,fi_image+LOP_ITEM_APPROVAL_ANIM_RETURN_RVA,fsystem,fitem,1,player,false);
    assert(fi_approval_calls==1&&fi_consume_calls==0&&fi_count(fitem)==3&&!lop_active_item_approval.rule);
    lop_item_consume_dispatch(fi_original_consume,&fi_bindings,fi_image,fi_image+LOP_ITEM_APPROVAL_DEBIT_RETURN_RVA,fsystem,fitem,1);
    assert(fi_consume_calls==1&&fi_count(fitem)==2);fi_i32(fitem,0x40,3);
    lop_item_approval_dispatch(fi_original_approval,&fi_bindings,fi_image,fi_image+0x162a19c,fsystem,fitem,1,player,false);
    assert(fi_consume_calls==2&&fi_count(fitem)==2);fi_i32(fitem,0x40,3);
    fi_mode=3;lop_item_approval_dispatch(fi_original_approval,&fi_bindings,fi_image,fi_image+LOP_ITEM_APPROVAL_DIRECT_RETURN_RVA,fsystem,fitem,1,player,true);
    assert(fi_consume_calls==3&&fi_count(fitem)==2);fi_mode=0;fi_i32(fitem,0x40,3);
    fi_mode=1;lop_item_approval_dispatch(fi_original_approval,&fi_bindings,fi_image,fi_image+LOP_ITEM_APPROVAL_ANIM_RETURN_RVA,fsystem,fitem,1,player,false);
    assert(fi_consume_calls==4&&fi_count(fitem)==1);fi_mode=0;fi_i32(fitem,0x40,3);
    fi_mode=2;lop_item_approval_dispatch(fi_original_approval,&fi_bindings,fi_image,fi_image+LOP_ITEM_APPROVAL_DIRECT_RETURN_RVA,fsystem,fitem,1,player,true);
    assert(fi_consume_calls==5&&fi_count(fitem)==3&&fi_count(fpulse)==2);fi_mode=0;fi_i32(fpulse,0x40,3);
    faltered=true;lop_item_approval_dispatch(fi_original_approval,&fi_bindings,fi_image,fi_image+LOP_ITEM_APPROVAL_ANIM_RETURN_RVA,fsystem,fitem,1,player,false);assert(fi_consume_calls==6&&fi_count(fitem)==2);faltered=false;fi_i32(fitem,0x40,3);
    fconsume[0xe8]=1;lop_item_approval_dispatch(fi_original_approval,&fi_bindings,fi_image,fi_image+LOP_ITEM_APPROVAL_ANIM_RETURN_RVA,fsystem,fitem,1,player,false);assert(fi_consume_calls==7&&fi_count(fitem)==2);fconsume[0xe8]=0;fi_i32(fitem,0x40,3);
    fmember=false;lop_item_approval_dispatch(fi_original_approval,&fi_bindings,fi_image,fi_image+LOP_ITEM_APPROVAL_ANIM_RETURN_RVA,fsystem,fitem,1,player,false);assert(fi_consume_calls==8&&fi_count(fitem)==2);fmember=true;fi_i32(fitem,0x40,3);
    lop_item_approval_dispatch(fi_original_approval,&fi_bindings,fi_image,fi_image+LOP_ITEM_APPROVAL_ANIM_RETURN_RVA,fsystem,fpulse,1,player,false);assert(fi_consume_calls==8&&fi_count(fpulse)==3);
    atomic_store(&lop_stat_effects,LOP_EFFECT_CONSUMABLE);lop_item_approval_dispatch(fi_original_approval,&fi_bindings,fi_image,fi_image+LOP_ITEM_APPROVAL_ANIM_RETURN_RVA,fsystem,fpulse,1,player,false);assert(fi_consume_calls==9&&fi_count(fpulse)==2);
    // A new physically different ConsumeInfo row with matching values, or a
    // changed native flag in the same row, invalidates the final same-event
    // policy fence after an otherwise valid initial and inner-scope proof.
    fi_i32(fitem,0x40,3);memcpy(fchanged_consume,fconsume,sizeof fconsume);
    fi_consume_queries=0;fi_replace_at=6;
    lop_item_approval_dispatch(fi_original_approval,&fi_bindings,fi_image,fi_image+LOP_ITEM_APPROVAL_ANIM_RETURN_RVA,fsystem,fitem,1,player,false);
    assert(fi_consume_queries==6&&fi_consume_calls==10&&fi_count(fitem)==2);fi_replace_at=0;
    fi_i32(fitem,0x40,3);fi_consume_queries=0;fi_mutate_at=6;
    lop_item_approval_dispatch(fi_original_approval,&fi_bindings,fi_image,fi_image+LOP_ITEM_APPROVAL_ANIM_RETURN_RVA,fsystem,fitem,1,player,false);
    assert(fi_consume_queries==6&&fi_consume_calls==11&&fi_count(fitem)==2);fi_mutate_at=0;fconsume[0xe8]=0;
    atomic_store(&lop_stat_effects,0);assert(lop_item_ergo_factor_set(1));api.stats.is_dead=item_prior_dead;
    assert(!lop_active_item_approval.rule);
    puts("lies_of_p_item_native_dispatch_scopes_ok");
}

static bool fixture_health_verified=true;
bool fixtureLopKeepHealthVerified(void){return fixture_health_verified;}
static unsigned consume_original_calls;
static bool fixture_consume_original(void *component, uint32_t stat, int32_t cost, bool exceptional) {
    (void)component; (void)stat; (void)cost; (void)exceptional;
    ++consume_original_calls;
    return false;
}
// Only UE-facing hit witness is synthetic. Invoke the real finite outer
// scope helpers and inner ConsumeStat dispatcher with exact LR, owner,
// lease, source predicate and generation. Native outer original and its
// feedback continue once even when actual HP debit is suppressed.
typedef struct {
    LOPStatHookScope scope;
    LOPOrdinaryHitWitness witness;
    uintptr_t image,lr;
    void *component;
    int32_t cost;
    bool exceptional,abnormal,bypass,nested,rearm,skipped;
    unsigned outer_calls,reactions;
} FixtureHealthEvent;
static bool fixture_health_source_current(void *raw){
    FixtureHealthEvent *f=raw;
    return !f->bypass&&lop_stat_hook_current(&f->scope)&&
       (f->abnormal?lop_abnormal_invul_call(f->image,f->image+LOP_ABNORMAL_INVUL_CALL_LR,f->cost,
          f->witness.received_actor,f->witness.attacker):lop_damage_native_health_hit(f->witness));
}
static LOPNativeDamageResult fixture_health_direct_original(void *actor,const void *params){
    FixtureHealthEvent *f=(FixtureHealthEvent*)params;
    assert(actor==f->witness.received_actor);++f->outer_calls;
    if(f->nested){
        FixtureHealthEvent unknown=*f;unknown.nested=unknown.rearm=false;unknown.witness.attacker=NULL;
        unknown.outer_calls=unknown.reactions=0;
        LOPNativeDamageResult result=lop_health_direct_invoke(NULL,fixture_health_direct_original,actor,&unknown);
        assert(result.words[0]==10&&!unknown.skipped&&unknown.outer_calls==1&&unknown.reactions==1);
    }
    if(f->rearm){
        uint64_t token=session.token,generation=lop_health_source_generation;
        lop_event_admit_policy(0,1,true);lop_event_admit_policy(1,1,true);
        assert(session.token==token&&lop_health_source_generation>generation&&(atomic_load(&lop_stat_effects)&LOP_EFFECT_KEEP_HEALTH));
    }
    f->skipped=lop_consume_dispatch(fixture_consume_original,f->image,f->lr,f->component,1,f->cost,f->exceptional);
    ++f->reactions;
    return (LOPNativeDamageResult){{(uint32_t)f->cost,0,0,0,0}};
}
static FixtureHealthEvent *fixture_abnormal_health_event;
static void fixture_health_abnormal_original(void *actor,int32_t amount,void *source){
    FixtureHealthEvent *f=fixture_abnormal_health_event;
    assert(f&&amount==f->cost&&source==f->witness.attacker);
#if defined(__arm64__) || defined(__aarch64__)
    // Only KeepHealth bit0 is armed here; even the actual native exact
    // Invincible query bridge must preserve a false original result.
    if(!(atomic_load(&lop_stat_effects)&LOP_EFFECT_INVULNERABLE))
        assert(!lop_abnormal_invul_query_after_native(f->image+LOP_ABNORMAL_INVUL_QUERY_LR,actor,1,false));
#endif
    (void)fixture_health_direct_original(actor,f);
}
static FixtureHealthEvent fixture_health_event(uintptr_t image,uintptr_t lr,void *component,int32_t cost,bool exceptional){
    return (FixtureHealthEvent){.image=image,.lr=lr,.component=component,.cost=cost,.exceptional=exceptional,
        .abnormal=lr-image==0x13d1e38,
        .witness={.received_actor=player,.attacker=&objects[8],.context_attacker=&objects[8],.context_victim=player,
            .skill=11,.context_skill=11,.row_skill=11,.skill_type=1}};
}
static bool fixture_health_turn(FixtureHealthEvent *f){
    LOPEventOwner owner;LOPHealthSourceTicket ticket,*admitted=NULL;
    if((atomic_load(&lop_stat_effects)&LOP_EFFECT_KEEP_HEALTH)&&lop_stat_hook_scope(&f->scope,f->component,&owner)&&fixture_health_source_current(f)){
        ticket=lop_health_source_ticket(&f->scope,f->lr-f->image,lop_health_source_generation,(LOPOwnerFence){fixture_health_source_current,f});
        admitted=&ticket;
    }
    if(f->abnormal){
        fixture_abnormal_health_event=f;
#if defined(__arm64__) || defined(__aarch64__)
        lop_health_abnormal_invoke(admitted,NULL,&lop_abnormal_invul_active,fixture_health_abnormal_original,
            f->witness.received_actor,f->cost,f->witness.attacker);
#else
        LOPAbnormalInvulTicket *active=NULL;
        lop_health_abnormal_invoke(admitted,NULL,&active,fixture_health_abnormal_original,
            f->witness.received_actor,f->cost,f->witness.attacker);
#endif
        fixture_abnormal_health_event=NULL;
    } else {
        LOPNativeDamageResult result=lop_health_direct_invoke(admitted,fixture_health_direct_original,f->witness.received_actor,f);
        assert(result.words[0]==(uint32_t)f->cost);
    }
    assert(f->outer_calls==1&&f->reactions==1&&!lop_health_source);
    return f->skipped;
}
static bool fixture_scoped_health_consume(uintptr_t image,uintptr_t lr,void *component,int32_t cost,bool exceptional){
    FixtureHealthEvent f=fixture_health_event(image,lr,component,cost,exceptional);
    return fixture_health_turn(&f);
}
static void *fixture_wrong_consume_thread(void *component) {
    assert(!MGT_MAILBOX_ON_GAME_THREAD());
    assert(!lop_consume_dispatch(fixture_consume_original,UINT64_C(0x100000000),UINT64_C(0x1013d1c00),component,1,10,false));
    return NULL;
}
static unsigned consume_owner_queries, close_on_owner_query;
static void *fixture_consume_component(void *player) {
    ++consume_owner_queries;
    if (close_on_owner_query && consume_owner_queries==close_on_owner_query)
        atomic_fetch_or(&active_lease.slot->control,MGT_MAILBOX_CLOSED_FLAG);
    return lop_fixture_component(player);
}
static void consume_hook_dispatch_journey(void) {
    uint64_t image=UINT64_C(0x100000000);
    void *component=lop_fixture.component;
    unsigned before=consume_original_calls;
    assert(!atomic_load(&lop_stat_effects));
    assert(!fixture_scoped_health_consume(image,image+0x13d1c00,component,10,false));
    assert(consume_original_calls==before+1);
    atomic_store(&lop_stat_effects,LOP_EFFECT_KEEP_HEALTH|LOP_EFFECT_STAMINA|LOP_EFFECT_FABLE|LOP_EFFECT_LEGION);
    before=consume_original_calls;
    assert(fixture_scoped_health_consume(image,image+0x13d1c00,component,10,false));
    assert(fixture_scoped_health_consume(image,image+0x13d1e38,component,10,false));
    assert(lop_consume_dispatch(fixture_consume_original,image,image+0x13dde30,component,2,10,false));
    assert(lop_consume_dispatch(fixture_consume_original,image,image+0x123a35c,component,2,10,false));
    assert(lop_consume_dispatch(fixture_consume_original,image,image+0x123a3ac,component,2,10,false));
    assert(lop_consume_dispatch(fixture_consume_original,image,image+0x14d5d4c,component,2,10,false));
    assert(lop_consume_dispatch(fixture_consume_original,image,image+0x15787f4,component,2,10,false));
    assert(lop_consume_dispatch(fixture_consume_original,image,image+0x1580274,component,3,10,false));
    assert(lop_consume_dispatch(fixture_consume_original,image,image+0x15803c0,component,5,10,false));
    assert(consume_original_calls==before);
    // Same actual inner LR is not sufficient: actorless native KillZone
    // and scripted/falling/unknown ordinary shapes must run original.
    assert(!lop_consume_dispatch(fixture_consume_original,image,image+0x13d1c00,component,1,10,false));
    FixtureHealthEvent source=fixture_health_event(image,image+0x13d1c00,component,10,false);
    source.witness.attacker=NULL;source.witness.context_attacker=NULL;
    assert(!fixture_health_turn(&source));
    source=fixture_health_event(image,image+0x13d1c00,component,10,false);source.witness.flags=4;assert(!fixture_health_turn(&source));
    source=fixture_health_event(image,image+0x13d1c00,component,10,false);source.witness.processed_guard=2;assert(!fixture_health_turn(&source));
    source=fixture_health_event(image,image+0x13d1c00,component,10,false);source.witness.flags=1;source.witness.processed_guard=8;
    assert(fixture_health_turn(&source));
    source=fixture_health_event(image,image+0x13d1c00,component,10,false);source.witness.flags=1;source.witness.processed_guard=0x40;
    assert(!fixture_health_turn(&source));
    source=fixture_health_event(image,image+0x13d1e38,component,10,false);source.witness.attacker=NULL;
    assert(!fixture_health_turn(&source));
    source=fixture_health_event(image,image+0x13d1e38,component,10,false);source.bypass=true;
    assert(!fixture_health_turn(&source));
    source=fixture_health_event(image,image+0x13d1c00,component,10,false);source.nested=true;
    assert(fixture_health_turn(&source)); // unknown nested event did not inherit outer authority
    assert(consume_original_calls==before+8);
    before=consume_original_calls;
    // Native explicit CheatManager::Die, unknown origins, mismatched IDs,
    // zero-cost or another actor's component all run original once.
    assert(!lop_consume_dispatch(fixture_consume_original,image,image+0x122c9d4,component,1,100,false));
    assert(!lop_consume_dispatch(fixture_consume_original,image,image+0x13d1c00,component,2,10,false));
    assert(!fixture_scoped_health_consume(image,image+0x13d1c00,component,0,false));
    assert(!fixture_scoped_health_consume(image,image+0x13d1c00,&player,10,false));
    assert(consume_original_calls==before+4);
    // The trainer's own gauge edit returns outside the admitted game sites, so
    // the enabled keep effects above let it reach the original.
    const uintptr_t edit=(uintptr_t)__builtin_return_address(0);
    for(unsigned i=0;i<LOP_STAT_COUNT;++i)
        assert(!lop_consume_dispatch(fixture_consume_original,image,edit,component,lop_stat_ids[i],10,false));
    assert(consume_original_calls==before+8);
    before+=4;
    pthread_t other;
    assert(pthread_create(&other,NULL,fixture_wrong_consume_thread,component)==0 && pthread_join(other,NULL)==0);
    assert(consume_original_calls==before+5);
    // Same address, changed weak pawn identity cannot spend old policy.
    ++objects[3].serial;
    assert(!fixture_scoped_health_consume(image,image+0x13d1c00,component,10,false));
    --objects[3].serial; // owned fixture restores its original test identity
    assert(consume_original_calls==before+6);
    uint64_t epoch=atomic_load(&active_epoch);
    atomic_store(&active_epoch,0);
    assert(!fixture_scoped_health_consume(image,image+0x13d1c00,component,10,false));
    atomic_store(&active_epoch,epoch);
    assert(consume_original_calls==before+7);
    uint64_t hi=active_lease.slot->generation_hi;
    ++active_lease.slot->generation_hi;
    assert(!fixture_scoped_health_consume(image,image+0x13d1c00,component,10,false));
    active_lease.slot->generation_hi=hi;
    uint32_t producer=active_lease.slot->producer_pid,target=active_lease.slot->target_pid;
    active_lease.slot->producer_pid=target;
    assert(!fixture_scoped_health_consume(image,image+0x13d1c00,component,10,false));
    active_lease.slot->producer_pid=producer;
    active_lease.slot->target_pid=producer;
    assert(!fixture_scoped_health_consume(image,image+0x13d1c00,component,10,false));
    active_lease.slot->target_pid=target;
    assert(consume_original_calls==before+10);
    // Measure this exact synthetic native owner path. Close on its LAST
    // stat-component callback, after the last prior fence check. Only the
    // final short admission can refuse here. Restore owned fixture memory
    // afterwards to exercise the independent real close journey below.
    api.stats.stat_component=fixture_consume_component;
    consume_owner_queries=0;
    assert(fixture_scoped_health_consume(image,image+0x13d1c00,component,10,false));
    close_on_owner_query=consume_owner_queries;
    assert(close_on_owner_query>1);
    consume_owner_queries=0;
    uint32_t control=atomic_load(&active_lease.slot->control);
    assert(!fixture_scoped_health_consume(image,image+0x13d1c00,component,10,false));
    assert(consume_owner_queries==close_on_owner_query && (mgt_mailbox_flags(active_lease.slot)&MGT_MAILBOX_CLOSED_FLAG));
    atomic_store(&active_lease.slot->control,control);
    close_on_owner_query=0;
    api.stats.stat_component=lop_fixture_component;
    assert(consume_original_calls==before+11);
    atomic_store(&lop_stat_effects,0);
    assert(!fixture_scoped_health_consume(image,image+0x13d1c00,component,10,false));
    assert(consume_original_calls==before+12);
    puts("lies_of_p_pinned_consume_dispatch_owner_gate_ok");
}

static void *fixture_durability_selected(void *actor) {return actor==player?&durability_weapon:NULL;}
static bool fixture_durability_alternate;
static void *fixture_durability_item(void *weapon) {return weapon==&durability_weapon?(fixture_durability_alternate?lop_fighter.alternate_weapon:lop_fighter.weapon):NULL;}
static void *fixture_durability_weapon_owner(void *weapon) {return weapon==&durability_weapon?player:NULL;}
static bool fixture_durability_kind(void *object,LOPDurabilityKind kind) {
    return object==(kind==LOP_KIND_EQUIPMENT?(void*)lop_fighter.equipment:kind==LOP_KIND_WEAPON?(void*)&durability_weapon:fixture_durability_item(&durability_weapon));
}
static bool fixture_durability_replace,fixture_durability_change_slot;
static unsigned char fixture_durability_slot[0x20];
static bool fixture_durability_read(void *item,int32_t *point) {
    assert(item==lop_fighter.weapon && point);
    *point=25;
    if(fixture_durability_replace) ++objects[10].serial;
    if(fixture_durability_change_slot) {int32_t changed=1;memcpy(fixture_durability_slot+0xc,&changed,sizeof changed);}
    return true;
}
static int32_t fixture_durability_point=25,fixture_durability_max=100;
static bool fixture_durability_bounds(void *item,int32_t *point,int32_t *maximum) {
    assert(item==fixture_durability_item(&durability_weapon) && point && maximum);
    *point=fixture_durability_point;*maximum=fixture_durability_max;
    if(fixture_durability_alternate)memcpy(point,(unsigned char *)item+LOP_WEAPON_ITEM_SHARPNESS_OFFSET,sizeof *point);
    if(fixture_durability_change_slot) {int32_t changed=1;memcpy(fixture_durability_slot+0xc,&changed,sizeof changed);}
    return true;
}
bool fixtureLopDurabilityObserve(LOPScene *scene) {
    LOPDurabilityBindings bindings={{fixture_durability_selected,fixture_durability_item,fixture_durability_weapon_owner,
        fixture_durability_read},fixture_durability_kind};
    return lop_durability_observe_with(scene,&bindings,fixture_durability_bounds);
}
// An edit reads and writes the weapon item's own field.
static bool fixture_durability_memory(void *item,int32_t *point,int32_t *maximum) {
    assert(item==fixture_durability_item(&durability_weapon));
    memcpy(point,(unsigned char *)item+LOP_WEAPON_ITEM_SHARPNESS_OFFSET,sizeof *point);
    *maximum=api.combat.weapon_capacity(item,true,0,true);
    return true;
}
int fixtureLopDurabilitySet(LOPScene *scene,uint64_t expected,int32_t desired) {
    LOPDurabilityBindings bindings={{fixture_durability_selected,fixture_durability_item,fixture_durability_weapon_owner,
        fixture_durability_read},fixture_durability_kind};
    return lop_durability_set_with(scene,&bindings,fixture_durability_memory,expected,desired);
}
int fixtureLopDurabilitySetMaximum(LOPScene *scene,uint64_t expected,int32_t desired) {
    LOPDurabilityBindings bindings={{fixture_durability_selected,fixture_durability_item,fixture_durability_weapon_owner,
        fixture_durability_read},fixture_durability_kind};
    return lop_durability_set_maximum_with(scene,&bindings,fixture_durability_memory,expected,desired);
}
static unsigned fixture_durability_calls;
static int32_t fixture_durability_cost;
static void fixture_durability_normal(void *item,int32_t cost,bool can_break,bool *consumed,void *weapon) {
    assert(item==lop_fighter.weapon && can_break && consumed && weapon==NULL);
    ++fixture_durability_calls;fixture_durability_cost=cost;*consumed=true;
}
static void fixture_durability_abnormal(void *item,int32_t cost) {
    assert(item==lop_fighter.weapon);++fixture_durability_calls;fixture_durability_cost=cost;
}
static void durability_direct_hook_journey(void) {
    LOPDurabilityBindings bindings={{fixture_durability_selected,fixture_durability_item,fixture_durability_weapon_owner,
        fixture_durability_read},fixture_durability_kind};
    uintptr_t image=UINT64_C(0x100000000);
    bool consumed=false;
    memset(fixture_durability_slot,0,sizeof fixture_durability_slot);
    lop_combat_fixture_link(lop_fighter.equipment,LOP_EQUIPMENT_SLOT_STATE_OFFSET,fixture_durability_slot);
    lop_durability_normal_dispatch(fixture_durability_normal,&bindings,image,image+0x14d5f10,lop_fighter.weapon,7,true,&consumed,NULL);
    assert(fixture_durability_cost==7 && consumed && fixture_durability_calls==1);
    atomic_store(&lop_stat_effects,LOP_EFFECT_DURABILITY);
    lop_durability_normal_dispatch(fixture_durability_normal,&bindings,image,image+0x14d5f10,lop_fighter.weapon,7,true,&consumed,NULL);
    assert(fixture_durability_cost==0 && fixture_durability_calls==2);
    lop_durability_abnormal_dispatch(fixture_durability_abnormal,&bindings,image,image+0x1251918,lop_fighter.weapon,9);
    assert(fixture_durability_cost==0 && fixture_durability_calls==3);
    // Shared BP wrapper isn't positive runtime context proof.
    lop_durability_normal_dispatch(fixture_durability_normal,&bindings,image,image+0x18e3ce8,lop_fighter.weapon,7,true,&consumed,NULL);
    assert(fixture_durability_cost==7 && fixture_durability_calls==4);
    fixture_durability_replace=true;
    lop_durability_normal_dispatch(fixture_durability_normal,&bindings,image,image+0x14d5f10,lop_fighter.weapon,7,true,&consumed,NULL);
    assert(fixture_durability_cost==7 && fixture_durability_calls==5);
    fixture_durability_replace=false;
    lop_combat_fixture_link(lop_fighter.equipment,LOP_EQUIPMENT_SLOT_STATE_OFFSET,(void*)1);
    lop_durability_normal_dispatch(fixture_durability_normal,&bindings,image,image+0x14d5f10,lop_fighter.weapon,7,true,&consumed,NULL);
    assert(fixture_durability_cost==7 && fixture_durability_calls==6);
    lop_combat_fixture_link(lop_fighter.equipment,LOP_EQUIPMENT_SLOT_STATE_OFFSET,fixture_durability_slot);
    int32_t invalid=-1;memcpy(fixture_durability_slot+0xc,&invalid,sizeof invalid);
    lop_durability_normal_dispatch(fixture_durability_normal,&bindings,image,image+0x14d5f10,lop_fighter.weapon,7,true,&consumed,NULL);
    assert(fixture_durability_cost==7 && fixture_durability_calls==7);
    int32_t index=0;memcpy(fixture_durability_slot+0xc,&index,sizeof index);
    fixture_durability_change_slot=true;
    lop_durability_normal_dispatch(fixture_durability_normal,&bindings,image,image+0x14d5f10,lop_fighter.weapon,7,true,&consumed,NULL);
    assert(fixture_durability_cost==7 && fixture_durability_calls==8);
    fixture_durability_change_slot=false;
    memcpy(fixture_durability_slot+0xc,&index,sizeof index);
    atomic_store(&lop_stat_effects,0);
    LOPScene observed;lop_resolve(&api,&session,&observed);
    fixture_durability_point=25;fixture_durability_max=100;
    assert(fixtureLopDurabilityObserve(&observed) && observed.combat.can_repair &&
           observed.combat.sharpness==25 && observed.combat.max_sharpness==100);
    fixture_durability_point=0;
    assert(fixtureLopDurabilityObserve(&observed) && observed.combat.can_repair && observed.combat.sharpness==0);
    fixture_durability_point=101;
    assert(!fixtureLopDurabilityObserve(&observed) && !observed.combat.can_repair);
    fixture_durability_point=25;fixture_durability_change_slot=true;
    assert(!fixtureLopDurabilityObserve(&observed) && !observed.combat.can_repair);
    fixture_durability_change_slot=false;
    index=0;memcpy(fixture_durability_slot+0xc,&index,sizeof index);
    puts("lies_of_p_pinned_direct_durability_dispatch_partial_ok");
}

#if defined(__arm64__) || defined(__aarch64__)
static unsigned fixture_ready_calls,fixture_end_calls,fixture_death_calls;
static bool fixture_init_complete,fixture_load_result;
static unsigned fixture_load_calls;
static bool fixture_load_original(void *self,const void *name,bool success,uint8_t type,void *save) {
    assert(self==lop_fighter.data && !name && success && save==&lop_fighter.save);
    ++fixture_load_calls;
    if(type==2) assert(!lop_event_binding.token && !atomic_load(&lop_stat_effects));
    return fixture_load_result;
}
static void fixture_ready_original(void *actor) {
    assert(actor==player);
    ++fixture_ready_calls;
    ((uint8_t*)actor)[0xfb0]=fixture_init_complete?0:1;
    ((uint8_t*)actor)[0xfb1]=fixture_init_complete?1:0;
}
static void fixture_death_original(void *actor) {
    assert(actor==player && !lop_event_binding.token && !atomic_load(&lop_stat_effects) && lop_waiting_ready_event);
    ++fixture_death_calls;
}
static void fixture_end_original(void *actor,uint32_t reason) {
    assert(actor==player && reason==3 && !lop_event_binding.token && !atomic_load(&lop_stat_effects));
    ++fixture_end_calls;
}
static void lifecycle_hook_journey(void) {
    // Actual typed wrappers on our owned synthetic pawn. The fake vptr
    // matches the pinned address numerically; no commercial image loaded.
    lop_lifecycle_image=UINT64_C(0x100000000);
    lop_combat_fixture_link(player,0,(void *)(lop_lifecycle_image+LOP_PC_VPTR_RVA));
    lop_pc_ready_original=fixture_ready_original;
    lop_pc_end_original=fixture_end_original;
    lop_pc_death_original=fixture_death_original;
    atomic_store(&lop_lifecycle_installed,true);
    atomic_store(&lop_consume_installed,true);
    atomic_store(&lop_load_installed,true);
    lop_lifecycle_reset(false);
    fixture_init_complete=false;
    lop_pc_ready_entry(player);
    assert(fixture_ready_calls==1 && !lop_event_binding.token);
    fixture_init_complete=true;
    lop_pc_ready_entry(player);
    assert(fixture_ready_calls==2 && lop_event_binding.token);
    uint64_t initial=session.token;
    lop_pc_ready_entry(player);
    assert(fixture_ready_calls==3 && session.token==initial);
    // Re-admission on the identical physical owner rotates the action
    // generation. An in-flight old debit scope must never become valid again.
    atomic_store(&lop_stat_desired,1);
    atomic_store(&lop_stat_effects,LOP_EFFECT_KEEP_HEALTH);
    LOPStatHookScope stale;LOPEventOwner owner;
    assert(lop_stat_hook_scope(&stale,lop_fixture.component,&owner));
    uint64_t old_token=session.token;
    lop_lifecycle_reset(false);
    assert(lop_lifecycle_ready(player,true,false) && session.token!=old_token);
    assert(atomic_load(&lop_stat_effects)&LOP_EFFECT_KEEP_HEALTH);
    assert(!lop_stat_hook_current(&stale) && !lop_stat_effect_current(stale.binding,LOP_EFFECT_KEEP_HEALTH));
    assert(fixture_scoped_health_consume(UINT64_C(0x100000000),UINT64_C(0x1013d1c00),lop_fixture.component,10,false));
    assert(lop_fixture.values[0].current==50);
    assert(lop_lifecycle_ready(player,true,false) && lop_fixture.values[0].current==50);
    atomic_store(&lop_stat_desired,0);
    atomic_store(&lop_stat_effects,0);
    uint64_t before_load=session.token;
    fixture_load_result=true;
    assert(lop_load_game_dispatch(fixture_load_original,lop_fighter.data,NULL,true,1,&lop_fighter.save,false));
    assert(fixture_load_calls==1 && session.token==before_load);
    // Same physical save address, same weak identity, real character-load
    // event still retires token before original delegates can run.
    assert(lop_load_game_dispatch(fixture_load_original,lop_fighter.data,NULL,true,2,&lop_fighter.save,true));
    assert(fixture_load_calls==2 && !session.token && !lop_event_binding.token && lop_waiting_ready_event &&
           !atomic_load(&lop_stat_effects) && lop_pc_ready_marker(player)); // stale marker deliberately stays true
    lop_pc_ready_entry(player);
    assert(session.token && session.token!=before_load && !lop_waiting_ready_event);
    fixture_load_result=false;
    assert(!lop_load_game_dispatch(fixture_load_original,lop_fighter.data,NULL,true,2,&lop_fighter.save,true));
    assert(fixture_load_calls==3 && !session.token && !lop_event_binding.token && lop_waiting_ready_event);
    lop_pc_ready_entry(player);
    assert(session.token);
    uint64_t before_death=session.token;
    lop_pc_death_entry(player);
    assert(fixture_death_calls==1 && !session.token && lop_waiting_ready_event && lop_pc_ready_marker(player));
    // No early OnRespawn inference; actual post-init event only.
    lop_pc_ready_entry(player);
    assert(session.token && session.token!=before_death);
    lop_pc_end_entry(player,3);
    assert(fixture_end_calls==1 && !session.token && !lop_event_binding.token);
    lop_pc_ready_entry(player);
    assert(session.token && !atomic_load(&lop_stat_effects));
    atomic_store(&lop_lifecycle_installed,false);
    atomic_store(&lop_consume_installed,false);
    atomic_store(&lop_load_installed,false);
    atomic_store(&lop_structure_validated,false);
    lop_combat_fixture_link(player,0,NULL);
    puts("lies_of_p_actual_lifecycle_debit_generation_ok");
}
#endif

static int fixture_install(int fd, uint64_t hi, uint64_t lo, uint32_t producer, char *diagnostic, size_t size) {
    int pair[2];
    assert(socketpair(AF_UNIX, SOCK_DGRAM, 0, pair) == 0);
    queued_producer = lop_producer(producer);
    assert(queued_producer.pid == producer);
    assert(mgtMailboxRendezvousInstallSlot(fd, pair[1], hi, lo, producer, diagnostic, size) == 0);
    return pair[0];
}
static void fixture_retire_mapping(MGTMailboxSlot *slot, int producer_fd) {
    assert(close(producer_fd) == 0);
    assert(munmap(slot, sizeof(*slot)) == 0);
    assert(munmap(active_lease.slot, sizeof(*slot)) == 0);
    active_lease = (MailboxLease){0};
    if (active_wake_fd >= 0) { close(active_wake_fd); active_wake_fd = -1; }
}
#if defined(__arm64__) || defined(__aarch64__)
// Owned synthetic UE source and row fixtures, actual existing bridge,
// scope, PutOn receipt and generation code; no commercial image loaded.
static unsigned char inv_status_buff_row[0x240],inv_status_harm_row[0x240],inv_status_durable[0x100];
static unsigned char inv_status_buff_payload[0x30],inv_status_harm_payload[0x30];
static const uint64_t inv_status_buff_key=111,inv_status_harm_key=222,inv_status_prop_key=333;
static LOPAbnormalShared inv_status_member;
static unsigned inv_status_outer_calls,inv_status_build_calls,inv_status_put_calls;
static bool inv_status_nested,inv_status_expect_gate;
static bool inv_status_fixture_kind(void *p,uintptr_t cls) {
    return (p==fdrop&&cls==LOP_ABNORMAL_COMPONENT_RVA)||(p==fmanager&&cls==LOP_ABNORMAL_MANAGER_RVA)||
        (p==fenemy&&cls==LOP_ABNORMAL_VOLUME_CLASS);
}
static bool inv_status_fixture_story(void){return true;}
static bool inv_status_fixture_weak(const void *p,size_t off,void *want){
    MGTUnrealWeakObject w={-1,0};return lop_read_span(p,off,&w,sizeof w)&&resolve(&w)==want;
}
static void *inv_status_fixture_resolve(uint64_t id){
    MGTUnrealWeakObject w={(int32_t)(uint32_t)id,(int32_t)(id>>32)};return resolve(&w);
}
static void *inv_status_fixture_world(const void *p){return p==fenemy?world:NULL;}
static void *inv_status_fixture_manager(void *p){return p==player?fmanager:NULL;}
static void *inv_status_fixture_class(const void *p){return p==fenemy?&base_class:get_class(p);}
static uint64_t inv_status_fixture_name(const char *name){
    if(!strcmp(name,lop_abnormal_buff_rules[0].code))return inv_status_buff_key;
    if(!strcmp(name,lop_abnormal_harm_rules[0].code))return inv_status_harm_key;
    if(!strcmp(name,"PropVolumeSpot"))return inv_status_prop_key;
    return 0;
}
static void *inv_status_fixture_common(const uint64_t *key){
    return *key==inv_status_buff_key?inv_status_buff_row:*key==inv_status_harm_key?inv_status_harm_row:NULL;
}
static bool inv_status_fixture_empty(LOPAbnormalBuildupPayload p){return !p.words[0]&&!p.words[1]&&!p.words[2];}
static bool inv_status_fixture_default(const void *p){return p==inv_status_buff_payload;}
static bool inv_status_fixture_item(void *item,void *actor,unsigned rule,uint64_t code,LOPEventBinding *owner){
    (void)item;(void)actor;(void)rule;(void)code;(void)owner;return false;
}
static const LOPAbnormalBindings inv_status_fixture_bindings={
    lop_read_span,inv_status_fixture_kind,inv_status_fixture_story,inv_status_fixture_weak,inv_status_fixture_resolve,
    inv_status_fixture_world,inv_status_fixture_manager,inv_status_fixture_name,inv_status_fixture_common,
    inv_status_fixture_empty,inv_status_fixture_default,inv_status_fixture_item
};
static void inv_status_fixture_row(unsigned char *row,uint64_t key,const LOPAbnormalStockRule *rule){
    memset(row,0,0x240);memcpy(row+0x38,&key,8);row[0x84]=rule->classification;row[0x85]=rule->activation;row[0x86]=rule->buff_debuff;
    memcpy(row+0xa8,&rule->config_duration_ms,4);memcpy(row+0xbc,&rule->config_tick,4);
    memcpy(row+0xfc,&rule->default_buildup,4);
}
static void inv_status_fixture_build_original(void *component,uint64_t key,int32_t amount,float factor,LOPAbnormalBuildupPayload payload){
    assert(component==fdrop&&key==inv_status_harm_key&&amount==10&&factor==1&&inv_status_fixture_empty(payload));
    ++inv_status_build_calls;
}
static void inv_status_fixture_source_original(void *source){
    assert(source==fenemy);
    ++inv_status_outer_calls;
    assert((lop_inv_status_gate.active!=NULL)==inv_status_expect_gate);
    if(inv_status_expect_gate)assert(lop_inv_status_gate.active->kind==LOP_IVSTATUS_ENV);
    LOPAbnormalBuildupPayload payload={0};
    lop_abnormal_build_with_inv_status(inv_status_fixture_build_original,&inv_status_fixture_bindings,resident_image,
        resident_image+LOP_ABNORMAL_VOLUME_RETURN_RVA,fdrop,inv_status_harm_key,10,1,payload);
    lop_abnormal_build_with_inv_status(inv_status_fixture_build_original,&inv_status_fixture_bindings,resident_image,
        resident_image+LOP_ABNORMAL_VOLUME_RETURN_RVA+4,fdrop,inv_status_harm_key,10,1,payload);
}
static int64_t inv_status_fixture_put_original(void *component,const uint64_t *key,const void *payload){
    assert(component==fdrop&&*key==inv_status_harm_key&&payload==inv_status_harm_payload);++inv_status_put_calls;return 91;
}
static int64_t inv_status_fixture_outer_put(void *component,const uint64_t *key,const void *payload){
    assert(component==fdrop&&*key==inv_status_buff_key&&payload==inv_status_buff_payload);
    uint64_t serial=lop_abnormal_put_serial;
    if(inv_status_nested){
        unsigned calls=inv_status_put_calls;
        assert(lop_abnormal_put_on_with_inv_status(inv_status_fixture_put_original,&inv_status_fixture_bindings,resident_image,
            resident_image+LOP_IVSTATUS_PROP_PUT_RETURN,fdrop,&inv_status_harm_key,inv_status_harm_payload)==LOP_IVSTATUS_REFUSED_UID);
        assert(lop_abnormal_put_serial==serial+1&&inv_status_put_calls==calls);
    }
    int64_t uid=42;MGTUnrealWeakObject owner;make_weak(&owner,fdrop);
    memset(inv_status_durable,0,sizeof inv_status_durable);
    memcpy(inv_status_durable+0x80,&uid,8);memcpy(inv_status_durable+0x10,key,8);memcpy(inv_status_durable+0x44,&owner,sizeof owner);
    inv_status_member=(LOPAbnormalShared){(uintptr_t)inv_status_durable,1};
    LOPAbnormalArray array={(uintptr_t)&inv_status_member,1,1};memcpy(fdrop+0xd0,&array,sizeof array);
    return uid;
}
static void inv_status_bridge_journey(void){
    assert(lop_inv_status_current_verified()&&(atomic_load(&lop_stat_effects)&LOP_EFFECT_INVULNERABLE));
    uint8_t saved_component[sizeof fdrop],saved_manager[sizeof fmanager],saved_source[sizeof fenemy];
    memcpy(saved_component,fdrop,sizeof fdrop);memcpy(saved_manager,fmanager,sizeof fmanager);memcpy(saved_source,fenemy,sizeof fenemy);
    void *old_component=NULL,*old_manager=NULL;
    memcpy(&old_component,(uint8_t*)player+0x8c8,8);memcpy(&old_manager,(uint8_t*)player+0x900,8);
    __typeof__(api.ue.get_class) old_class=api.ue.get_class;api.ue.get_class=inv_status_fixture_class;
    memset(fdrop,0,sizeof fdrop);memset(fmanager,0,sizeof fmanager);memset(fenemy,0,sizeof fenemy);
    lop_combat_fixture_link(player,0x8c8,fdrop);lop_combat_fixture_link(player,0x900,fmanager);
    uint32_t flags=1u<<24;MGTUnrealWeakObject local_id,source_id;make_weak(&local_id,player);make_weak(&source_id,fenemy);
    memcpy(fdrop+0x88,&flags,4);memcpy(fdrop+0xa0,&player,8);memcpy(fdrop+0xc0,&local_id,sizeof local_id);
    memcpy(fmanager+0x88,&flags,4);memcpy(fmanager+0xa0,&player,8);
    uintptr_t fake_vptr=(uintptr_t)fenemy;void *cls=&base_class;float step=1;int32_t count=1;
    memcpy(fenemy,&fake_vptr,8);memcpy(fenemy+0x10,&cls,8);memcpy(fenemy+0x98,&step,4);memcpy(fenemy+0x378,&count,4);
    inv_status_fixture_row(inv_status_buff_row,inv_status_buff_key,&lop_abnormal_buff_rules[0]);
    inv_status_fixture_row(inv_status_harm_row,inv_status_harm_key,&lop_abnormal_harm_rules[0]);
    memset(inv_status_buff_payload,0,sizeof inv_status_buff_payload);memset(inv_status_harm_payload,0,sizeof inv_status_harm_payload);
    int64_t no_target=-1;memcpy(inv_status_harm_payload+0x10,&inv_status_prop_key,8);
    memcpy(inv_status_harm_payload+0x20,&no_target,8);memcpy(inv_status_harm_payload+0x28,&source_id,sizeof source_id);
    const uint32_t original_effects=atomic_load(&lop_stat_effects);
    // Actual new environmental source bridge independently blocks only the
    // positive verified native buildup call, never the source/unknown call.
    inv_status_outer_calls=inv_status_build_calls=inv_status_put_calls=0;
    inv_status_expect_gate=true;assert(!(original_effects&LOP_ABNORMAL_IMMUNITY_EFFECT_BIT));
    lop_abnormal_source_with_inv_status(inv_status_fixture_source_original,&inv_status_fixture_bindings,fenemy,
        LOP_ABNORMAL_VOLUME_CLASS,LOP_ABNORMAL_VOLUME_RETURN_RVA);
    assert(inv_status_outer_calls==1&&inv_status_build_calls==1&&!lop_inv_status_gate.active);
    // Existing bit15 still has independent effective scope when invul OFF.
    atomic_store(&lop_stat_effects,LOP_ABNORMAL_IMMUNITY_EFFECT_BIT);inv_status_expect_gate=false;
    lop_abnormal_source_with_inv_status(inv_status_fixture_source_original,&inv_status_fixture_bindings,fenemy,
        LOP_ABNORMAL_VOLUME_CLASS,LOP_ABNORMAL_VOLUME_RETURN_RVA);
    assert(inv_status_outer_calls==2&&inv_status_build_calls==2&&!lop_inv_status_gate.active);
    atomic_store(&lop_stat_effects,original_effects|LOP_ABNORMAL_DURATION_EFFECT_BIT);
    // Positive control proves the existing native buff receipt can qualify.
    // An actual nested positively qualified harmful refusal advances the same
    // serial, preventing that otherwise-confirmed outer witness publication.
    for(unsigned nested=0;nested<2;++nested){
        LOPAbnormalArray empty={0};memcpy(fdrop+0xd0,&empty,sizeof empty);lop_abnormal_invalidate();
        assert(lop_abnormal_scope(&inv_status_fixture_bindings,fdrop,&(LOPAbnormalScope){0}));
        lop_abnormal_approval=(LOPAbnormalApproval){.owner=lop_event_binding,.component=mgt_unreal_identity(&api.ue,fdrop),
            .code=inv_status_buff_key,.rule=1,.handling=true};
        inv_status_nested=nested;uint64_t prior=lop_abnormal_put_serial;
        assert(lop_abnormal_put_on_with_inv_status(inv_status_fixture_outer_put,&inv_status_fixture_bindings,resident_image,
            resident_image+LOP_ABNORMAL_PUT_ON_RETURN_RVA,fdrop,&inv_status_buff_key,inv_status_buff_payload)==42);
        assert(lop_abnormal_put_serial==prior+1+nested);
        assert(lop_abnormal_buff_witness[0].unique==(nested?0:42));
    }
    assert(!inv_status_put_calls);
    assert(lop_abnormal_put_on_with_inv_status(inv_status_fixture_put_original,&inv_status_fixture_bindings,resident_image,
        resident_image+LOP_IVSTATUS_PROP_PUT_RETURN+4,fdrop,&inv_status_harm_key,inv_status_harm_payload)==91&&inv_status_put_calls==1);
    atomic_store(&lop_stat_effects,original_effects);lop_abnormal_invalidate();lop_inv_status_invalidate();
    api.ue.get_class=old_class;lop_combat_fixture_link(player,0x8c8,old_component);lop_combat_fixture_link(player,0x900,old_manager);
    memcpy(fdrop,saved_component,sizeof fdrop);memcpy(fmanager,saved_manager,sizeof fmanager);memcpy(fenemy,saved_source,sizeof fenemy);
    puts("lies_of_p_invincible_status_existing_bridge_and_nested_put_on_scope_ok");
}
#endif
static int fixture_partial_damage(uintptr_t image,uint64_t deadline) {
    assert(image==resident_image&&deadline==17);
    assert(!lop_damage_base_installed&&!lop_damage_slots_installed);
    lop_damage_base_installed=true;
    return INSTALL_NOT_READY; // deadline reached before the second component
}
static bool optional_partial;
static unsigned optional_reads;
static int fixture_optional_partial_install(uintptr_t image,uint64_t deadline) {
    assert(image==resident_image&&deadline==17);
    optional_partial=true;return INSTALL_FAILURE;
}
static bool fixture_optional_partial(void) {++optional_reads;return optional_partial;}
static void optional_reverify_journey(void) {
    // Historical installed state alone never advertises an optional policy
    // in this lease. A definite initial unsupported optional feature is
    // allowed to stay off; a later failed reverify fences the entire resident.
    atomic_store(&lop_consume_installed,true);atomic_store(&lop_lifecycle_installed,true);atomic_store(&lop_load_installed,true);
    atomic_store(&lop_structure_validated,true);
    atomic_store(&lop_enemy_ergo_installed,true);
    atomic_store(&lop_item_approval_installed,true);atomic_store(&lop_item_consume_installed,true);
    lop_clear_optional_admission();
    assert(lop_event_capabilities()==79); // stale installed bits not current proof
    assert(lop_optional_install_result(INSTALL_FAILURE,false,&lop_current_items_verified)==0 &&
           !lop_current_items_verified && !process_tainted && lop_event_capabilities()==79);
    assert(lop_optional_install_result(0,true,&lop_current_ergo_verified)==0 &&
           lop_current_ergo_verified && (lop_event_capabilities()&LOP_CAP_ERGO_GAIN));
    assert(lop_optional_install_result(INSTALL_RESTART_REQUIRED,true,&lop_current_ergo_verified)==INSTALL_RESTART_REQUIRED &&
           !lop_current_ergo_verified && process_tainted && !lop_event_capabilities());
    // Independent synthetic process cleanup, never a production retry.
    process_tainted=0;lop_clear_optional_admission();
    assert(lop_optional_install_result(INSTALL_FAILURE,false,&lop_current_invul_death_verified)==0&&
           !lop_current_invul_death_verified&&!process_tainted);
    lop_invul_zone_installed=true; // partial earlier native source group
    assert(lop_invulnerability_death_partially_installed()&&!lop_invulnerability_death_ready());
    assert(lop_optional_install_result(INSTALL_RESTART_REQUIRED,lop_invulnerability_death_partially_installed(),&lop_current_invul_death_verified)==
        INSTALL_RESTART_REQUIRED&&process_tainted&&!lop_current_invul_death_verified&&!lop_event_capabilities());
    process_tainted=0;lop_invul_zone_installed=false;lop_clear_optional_admission();
    assert(lop_optional_install_result(INSTALL_FAILURE,false,&lop_current_inv_status_verified)==0&&!process_tainted);
    atomic_store(&lop_inv_status_bp_installed,true);
    assert(lop_inv_status_partially_installed()&&!lop_inv_status_hooks_ready());
    assert(lop_optional_install_result(INSTALL_RESTART_REQUIRED,lop_inv_status_partially_installed(),&lop_current_inv_status_verified)==
        INSTALL_RESTART_REQUIRED&&process_tainted&&!lop_current_inv_status_verified&&!lop_event_capabilities());
    process_tainted=0;atomic_store(&lop_inv_status_bp_installed,false);lop_clear_optional_admission();
    assert(lop_verify_optional_group(17,fixture_partial_damage,
        lop_damage_partially_installed,&lop_current_damage_verified)==INSTALL_RESTART_REQUIRED);
    assert(process_tainted&&!lop_current_damage_verified&&!lop_event_capabilities());
    process_tainted=0;lop_damage_base_installed=false;
    // Refusal before any native change is still merely unavailable.
    bool verified=true;optional_partial=false;optional_reads=0;
    assert(!lop_verify_optional_group(17,NULL,fixture_optional_partial,&verified)&&
           !verified&&!process_tainted&&optional_reads==2);
    assert(lop_verify_optional_group(17,fixture_optional_partial_install,fixture_optional_partial,&verified)==
           INSTALL_RESTART_REQUIRED&&process_tainted&&!verified&&optional_reads==4);
    process_tainted=0;optional_reads=0;
    assert(lop_verify_optional_group(17,NULL,fixture_optional_partial,&verified)==INSTALL_RESTART_REQUIRED&&
           process_tainted&&!verified&&optional_reads==1);
    process_tainted=0;
    atomic_store(&lop_consume_installed,false);atomic_store(&lop_lifecycle_installed,false);atomic_store(&lop_load_installed,false);
    atomic_store(&lop_structure_validated,false);atomic_store(&lop_enemy_ergo_installed,false);
    atomic_store(&lop_item_approval_installed,false);atomic_store(&lop_item_consume_installed,false);
    puts("lies_of_p_optional_hook_current_reverification_ok");
}

static void mailbox_journey(MGTUnrealAPI *ue) {
    // Actual file-backed slot and UE execution; explicit synthetic service
    // calls stand in for the socket source (real listener/wakes in direct fixture).
    api = fixture_runtime(ue);
    char path[] = "/tmp/mgt-lop-mailbox-XXXXXX", diagnostic[128];
    int fd = mkstemp(path);
    assert(fd >= 0 && unlink(path) == 0 && fchmod(fd, 0600) == 0);
    assert(ftruncate(fd, sizeof(MGTMailboxSlot)) == 0);
    MGTMailboxSlot *slot = mmap(NULL, sizeof(*slot), PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    assert(slot != MAP_FAILED);
    uint64_t hi = 41, lo = 42;
    uint32_t producer = (uint32_t)getppid();
    assert(producer && producer != (uint32_t)getpid());
    assert(mgt_mailbox_init(slot, hi, lo, producer, (uint32_t)getpid()) == MGT_MAILBOX_OK);
    assert(MGT_MAILBOX_ON_GAME_THREAD());
    int producer_fd = fixture_install(fd, hi, lo, producer, diagnostic, sizeof diagnostic);
    assert(atomic_load(&leased));
    // Initialization/empty notification does not observe or mutate the game.
    unsigned before_reads = lop_fixture.reads[0];
    gameFrame();
    assert(!session.token && lop_fixture.reads[0] == before_reads);
    LOPPacket packet = {.operation = LOP_READ, .speed = 1, .ergo_gain=1,.damage=1,.defense=1,.movement=1,.guard=1,.attack_speed=1,.enemy_anim=1};
    assert(mgt_mailbox_submit(slot, hi, lo, 1, &packet, sizeof packet) == MGT_MAILBOX_OK);
    pthread_t other;
    assert(pthread_create(&other, NULL, wrong_mailbox_thread, NULL) == 0);
    assert(pthread_join(other, NULL) == 0);
    assert(mgt_mailbox_state(slot) == MGT_MAILBOX_POSTED && !atomic_load(&slot->claimed_count));
    gameFrame();
    MGTMailboxReceipt receipt;
    char report[LOP_REPORT_CAPACITY];
    assert(mgt_mailbox_read(slot, hi, lo, 1, &receipt, report, sizeof report) == MGT_MAILBOX_OK);
    assert(receipt.outcome == MGT_MAILBOX_SUCCESS && receipt.status == 0 && session.token);
    assert(mgtMailboxRetirableObservation(&active_lease));
    assert(mgt_mailbox_ack(slot, hi, lo, 1) == MGT_MAILBOX_OK);
    assert(!mgtMailboxRetirableObservation(&active_lease));
    assert(!lop_event_binding.token);
    assert(!lop_lifecycle_ready(player,false,false)); // pre-BeginPlay not a ready event
    assert(!lop_lifecycle_ready(world,true,false)); // not current local pawn
    assert(lop_lifecycle_ready(player,true,false));
    uint64_t observed_token=session.token;
    assert(lop_event_binding.token==observed_token);
    assert(lop_lifecycle_ready(player,true,false) && session.token==observed_token);
    {
        LOPScene measured = {.ergo = current_ergo};
        LOPPacket lock = lop_defaults(), decoded;
        lock.operation = LOP_ERGO_LOCK;
        lock.binding = observed_token;
        lock.value = current_ergo + 2;
        assert(lop_balance_select(&lock, &measured) == LOP_CHANGED);
        --lock.value;
        assert(lop_decode(&lock, sizeof lock, &decoded) && lop_balance_select(&lock, &measured) == 0);
        uint64_t timer = atomic_load(&lop_balance_generation);
        unsigned prior_writes = economy_writes;
        assert(lop_balance_maintain(timer) && economy_writes == prior_writes);
        int32_t old_maximum=lop_fixture.values[0].maximum;
        lop_fixture.values[0].maximum=0;
        assert(lop_balance_maintain(timer) && economy_writes==prior_writes && lop_balance_lock.owner.token==observed_token);
        lop_fixture.values[0].maximum=old_maximum;
        current_ergo += 55;
        assert(lop_balance_maintain(timer) && current_ergo == measured.ergo);
        current_ergo -= 4;
        assert(lop_balance_maintain(timer) && current_ergo == measured.ergo && economy_writes == prior_writes + 2);
        lock.value = 0;
        assert(lop_balance_select(&lock, &measured) == 0);
        ++current_ergo;
        assert(!lop_balance_maintain(timer) && current_ergo == measured.ergo + 1);
        --current_ergo;
        // Keep only the explicitly locked member of a pair on a new owner.
        lop_factor_locks = LOP_CAP_DAMAGE;
        lop_damage_desired = 2; lop_defense_desired = .5f;
        lop_retire_unlocked_factors();
        assert(lop_damage_desired == 2 && lop_defense_desired == 1);
        lop_factor_locks = 0; lop_retire_unlocked_factors();
        assert(lop_damage_desired == 1);
        puts("lies_of_p_balance_owner_and_independent_multiplier_locks_ok");
    }
    item_dispatch_journey();
    consume_hook_dispatch_journey();
    for(unsigned index=6;index<=7;++index) {
        uint64_t prior=session.token;
        ++objects[index].serial;
        atomic_store(&lop_stat_effects,LOP_EFFECT_KEEP_HEALTH);
        // Same-address replacement with different serial is not the old
        // effect owner; old already-queued actions never reach recovery.
        assert(!fixture_scoped_health_consume(UINT64_C(0x100000000),UINT64_C(0x1013d1c00),lop_fixture.component,10,false));
        LOPPacket stale={.operation=LOP_ERGO,.speed=1, .ergo_gain=1,.damage=1,.defense=1,.movement=1,.guard=1,.attack_speed=1,.enemy_anim=1,.binding=prior};
        LOPScene changed;
        assert(lop_command(&api,&session,&stale,&changed)==LOP_CHANGED && session.token!=prior);
        assert(lop_lifecycle_ready(player,true,false) && lop_event_binding.token==session.token);
        assert(!atomic_load(&lop_stat_effects));
    }
    // Retire on a real synthetic lifecycle event before old pointers can
    // be used, then only a verified owner-ready event can admit the new identity.
    lop_lifecycle_reset(false);
    assert(!lop_event_binding.token && !atomic_load(&lop_stat_effects));
    assert(!lop_lifecycle_ready(player,false,false));
    assert(lop_lifecycle_ready(player,true,false) && session.token && session.token!=observed_token);
#if defined(__arm64__) || defined(__aarch64__)
    lifecycle_hook_journey();
    durability_direct_hook_journey();
#endif
    uint64_t old = session.token;
    lop_combat_fixture_link(player, 0x1008, &lop_fighter.alternate_save);
    lop_combat_fixture_link(lop_fighter.data, 0xa0, &lop_fighter.alternate_save);
    packet = (LOPPacket){.operation = LOP_ERGO, .speed = 1, .ergo_gain=1,.damage=1,.defense=1,.movement=1,.guard=1,.attack_speed=1,.enemy_anim=1, .binding = old};
    assert(mgt_mailbox_submit(slot, hi, lo, 2, &packet, sizeof packet) == MGT_MAILBOX_OK);
    gameFrame();
    assert(mgt_mailbox_read(slot, hi, lo, 2, &receipt, report, sizeof report) == MGT_MAILBOX_OK);
    assert(receipt.outcome == MGT_MAILBOX_ERROR && receipt.status == LOP_CHANGED && !process_tainted);
    assert(mgt_mailbox_ack(slot, hi, lo, 2) == MGT_MAILBOX_OK);
    // Synthetic actual replacement-ready event after stale owner refusal.
    assert(lop_waiting_ready_event);
    lop_waiting_ready_event=false;
    assert(lop_lifecycle_ready(player,true,false) && session.token!=old);
    lop_fixture.values[3].maximum = 0;
    packet = (LOPPacket){.operation = 3, .speed = 1, .ergo_gain=1,.damage=1,.defense=1,.movement=1,.guard=1,.attack_speed=1,.enemy_anim=1, .binding = session.token};
    assert(mgt_mailbox_submit(slot, hi, lo, 3, &packet, sizeof packet) == MGT_MAILBOX_OK);
    gameFrame();
    assert(mgt_mailbox_read(slot, hi, lo, 3, &receipt, report, sizeof report) == MGT_MAILBOX_OK);
    assert(receipt.outcome == MGT_MAILBOX_ERROR && receipt.status == LOP_INVALID && !process_tainted);
    assert(mgtMailboxStatusProvesUnevaluated(receipt.status));
    assert(mgt_mailbox_ack(slot, hi, lo, 3) == MGT_MAILBOX_OK);
    lop_fixture.values[3] = (LOPStatValue){20, 150};
    packet = lop_defaults(); packet.boosts[0] = 22;
    assert(mgt_mailbox_submit(slot, hi, lo, 4, &packet, sizeof packet) == MGT_MAILBOX_OK);
    gameFrame();
    assert(mgt_mailbox_read(slot, hi, lo, 4, &receipt, report, sizeof report) == MGT_MAILBOX_OK);
    assert(receipt.outcome == MGT_MAILBOX_ERROR && receipt.status == LOP_EVENT_UNAVAILABLE && lop_fighter.layers[1][3] == 3);
    assert(mgtMailboxStatusProvesUnevaluated(receipt.status));
    assert(mgt_mailbox_ack(slot, hi, lo, 4) == MGT_MAILBOX_OK);
    unsigned prior_reads=lop_fixture.reads[0];
    // No maintenance or idle gauge observation on an unclaimed wake.
    gameFrame();
    assert(lop_fixture.reads[0]==prior_reads);
    // A delayed service after cancellation cannot evaluate its packet.
    packet = (LOPPacket){.operation = LOP_APPLY, .mask=1, .speed = 1, .ergo_gain=1,.damage=1,.defense=1,.movement=1,.guard=1,.attack_speed=1,.enemy_anim=1, .binding = session.token};
    assert(mgt_mailbox_submit(slot, hi, lo, 5, &packet, sizeof packet) == MGT_MAILBOX_OK);
    assert(mgt_mailbox_cancel(slot, hi, lo, 5) == MGT_MAILBOX_OK);
    gameFrame();
    assert(mgt_mailbox_read(slot, hi, lo, 5, &receipt, report, sizeof report) == MGT_MAILBOX_OK);
    assert(receipt.outcome == MGT_MAILBOX_CANCELLED && !receipt.queue_ns && !receipt.execution_ns);
    assert(mgt_mailbox_ack(slot, hi, lo, 5) == MGT_MAILBOX_OK);
#if defined(__arm64__) || defined(__aarch64__)
    // Actual command/receipt routing with synthetic independently qualified
    // hook installation (separate owned patch and typed wrappers above).
    atomic_store(&lop_consume_installed,true);
    atomic_store(&lop_lifecycle_installed,true);
    atomic_store(&lop_load_installed,true);
    lop_combat_fixture_link(player,0,(void *)(lop_lifecycle_image+LOP_PC_VPTR_RVA));
    fixture_init_complete=true;
    // Exact first-live weak OwnerCharacter field must corroborate native
    // component+owner/list/save classes before capability advertisement.
    MGTUnrealWeakObject good_owner,bad_owner;
    memcpy(&good_owner,lop_fixture.component+0xb0,sizeof good_owner);
    bad_owner=good_owner;++bad_owner.serial;
    memcpy(lop_fixture.component+0xb0,&bad_owner,sizeof bad_owner);
    unsigned prior_native_reads[4];memcpy(prior_native_reads,lop_fixture.reads,sizeof prior_native_reads);
    lop_pc_ready_entry(player);
    assert(!lop_event_capabilities() && !lop_event_binding.token &&
           !memcmp(prior_native_reads,lop_fixture.reads,sizeof prior_native_reads));
    memcpy(lop_fixture.component+0xb0,&good_owner,sizeof good_owner);
    lop_pc_ready_entry(player);
    assert(lop_event_capabilities()==79 && lop_event_binding.token);
    fixture_health_verified=false;assert(!(lop_event_capabilities()&1u)&&!(lop_intent_capabilities()&1u));
    fixture_health_verified=true;assert(lop_event_capabilities()&1u);
    uint64_t policy_token=session.token;
    packet=(LOPPacket){.operation=LOP_APPLY,.speed=1, .ergo_gain=1,.damage=1,.defense=1,.movement=1,.guard=1,.attack_speed=1,.enemy_anim=1,.mask=1,.binding=policy_token};
    assert(mgt_mailbox_submit(slot,hi,lo,6,&packet,sizeof packet)==MGT_MAILBOX_OK);
    gameFrame();
    assert(mgt_mailbox_read(slot,hi,lo,6,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_SUCCESS);
    assert(strstr(report,"\"capabilities\":79") && strstr(report,"\"active\":1"));
    assert(atomic_load(&lop_stat_effects)==LOP_EFFECT_KEEP_HEALTH);
    FixtureHealthEvent rearm=fixture_health_event(UINT64_C(0x100000000),UINT64_C(0x1013d1c00),lop_fixture.component,10,false);
    rearm.rearm=true;assert(!fixture_health_turn(&rearm));
    assert(fixture_scoped_health_consume(UINT64_C(0x100000000),UINT64_C(0x1013d1c00),lop_fixture.component,10,false));
    assert(lop_fixture.values[0].current==50);
    assert(mgt_mailbox_ack(slot,hi,lo,6)==MGT_MAILBOX_OK);
    packet.mask=1|2;
    assert(mgt_mailbox_submit(slot,hi,lo,7,&packet,sizeof packet)==MGT_MAILBOX_OK);
    gameFrame();
    assert(mgt_mailbox_read(slot,hi,lo,7,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_SUCCESS);
    assert(strstr(report,"\"active\":3") && atomic_load(&lop_stat_effects)==(LOP_EFFECT_KEEP_HEALTH|LOP_EFFECT_STAMINA));
    assert(fixture_scoped_health_consume(UINT64_C(0x100000000),UINT64_C(0x1013d1c00),lop_fixture.component,10,false));
    assert(mgt_mailbox_ack(slot,hi,lo,7)==MGT_MAILBOX_OK);
    // Current raw fields can still look valid while the list weak identity
    // cannot resolve. The read must retire its token and active projection.
    objects[7].dying=true;
    packet=(LOPPacket){.operation=LOP_READ,.speed=1, .ergo_gain=1,.damage=1,.defense=1,.movement=1,.guard=1,.attack_speed=1,.enemy_anim=1};
    assert(mgt_mailbox_submit(slot,hi,lo,8,&packet,sizeof packet)==MGT_MAILBOX_OK);
    gameFrame();
    assert(mgt_mailbox_read(slot,hi,lo,8,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_SUCCESS);
    assert(strstr(report,"\"binding\":\"0\"") && strstr(report,"\"active\":0") && !atomic_load(&lop_stat_effects)
        && lop_waiting_ready_event && atomic_load(&lop_stat_desired)==3);
    assert(mgt_mailbox_ack(slot,hi,lo,8)==MGT_MAILBOX_OK);
    objects[7].dying=false;
    lop_pc_ready_entry(player);
    assert(session.token && session.token!=policy_token && atomic_load(&lop_stat_effects)==(LOP_EFFECT_KEEP_HEALTH|LOP_EFFECT_STAMINA));
    assert(lop_fixture.values[0].current==50); // re-admission does not heal
    packet=(LOPPacket){.operation=LOP_APPLY,.speed=1, .ergo_gain=1,.damage=1,.defense=1,.movement=1,.guard=1,.attack_speed=1,.enemy_anim=1,.mask=1,.binding=policy_token};
    assert(mgt_mailbox_submit(slot,hi,lo,9,&packet,sizeof packet)==MGT_MAILBOX_OK);
    gameFrame();
    assert(mgt_mailbox_read(slot,hi,lo,9,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_ERROR && receipt.status==LOP_CHANGED);
    assert(atomic_load(&lop_stat_desired)==3 && mgt_mailbox_ack(slot,hi,lo,9)==MGT_MAILBOX_OK);
    packet=lop_defaults();
    assert(mgt_mailbox_submit(slot,hi,lo,10,&packet,sizeof packet)==MGT_MAILBOX_OK);
    gameFrame();
    assert(mgt_mailbox_read(slot,hi,lo,10,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_SUCCESS);
    assert(!atomic_load(&lop_stat_desired) && !atomic_load(&lop_stat_effects) && strstr(report,"\"active\":0"));
    assert(mgt_mailbox_ack(slot,hi,lo,10)==MGT_MAILBOX_OK);
    lop_waiting_ready_event=true;lop_lifecycle_reset(false);lop_pc_ready_entry(player);
    assert(!atomic_load(&lop_stat_effects) && !atomic_load(&lop_stat_desired));
    packet=(LOPPacket){.operation=LOP_APPLY,.speed=1, .ergo_gain=1,.damage=1,.defense=1,.movement=1,.guard=1,.attack_speed=1,.enemy_anim=1,.mask=LOP_INVULNERABILITY,.binding=session.token};
    assert(mgt_mailbox_submit(slot,hi,lo,11,&packet,sizeof packet)==MGT_MAILBOX_OK);
    gameFrame();
    assert(mgt_mailbox_read(slot,hi,lo,11,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_ERROR && receipt.status==LOP_EVENT_UNAVAILABLE);
    assert(!atomic_load(&lop_stat_desired) && !atomic_load(&lop_stat_effects) && mgt_mailbox_ack(slot,hi,lo,11)==MGT_MAILBOX_OK);
    // Explicit world-speed coefficients are native one-shot writes. No
    // idle reapply; default, genuine transition and close restore an exact
    // owned current world, external native values are never overwritten.
    int before_speed=writes;
    packet=(LOPPacket){.operation=LOP_APPLY,.speed=1.5f, .ergo_gain=1,.damage=1,.defense=1,.movement=1,.guard=1,.attack_speed=1,.enemy_anim=1,.binding=session.token};
    assert(mgt_mailbox_submit(slot,hi,lo,12,&packet,sizeof packet)==MGT_MAILBOX_OK);
    gameFrame();
    assert(mgt_mailbox_read(slot,hi,lo,12,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_SUCCESS);
    assert(dilation==1.5f && writes==before_speed+1 && strstr(report,"\"speedOwned\":true"));
    assert(mgt_mailbox_ack(slot,hi,lo,12)==MGT_MAILBOX_OK);
    gameFrame();assert(writes==before_speed+1);
    assert(mgt_mailbox_submit(slot,hi,lo,13,&packet,sizeof packet)==MGT_MAILBOX_OK);gameFrame();
    assert(mgt_mailbox_read(slot,hi,lo,13,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_SUCCESS && writes==before_speed+1);
    assert(mgt_mailbox_ack(slot,hi,lo,13)==MGT_MAILBOX_OK);
    packet=lop_defaults();
    assert(mgt_mailbox_submit(slot,hi,lo,14,&packet,sizeof packet)==MGT_MAILBOX_OK);gameFrame();
    assert(mgt_mailbox_read(slot,hi,lo,14,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_SUCCESS);
    assert(dilation==1 && writes==before_speed+2 && strstr(report,"\"speedOwned\":false") && strstr(report,"\"dilation\":1065353216"));
    assert(mgt_mailbox_ack(slot,hi,lo,14)==MGT_MAILBOX_OK);
    packet=(LOPPacket){.operation=LOP_APPLY,.speed=2, .ergo_gain=1,.damage=1,.defense=1,.movement=1,.guard=1,.attack_speed=1,.enemy_anim=1,.binding=session.token};
    assert(mgt_mailbox_submit(slot,hi,lo,15,&packet,sizeof packet)==MGT_MAILBOX_OK);gameFrame();
    assert(mgt_mailbox_read(slot,hi,lo,15,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_SUCCESS);
    assert(writes==before_speed+3 && dilation==2 && mgt_mailbox_ack(slot,hi,lo,15)==MGT_MAILBOX_OK);
    dilation=0.8f; // independent native game coefficient
    packet=lop_defaults();
    assert(mgt_mailbox_submit(slot,hi,lo,16,&packet,sizeof packet)==MGT_MAILBOX_OK);gameFrame();
    assert(mgt_mailbox_read(slot,hi,lo,16,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_SUCCESS);
    assert(dilation==0.8f && writes==before_speed+3 && strstr(report,"\"speedOwned\":false"));
    assert(mgt_mailbox_ack(slot,hi,lo,16)==MGT_MAILBOX_OK);
    dilation=1; // synthetic native normal state
    packet=(LOPPacket){.operation=LOP_APPLY,.speed=1.5f, .ergo_gain=1,.damage=1,.defense=1,.movement=1,.guard=1,.attack_speed=1,.enemy_anim=1,.binding=session.token};
    assert(mgt_mailbox_submit(slot,hi,lo,17,&packet,sizeof packet)==MGT_MAILBOX_OK);gameFrame();
    assert(mgt_mailbox_read(slot,hi,lo,17,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_SUCCESS);
    assert(dilation==1.5f && writes==before_speed+4 && mgt_mailbox_ack(slot,hi,lo,17)==MGT_MAILBOX_OK);
    lop_waiting_ready_event=true;lop_lifecycle_reset(false);
    assert(dilation==1 && writes==before_speed+5 && !lop_world_speed.owned);
    lop_pc_ready_entry(player);
    assert(dilation==1 && writes==before_speed+5); // no sticky reapply
    packet=(LOPPacket){.operation=LOP_APPLY,.speed=1.5f, .ergo_gain=1,.damage=1,.defense=1,.movement=1,.guard=1,.attack_speed=1,.enemy_anim=1,.binding=session.token};
    assert(mgt_mailbox_submit(slot,hi,lo,18,&packet,sizeof packet)==MGT_MAILBOX_OK);gameFrame();
    assert(mgt_mailbox_read(slot,hi,lo,18,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_SUCCESS);
    assert(dilation==1.5f && writes==before_speed+6 && mgt_mailbox_ack(slot,hi,lo,18)==MGT_MAILBOX_OK);
    puts("lies_of_p_explicit_world_speed_and_restoration_ok");
    // Register synthetic exact native installation witnesses for the new
    // ordinary P0 adapters; use actual command/receipt admission and then
    // the same typed native dispatch functions, not hand-set effects.
    atomic_store(&lop_enemy_ergo_installed,true);
    atomic_store(&lop_item_approval_installed,true);
    atomic_store(&lop_item_consume_installed,true);
    resident_image=lop_durability_image=fi_image; // synthetic exact image admission, no patch request
    lop_durability_normal_installed=lop_durability_abnormal_installed=true;
    assert(lop_event_capabilities()==79); // historical flags alone insufficient
    assert(lop_optional_install_result(0,true,&lop_current_ergo_verified)==0);
    assert(lop_optional_install_result(0,true,&lop_current_items_verified)==0);
    assert(lop_optional_install_result(0,true,&lop_current_durability_verified)==0);
    fixture_durability_point=25;fixture_durability_max=100;
    packet=(LOPPacket){.operation=LOP_APPLY,.speed=1.5f,.ergo_gain=2.5f,.reserved=LOP_CAP_ERGO_GAIN,.damage=1,.defense=1,.movement=1,.guard=1,.attack_speed=1,.enemy_anim=1,
        .mask=LOP_REPAIR|LOP_ORDINARY_CONSUMABLES|LOP_PULSE_CELLS,.binding=session.token};
    assert(mgt_mailbox_submit(slot,hi,lo,19,&packet,sizeof packet)==MGT_MAILBOX_OK);gameFrame();
    assert(mgt_mailbox_read(slot,hi,lo,19,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_SUCCESS);
    assert(strstr(report,"\"capabilities\":1887") && strstr(report,"\"active\":1552") &&
           strstr(report,"\"ergoGain\":1075838976") && strstr(report,"\"sharpness\":25") && strstr(report,"\"durabilityOrdinaryVerified\":false"));
    lop_durability_bp_installed=true; // historical entry is not current proof
    assert(!lop_current_durability_bp_verified);
    assert(!lop_optional_install_result(0,true,&lop_current_durability_bp_verified));
    assert(lop_item_ergo_factor()==2.5f && lop_ergo_desired()==2.5f && mgt_mailbox_ack(slot,hi,lo,19)==MGT_MAILBOX_OK);
    int prior_drops=fi_drop_calls,prior_debits=fi_consume_calls;
    item_prior_dead=api.stats.is_dead;api.stats.is_dead=fi_dead;
    MGTUnrealWeakObject death_owner;make_weak(&death_owner,player);memcpy(fdeath+0x1f0,&death_owner,8);
    make_weak(&death_owner,fenemy);memcpy(fdeath+0x28,&death_owner,8);fdeath[0x261]=1;
    lop_enemy_ergo_dispatch(fi_original_drop,&fi_bindings,fi_image,fi_image+LOP_ITEM_ENEMY_RETURN_RVA,fdrop,&death_owner,fenemy,42);
    assert(fi_drop_calls==prior_drops+1 && fi_original_amount==105);
    fi_i32(fitem,0x40,3);fi_i32(fpulse,0x40,3);
    lop_item_approval_dispatch(fi_original_approval,&fi_bindings,fi_image,fi_image+LOP_ITEM_APPROVAL_DIRECT_RETURN_RVA,fsystem,fitem,1,player,true);
    lop_item_approval_dispatch(fi_original_approval,&fi_bindings,fi_image,fi_image+LOP_ITEM_APPROVAL_ANIM_RETURN_RVA,fsystem,fpulse,1,player,false);
    assert(fi_consume_calls==prior_debits && fi_count(fitem)==3 && fi_count(fpulse)==3);
    api.stats.is_dead=item_prior_dead;
    LOPDurabilityBindings db={{fixture_durability_selected,fixture_durability_item,fixture_durability_weapon_owner,fixture_durability_read},fixture_durability_kind};
    bool consumed=false;
    lop_durability_normal_dispatch(fixture_durability_normal,&db,fi_image,fi_image+0x14d5f10,lop_fighter.weapon,7,true,&consumed,NULL);
    assert(fixture_durability_cost==0 && consumed);
    fixture_durability_point=0;
    packet=(LOPPacket){.operation=LOP_READ,.speed=1,.ergo_gain=1,.damage=1,.defense=1,.movement=1,.guard=1,.attack_speed=1,.enemy_anim=1};
    assert(mgt_mailbox_submit(slot,hi,lo,20,&packet,sizeof packet)==MGT_MAILBOX_OK);gameFrame();
    assert(mgt_mailbox_read(slot,hi,lo,20,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_SUCCESS);
    assert(strstr(report,"\"active\":1536") && strstr(report,"\"sharpness\":0") && strstr(report,"\"durabilityOrdinaryVerified\":true") && mgt_mailbox_ack(slot,hi,lo,20)==MGT_MAILBOX_OK);
    uint64_t old_item_token=session.token;
    lop_waiting_ready_event=true;lop_lifecycle_reset(false);
    assert(lop_item_ergo_factor()==1 && lop_ergo_desired()==2.5f && !atomic_load(&lop_stat_effects) && dilation==1);
    lop_pc_ready_entry(player);
    assert(session.token!=old_item_token && lop_item_ergo_factor()==2.5f && dilation==1);
    packet=(LOPPacket){.operation=LOP_APPLY,.speed=1,.ergo_gain=3,.damage=1,.defense=1,.movement=1,.guard=1,.attack_speed=1,.enemy_anim=1,.binding=old_item_token};
    assert(mgt_mailbox_submit(slot,hi,lo,21,&packet,sizeof packet)==MGT_MAILBOX_OK);gameFrame();
    assert(mgt_mailbox_read(slot,hi,lo,21,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_ERROR && receipt.status==LOP_CHANGED);
    assert(lop_item_ergo_factor()==2.5f && mgt_mailbox_ack(slot,hi,lo,21)==MGT_MAILBOX_OK);
    packet=lop_defaults();
    assert(mgt_mailbox_submit(slot,hi,lo,22,&packet,sizeof packet)==MGT_MAILBOX_OK);gameFrame();
    assert(mgt_mailbox_read(slot,hi,lo,22,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_SUCCESS);
    assert(!atomic_load(&lop_stat_effects) && !atomic_load(&lop_stat_desired) && lop_item_ergo_factor()==1 && lop_ergo_desired()==1 && mgt_mailbox_ack(slot,hi,lo,22)==MGT_MAILBOX_OK);
    lop_waiting_ready_event=true;lop_lifecycle_reset(false);lop_pc_ready_entry(player);
    assert(lop_item_ergo_factor()==1 && !atomic_load(&lop_stat_effects));
    // Still-owned speed close witness from the actual independent command.
    packet=(LOPPacket){.operation=LOP_APPLY,.speed=1.5f,.ergo_gain=1,.damage=1,.defense=1,.movement=1,.guard=1,.attack_speed=1,.enemy_anim=1,.binding=session.token};
    assert(mgt_mailbox_submit(slot,hi,lo,23,&packet,sizeof packet)==MGT_MAILBOX_OK);gameFrame();
    assert(mgt_mailbox_read(slot,hi,lo,23,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_SUCCESS && mgt_mailbox_ack(slot,hi,lo,23)==MGT_MAILBOX_OK);
    atomic_store(&lop_enemy_ergo_installed,false);atomic_store(&lop_item_approval_installed,false);atomic_store(&lop_item_consume_installed,false);
    lop_durability_normal_installed=lop_durability_abnormal_installed=false;lop_durability_bp_installed=false;
    resident_image=lop_durability_image=0;
    lop_clear_optional_admission();
    puts("lies_of_p_native_item_ergo_durability_command_receipts_ok");
    atomic_store(&lop_consume_installed,false);
    atomic_store(&lop_lifecycle_installed,false);
    atomic_store(&lop_load_installed,false);
    lop_combat_fixture_link(player,0,NULL);
    puts("lies_of_p_native_policy_capabilities_and_rebind_ok");
#endif
    // The blocked legacy apply must leave no effect to restore on close.
    atomic_store(&lop_stat_effects,LOP_EFFECT_KEEP_HEALTH);
    assert(mgt_mailbox_close(slot, hi, lo) == MGT_MAILBOX_OK);
    // The immediate atomic slot gate bypasses BEFORE a later cleanup callback.
    unsigned before=consume_original_calls;
    assert(!fixture_scoped_health_consume(UINT64_C(0x100000000),UINT64_C(0x1013d1c00),lop_fixture.component,10,false));
    assert(consume_original_calls==before+1);
    gameFrame();
    assert(!atomic_load(&lop_stat_effects) && !atomic_load(&leased) && !process_tainted && lop_fighter.layers[1][3] == 3 && dilation==1 && !lop_world_speed.owned);
    fixture_retire_mapping(slot, producer_fd);
    player = &objects[1];
}

#if defined(__arm64__) || defined(__aarch64__)
static void waiting_across_leases_journey(MGTUnrealAPI *ue) {
    api=fixture_runtime(ue);
    atomic_store(&lop_consume_installed,true);
    atomic_store(&lop_lifecycle_installed,true);
    atomic_store(&lop_load_installed,true);
    lop_lifecycle_image=UINT64_C(0x100000000);
    lop_combat_fixture_link(player,0,(void *)(lop_lifecycle_image+LOP_PC_VPTR_RVA));
    fixture_init_complete=true;
    lop_pc_ready_original=fixture_ready_original;
    // An existing native ready event while detached qualifies future initial
    // explicit read without creating an owner or selecting old desired bits.
    lop_pc_ready_entry(player);
    assert(!lop_waiting_ready_event && !lop_event_binding.token);
    for(unsigned pass=0;pass<3;++pass) {
        char path[]="/tmp/mgt-lop-life-XXXXXX",diagnostic[128];
        int fd=mkstemp(path);
        assert(fd>=0 && unlink(path)==0 && fchmod(fd,0600)==0 && ftruncate(fd,sizeof(MGTMailboxSlot))==0);
        MGTMailboxSlot *slot=mmap(NULL,sizeof(*slot),PROT_READ|PROT_WRITE,MAP_SHARED,fd,0);
        assert(slot!=MAP_FAILED);
        uint64_t hi=71+pass,lo=81+pass;
        uint32_t producer=(uint32_t)getppid();
        assert(mgt_mailbox_init(slot,hi,lo,producer,(uint32_t)getpid())==MGT_MAILBOX_OK);
        int wake=fixture_install(fd,hi,lo,producer,diagnostic,sizeof diagnostic);
        LOPPacket read={.operation=LOP_READ,.speed=1, .ergo_gain=1,.damage=1,.defense=1,.movement=1,.guard=1,.attack_speed=1,.enemy_anim=1};
        MGTMailboxReceipt receipt;char report[LOP_REPORT_CAPACITY];
        if(pass==0) {
            // Connect in the narrow window where the pawn and stat list
            // exist, but the native post-init marker is not ready yet.
            fixture_init_complete=false;
            lop_pc_ready_entry(player);
            assert(!lop_event_binding.token && !lop_pc_ready_marker(player));
        }
        assert(mgt_mailbox_submit(slot,hi,lo,1,&read,sizeof read)==MGT_MAILBOX_OK);
        gameFrame();
        assert(mgt_mailbox_read(slot,hi,lo,1,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_SUCCESS);
        if(pass==0) {
            assert(!session.token && !lop_event_binding.token && strstr(report,"\"binding\":\"0\""));
            // One real ready callback on the SAME pawn must suffice.
            // No second read or periodic poll can supply a missing event.
            fixture_init_complete=true;
            lop_pc_ready_entry(player);
            assert(session.token && lop_event_binding.token==session.token);
            puts("lies_of_p_initializing_pawn_first_ready_ok");
        } else if(pass==1) assert(lop_waiting_ready_event && !lop_event_binding.token && strstr(report,"\"binding\":\"0\""));
        else assert(!lop_waiting_ready_event && lop_event_binding.token);
        assert(!atomic_load(&lop_stat_desired) && !atomic_load(&lop_stat_effects));
        assert(mgt_mailbox_ack(slot,hi,lo,1)==MGT_MAILBOX_OK);
        if(pass==0) {
            // A save switch during a getter has no gameplay edit to replay.
            // The channel must remain usable for a new verified owner.
            uint64_t prior=session.token;
            unsigned before=economy_writes;
            api.economy.balance=balance_then_replace_save;
            assert(mgt_mailbox_submit(slot,hi,lo,2,&read,sizeof read)==MGT_MAILBOX_OK);
            gameFrame();
            assert(mgt_mailbox_read(slot,hi,lo,2,&receipt,report,sizeof report)==MGT_MAILBOX_OK);
            assert(receipt.outcome==MGT_MAILBOX_ERROR && receipt.status==LOP_NOT_READY);
            assert(!process_tainted && economy_writes==before && mgt_mailbox_ack(slot,hi,lo,2)==MGT_MAILBOX_OK);
            api.economy.balance=balance;
            lop_pc_ready_entry(player);
            assert(session.token && session.token!=prior && session.token==lop_event_binding.token);
            assert(mgt_mailbox_submit(slot,hi,lo,3,&read,sizeof read)==MGT_MAILBOX_OK);
            gameFrame();
            assert(mgt_mailbox_read(slot,hi,lo,3,&receipt,report,sizeof report)==MGT_MAILBOX_OK);
            assert(receipt.outcome==MGT_MAILBOX_SUCCESS && mgt_mailbox_ack(slot,hi,lo,3)==MGT_MAILBOX_OK);
            lop_combat_fixture_link(lop_fighter.player,0x1008,&lop_fighter.save);
            lop_combat_fixture_link(lop_fighter.data,0xa0,&lop_fighter.save);
            puts("lies_of_p_read_only_owner_change_not_a_write_ok");

            // A marker can already be visible when a lease observes an
            // initializing scene. It proves the owner, not a native ready
            // event or permission to activate a dormant policy.
            lop_lifecycle_reset(false);
            fixture_init_complete=false;fixture_ready_original(player);
            LOPPacket desired=lop_defaults();desired.mask=1;
            const int32_t hp=lop_fixture.values[0].current;
            assert(hp>0 && hp<lop_fixture.values[0].maximum);
            assert(mgt_mailbox_submit(slot,hi,lo,4,&desired,sizeof desired)==MGT_MAILBOX_OK);gameFrame();
            assert(mgt_mailbox_read(slot,hi,lo,4,&receipt,report,sizeof report)==MGT_MAILBOX_OK &&
                   receipt.outcome==MGT_MAILBOX_SUCCESS && !session.token && atomic_load(&lop_stat_desired)==1 &&
                   mgt_mailbox_ack(slot,hi,lo,4)==MGT_MAILBOX_OK);
            fixture_init_complete=true;fixture_ready_original(player);
            assert(mgt_mailbox_submit(slot,hi,lo,5,&read,sizeof read)==MGT_MAILBOX_OK);gameFrame();
            assert(mgt_mailbox_read(slot,hi,lo,5,&receipt,report,sizeof report)==MGT_MAILBOX_OK &&
                   receipt.outcome==MGT_MAILBOX_SUCCESS && session.token && lop_ready_observed &&
                   !atomic_load(&lop_stat_effects) && lop_fixture.values[0].current==hp &&
                   mgt_mailbox_ack(slot,hi,lo,5)==MGT_MAILBOX_OK);
            lop_pc_ready_entry(player);
            assert(!lop_ready_observed && atomic_load(&lop_stat_effects)==LOP_EFFECT_KEEP_HEALTH &&
                   lop_fixture.values[0].current==hp); // admission does not heal

            // Actual speed ownership survives a temporary missing gauge;
            // no read turns a previously successful edit into cleanup.
            desired=lop_defaults();desired.mask=1;desired.speed=1.5f;desired.binding=session.token;
            int speed_before=writes;
            assert(mgt_mailbox_submit(slot,hi,lo,6,&desired,sizeof desired)==MGT_MAILBOX_OK);gameFrame();
            assert(mgt_mailbox_read(slot,hi,lo,6,&receipt,report,sizeof report)==MGT_MAILBOX_OK &&
                   receipt.outcome==MGT_MAILBOX_SUCCESS && dilation==1.5f && writes==speed_before+1 &&
                   mgt_mailbox_ack(slot,hi,lo,6)==MGT_MAILBOX_OK);
            uint64_t active_token=session.token;
            const int32_t maximum=lop_fixture.values[0].maximum;
            lop_fixture.values[0].maximum=0;
            assert(mgt_mailbox_submit(slot,hi,lo,7,&read,sizeof read)==MGT_MAILBOX_OK);gameFrame();
            assert(mgt_mailbox_read(slot,hi,lo,7,&receipt,report,sizeof report)==MGT_MAILBOX_OK &&
                   receipt.outcome==MGT_MAILBOX_ERROR && receipt.status==LOP_NOT_READY &&
                   session.sample_missing && session.token==active_token && !lop_waiting_ready_event &&
                   !process_tainted && lop_world_speed.owned && dilation==1.5f && writes==speed_before+1 &&
                   mgt_mailbox_ack(slot,hi,lo,7)==MGT_MAILBOX_OK);
            lop_fixture.values[0].maximum=maximum;
            // Native effect admission owns its own fresh per-event proof;
            // it is not stalled by Host observation authority.
            assert(session.sample_missing && fixture_scoped_health_consume(
                UINT64_C(0x100000000),UINT64_C(0x1013d1c00),lop_fixture.component,10,false));
            assert(mgt_mailbox_submit(slot,hi,lo,8,&read,sizeof read)==MGT_MAILBOX_OK);gameFrame();
            assert(mgt_mailbox_read(slot,hi,lo,8,&receipt,report,sizeof report)==MGT_MAILBOX_OK &&
                   receipt.outcome==MGT_MAILBOX_SUCCESS && !session.sample_missing && session.token==active_token &&
                   dilation==1.5f && writes==speed_before+1 && mgt_mailbox_ack(slot,hi,lo,8)==MGT_MAILBOX_OK);
            // Replaced save under the same still-owned world: revoke
            // observation, retain cleanup evidence, and never run a setter
            // from the pure read. The real ready event owns restoration.
            lop_combat_fixture_link(lop_fighter.player,0x1008,&lop_fighter.alternate_save);
            lop_combat_fixture_link(lop_fighter.data,0xa0,&lop_fighter.alternate_save);
            assert(mgt_mailbox_submit(slot,hi,lo,9,&read,sizeof read)==MGT_MAILBOX_OK);gameFrame();
            assert(mgt_mailbox_read(slot,hi,lo,9,&receipt,report,sizeof report)==MGT_MAILBOX_OK &&
                   receipt.outcome==MGT_MAILBOX_ERROR && receipt.status==LOP_NOT_READY &&
                   !session.token && lop_waiting_ready_event && !process_tainted && lop_world_speed.owned &&
                   dilation==1.5f && writes==speed_before+1 && mgt_mailbox_ack(slot,hi,lo,9)==MGT_MAILBOX_OK);
            lop_pc_ready_entry(player);
            assert(session.token && session.token!=active_token && !lop_speed_cleanup_pending &&
                   !lop_world_speed.owned && dilation==1 && writes==speed_before+2 && !process_tainted);
            assert(mgt_mailbox_submit(slot,hi,lo,10,&read,sizeof read)==MGT_MAILBOX_OK);gameFrame();
            assert(mgt_mailbox_read(slot,hi,lo,10,&receipt,report,sizeof report)==MGT_MAILBOX_OK &&
                   receipt.outcome==MGT_MAILBOX_SUCCESS && mgt_mailbox_ack(slot,hi,lo,10)==MGT_MAILBOX_OK);
            lop_combat_fixture_link(lop_fighter.player,0x1008,&lop_fighter.save);
            lop_combat_fixture_link(lop_fighter.data,0xa0,&lop_fighter.save);
            puts("lies_of_p_read_never_activates_or_restores_native_speed_ok");
        }
        if(pass==1) {
            assert(strstr(report,"\"capabilities\":0") && strstr(report,"\"intentCapabilities\":15"));
            // Explicit pure intent without a player token is a confirmed
            // dormant lease choice. No game stat or world-speed write.
            int32_t hp_before=lop_fixture.values[0].current;int prior_writes=writes;
            LOPPacket desired={.operation=LOP_APPLY,.speed=1,.ergo_gain=1,.damage=1,.defense=1,.movement=1,.guard=1,.attack_speed=1,.enemy_anim=1,.mask=3};
            assert(mgt_mailbox_submit(slot,hi,lo,2,&desired,sizeof desired)==MGT_MAILBOX_OK);gameFrame();
            assert(mgt_mailbox_read(slot,hi,lo,2,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_SUCCESS);
            assert(strstr(report,"\"binding\":\"0\"") && strstr(report,"\"active\":0") &&
                   strstr(report,"\"intentCapabilities\":15") && !atomic_load(&lop_stat_effects) && atomic_load(&lop_stat_desired)==3);
            assert(mgt_mailbox_ack(slot,hi,lo,2)==MGT_MAILBOX_OK);
            desired.speed=1.5f;
            assert(mgt_mailbox_submit(slot,hi,lo,3,&desired,sizeof desired)==MGT_MAILBOX_OK);gameFrame();
            assert(mgt_mailbox_read(slot,hi,lo,3,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_ERROR && receipt.status==LOP_EVENT_UNAVAILABLE);
            assert(mgt_mailbox_ack(slot,hi,lo,3)==MGT_MAILBOX_OK);
            lop_pc_ready_entry(player);
            assert(!lop_waiting_ready_event && lop_event_binding.token && atomic_load(&lop_stat_effects)==(LOP_EFFECT_KEEP_HEALTH|LOP_EFFECT_STAMINA));
            assert(lop_fixture.values[0].current==hp_before &&
                   prior_writes==writes && !lop_world_speed.owned);
            puts("lies_of_p_menu_pure_intent_explicit_rebind_ok");
            // Independently-qualified native entries; exercise actual
            // mailbox/owner factor admission and exact neutral readback.
            resident_image=lop_damage_image=UINT64_C(0x100000000);
            lop_damage_base_installed=lop_damage_slots_installed=true;
            assert(!(lop_event_capabilities()&LOP_CAP_DAMAGE));
            assert(lop_optional_install_result(0,true,&lop_current_damage_verified)==0);
            assert((lop_event_capabilities()&(LOP_CAP_DAMAGE|LOP_CAP_DEFENSE))==(LOP_CAP_DAMAGE|LOP_CAP_DEFENSE));
            desired.speed=1;desired.damage=2;desired.defense=.5f;desired.binding=session.token;
            desired.reserved = LOP_CAP_DAMAGE | LOP_CAP_DEFENSE;
            assert(mgt_mailbox_submit(slot,hi,lo,4,&desired,sizeof desired)==MGT_MAILBOX_OK);gameFrame();
            assert(mgt_mailbox_read(slot,hi,lo,4,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_SUCCESS);
            assert(strstr(report,"\"damageFactor\":1073741824")&&strstr(report,"\"defenseFactor\":1056964608")&&mgt_mailbox_ack(slot,hi,lo,4)==MGT_MAILBOX_OK);
            uint64_t old=session.token;lop_waiting_ready_event=true;lop_lifecycle_reset(false);
            assert(atomic_load(&lop_damage_attack_bits)==UINT32_C(0x3f800000)&&atomic_load(&lop_damage_defense_bits)==UINT32_C(0x3f800000));
            lop_pc_ready_entry(player);assert(session.token!=old&&atomic_load(&lop_damage_attack_bits)==UINT32_C(0x40000000)&&atomic_load(&lop_damage_defense_bits)==UINT32_C(0x3f000000));
            desired.binding=old;desired.damage=3;
            assert(mgt_mailbox_submit(slot,hi,lo,5,&desired,sizeof desired)==MGT_MAILBOX_OK);gameFrame();
            assert(mgt_mailbox_read(slot,hi,lo,5,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_ERROR && receipt.status==LOP_CHANGED);
            assert(mgt_mailbox_ack(slot,hi,lo,5)==MGT_MAILBOX_OK&&lop_damage_desired==2&&lop_defense_desired==.5f);
            desired=lop_defaults();
            assert(mgt_mailbox_submit(slot,hi,lo,6,&desired,sizeof desired)==MGT_MAILBOX_OK);gameFrame();
            assert(mgt_mailbox_read(slot,hi,lo,6,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_SUCCESS);
            assert(strstr(report,"\"damageFactor\":1065353216")&&strstr(report,"\"defenseFactor\":1065353216")&&mgt_mailbox_ack(slot,hi,lo,6)==MGT_MAILBOX_OK);
            resident_image=lop_damage_image=0;lop_damage_base_installed=lop_damage_slots_installed=false;lop_current_damage_verified=false;
            puts("lies_of_p_damage_defense_command_receipt_rebind_ok");
            // Exact independently installed P1 event hooks, current lease
            // verification required for each factor independently.
            resident_image=lop_movement_image=lop_attack_speed_image=UINT64_C(0x100000000);
            atomic_store(&lop_movement_apply_installed,true);atomic_store(&lop_movement_stat_installed,true);
            atomic_store(&lop_guard_installed,true);atomic_store(&lop_attack_start_installed,true);atomic_store(&lop_attack_add_installed,true);
            const uint32_t p1caps=LOP_CAP_MOVEMENT|LOP_CAP_GUARD|LOP_CAP_ATTACK_SPEED;
            const uint32_t p1effects=LOP_MOVEMENT_EFFECT_BIT|LOP_GUARD_EFFECT_BIT|LOP_ATTACK_SPEED_EFFECT_BIT;
            assert(!(lop_event_capabilities()&p1caps));
            assert(!lop_optional_install_result(0,true,&lop_current_movement_verified));
            assert(!lop_optional_install_result(0,true,&lop_current_guard_verified));
            assert(!lop_optional_install_result(0,true,&lop_current_attack_speed_verified));
            assert((lop_event_capabilities()&p1caps)==p1caps);
            desired=lop_defaults();desired.movement=1.5f;desired.guard=2;desired.attack_speed=.5f;desired.binding=session.token;
            desired.reserved = p1caps;
            assert(mgt_mailbox_submit(slot,hi,lo,7,&desired,sizeof desired)==MGT_MAILBOX_OK);gameFrame();
            assert(mgt_mailbox_read(slot,hi,lo,7,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_SUCCESS);
            assert(strstr(report,"\"movementFactor\":1069547520")&&strstr(report,"\"guardFactor\":1073741824")&&strstr(report,"\"attackSpeedFactor\":1056964608")&&mgt_mailbox_ack(slot,hi,lo,7)==MGT_MAILBOX_OK);
            assert((atomic_load(&lop_stat_effects)&p1effects)==p1effects);
            old=session.token;lop_waiting_ready_event=true;lop_lifecycle_reset(false);
            assert(lop_movement_factor()==1&&lop_guard_factor()==1&&lop_attack_speed_factor()==1&&!atomic_load(&lop_stat_effects));
            lop_pc_ready_entry(player);assert(session.token!=old&&lop_movement_factor()==1.5f&&lop_guard_factor()==2&&lop_attack_speed_factor()==.5f);
            desired.binding=old;desired.guard=3;
            assert(mgt_mailbox_submit(slot,hi,lo,8,&desired,sizeof desired)==MGT_MAILBOX_OK);gameFrame();
            assert(mgt_mailbox_read(slot,hi,lo,8,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_ERROR && receipt.status==LOP_CHANGED);
            assert(mgt_mailbox_ack(slot,hi,lo,8)==MGT_MAILBOX_OK&&lop_guard_desired==2);
            desired=lop_defaults();
            assert(mgt_mailbox_submit(slot,hi,lo,9,&desired,sizeof desired)==MGT_MAILBOX_OK);gameFrame();
            assert(mgt_mailbox_read(slot,hi,lo,9,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_SUCCESS);
            assert(strstr(report,"\"movementFactor\":1065353216")&&strstr(report,"\"guardFactor\":1065353216")&&strstr(report,"\"attackSpeedFactor\":1065353216")&&mgt_mailbox_ack(slot,hi,lo,9)==MGT_MAILBOX_OK);
            assert(!(atomic_load(&lop_stat_effects)&p1effects));
            resident_image=lop_movement_image=lop_attack_speed_image=0;
            atomic_store(&lop_movement_apply_installed,false);atomic_store(&lop_movement_stat_installed,false);atomic_store(&lop_guard_installed,false);
            atomic_store(&lop_attack_start_installed,false);atomic_store(&lop_attack_add_installed,false);
            lop_current_movement_verified=lop_current_guard_verified=lop_current_attack_speed_verified=false;
            puts("lies_of_p_movement_guard_attack_command_receipts_ok");
            // Current independently installed exact visual and death native
            // entries; command/receipt and the actual lifecycle wrapper
            // must preserve pure intent, never a dead ticket or one-shot.
            resident_image=lop_visual_image=lop_death_ergo_image=UINT64_C(0x100000000);
            atomic_store(&lop_visual_installed,true);atomic_store(&lop_death_make_installed,true);atomic_store(&lop_death_query_installed,true);
            const uint32_t vdcaps=LOP_VISUAL_CONCEALMENT|LOP_RETAIN_DEATH_ERGO;
            const uint32_t vdeffects=LOP_VISUAL_PERCEPTION_EFFECT_BIT|LOP_DEATH_ERGO_EFFECT_BIT;
            assert(!(lop_event_capabilities()&vdcaps));
            assert(!lop_optional_install_result(0,true,&lop_current_visual_verified));
            assert(!lop_optional_install_result(0,true,&lop_current_death_verified));
            desired=lop_defaults();desired.mask=vdcaps;desired.binding=session.token;
            assert(mgt_mailbox_submit(slot,hi,lo,10,&desired,sizeof desired)==MGT_MAILBOX_OK);gameFrame();
            assert(mgt_mailbox_read(slot,hi,lo,10,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_SUCCESS);
            assert(strstr(report,"\"active\":393216") && (atomic_load(&lop_stat_effects)&vdeffects)==vdeffects && mgt_mailbox_ack(slot,hi,lo,10)==MGT_MAILBOX_OK);
            old=session.token;uint64_t death_serial=lop_death_ergo_serial;unsigned prior_death=fixture_death_calls;
            // Without synthetic native physical bindings no ticket can be
            // fabricated. Actual scoped positive ticket dispatch has its
            // own independent typed fixture below this native journey.
            lop_pc_death_entry(player);
            assert(fixture_death_calls==prior_death+1 && lop_death_ergo_serial==death_serial+1 && !session.token && lop_waiting_ready_event && !atomic_load(&lop_stat_effects) && lop_death_desired_current() && lop_death_ergo_active.phase==LOP_DEATH_CLOSED);
            read=lop_defaults();read.operation=LOP_READ;
            assert(mgt_mailbox_submit(slot,hi,lo,11,&read,sizeof read)==MGT_MAILBOX_OK);gameFrame();
            assert(mgt_mailbox_read(slot,hi,lo,11,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_SUCCESS);
            assert(strstr(report,"\"binding\":\"0\"")&&strstr(report,"\"active\":0")&&mgt_mailbox_ack(slot,hi,lo,11)==MGT_MAILBOX_OK);
            lop_pc_ready_entry(player);assert(session.token!=old&&(atomic_load(&lop_stat_effects)&vdeffects)==vdeffects&&lop_death_ergo_active.phase==LOP_DEATH_CLOSED);
            desired.mask=LOP_RETAIN_DEATH_ERGO;desired.binding=old;
            assert(mgt_mailbox_submit(slot,hi,lo,12,&desired,sizeof desired)==MGT_MAILBOX_OK);gameFrame();
            assert(mgt_mailbox_read(slot,hi,lo,12,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_ERROR && receipt.status==LOP_CHANGED);
            assert(mgt_mailbox_ack(slot,hi,lo,12)==MGT_MAILBOX_OK&&atomic_load(&lop_stat_desired)==vdcaps);
            desired=lop_defaults();desired.operation=LOP_DISABLE_ALL;
            assert(mgt_mailbox_submit(slot,hi,lo,13,&desired,sizeof desired)==MGT_MAILBOX_OK);gameFrame();
            assert(mgt_mailbox_read(slot,hi,lo,13,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_SUCCESS);
            assert(strstr(report,"\"active\":0")&&!atomic_load(&lop_stat_desired)&&!lop_death_desired_current()&&mgt_mailbox_ack(slot,hi,lo,13)==MGT_MAILBOX_OK);
            resident_image=lop_visual_image=lop_death_ergo_image=0;atomic_store(&lop_visual_installed,false);atomic_store(&lop_death_make_installed,false);atomic_store(&lop_death_query_installed,false);
            lop_current_visual_verified=lop_current_death_verified=false;
            puts("lies_of_p_visual_death_command_receipt_generation_ok");
            resident_image=lop_damage_image=lop_light_dash_image=UINT64_C(0x100000000);
            lop_damage_base_installed=lop_damage_slots_installed=true;
            lop_light_dash_select_installed=lop_light_dash_start_installed=true;
            const uint32_t ordinaryCaps=LOP_ONE_HIT_ORDINARY|LOP_LIGHT_DASH;
            assert(!(lop_event_capabilities()&ordinaryCaps));
            assert(!lop_optional_install_result(0,true,&lop_current_damage_verified));
            assert(!lop_optional_install_result(0,true,&lop_current_light_dash_verified));
            desired=lop_defaults();desired.mask=ordinaryCaps;desired.binding=session.token;
            assert(mgt_mailbox_submit(slot,hi,lo,14,&desired,sizeof desired)==MGT_MAILBOX_OK);gameFrame();
            assert(mgt_mailbox_read(slot,hi,lo,14,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_SUCCESS);
            assert(strstr(report,"\"active\":1572864")&&strstr(report,"\"lightDashObserved\":false")&&lop_damage_one_hit_enabled()&&(atomic_load(&lop_stat_effects)&LOP_LIGHT_DASH_EFFECT)&&mgt_mailbox_ack(slot,hi,lo,14)==MGT_MAILBOX_OK);
            old=session.token;lop_waiting_ready_event=true;lop_lifecycle_reset(false);
            assert(!lop_damage_one_hit_enabled()&&!lop_light_dash_pending.skill&&!lop_light_dash_observed.action_id&&!atomic_load(&lop_stat_effects));
            lop_pc_ready_entry(player);assert(session.token!=old&&lop_damage_one_hit_enabled()&&(atomic_load(&lop_stat_effects)&LOP_LIGHT_DASH_EFFECT));
            desired.binding=old;desired.mask=LOP_LIGHT_DASH;
            assert(mgt_mailbox_submit(slot,hi,lo,15,&desired,sizeof desired)==MGT_MAILBOX_OK);gameFrame();
            assert(mgt_mailbox_read(slot,hi,lo,15,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_ERROR && receipt.status==LOP_CHANGED);
            assert(mgt_mailbox_ack(slot,hi,lo,15)==MGT_MAILBOX_OK&&lop_damage_one_hit_enabled());
            desired=lop_defaults();desired.operation=LOP_DISABLE_ALL;
            assert(mgt_mailbox_submit(slot,hi,lo,16,&desired,sizeof desired)==MGT_MAILBOX_OK);gameFrame();
            assert(mgt_mailbox_read(slot,hi,lo,16,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_SUCCESS);
            assert(strstr(report,"\"active\":0")&&strstr(report,"\"lightDashObserved\":false")&&!lop_damage_one_hit_enabled()&&!atomic_load(&lop_stat_effects)&&mgt_mailbox_ack(slot,hi,lo,16)==MGT_MAILBOX_OK);
            resident_image=lop_damage_image=lop_light_dash_image=0;lop_damage_base_installed=lop_damage_slots_installed=false;lop_light_dash_select_installed=lop_light_dash_start_installed=false;lop_current_damage_verified=lop_current_light_dash_verified=false;
            puts("lies_of_p_ordinary_one_hit_light_dash_command_receipts_ok");
            resident_image=lop_groggy_image=lop_enemy_anim_image=UINT64_C(0x100000000);
            atomic_store(&lop_abnormal_carcass_installed,true);atomic_store(&lop_abnormal_volume_installed,true);atomic_store(&lop_abnormal_build_installed,true);
            atomic_store(&lop_abnormal_handle_installed,true);atomic_store(&lop_abnormal_put_on_installed,true);atomic_store(&lop_abnormal_countdown_installed,true);
            atomic_store(&lop_groggy_hit_installed,true);atomic_store(&lop_groggy_calc_installed,true);
            atomic_store(&lop_enemy_anim_outer_installed,true);atomic_store(&lop_enemy_anim_compose_installed,true);
            const uint32_t p2caps=LOP_PREVENT_ENVIRONMENTAL_BUILDUP|LOP_HOLD_CONSUMABLE_BUFFS|LOP_ORDINARY_STAGGER|LOP_CAP_ENEMY_ANIMATION;
            const uint32_t p2effects=LOP_ABNORMAL_IMMUNITY_EFFECT_BIT|LOP_ABNORMAL_DURATION_EFFECT_BIT|LOP_GROGGY_EFFECT_BIT|LOP_ENEMY_ANIM_EFFECT_BIT;
            assert(!(lop_event_capabilities()&p2caps));
            assert(!lop_optional_install_result(0,true,&lop_current_abnormal_immunity_verified));
            assert(!lop_optional_install_result(0,true,&lop_current_abnormal_duration_verified));
            assert(!(lop_event_capabilities()&LOP_HOLD_CONSUMABLE_BUFFS)); // independently verified approval required
            atomic_store(&lop_item_approval_installed,true);atomic_store(&lop_item_consume_installed,true);lop_current_items_verified=true;
            assert(!lop_optional_install_result(0,true,&lop_current_groggy_verified));
            assert(!lop_optional_install_result(0,true,&lop_current_enemy_anim_verified));
            desired=lop_defaults();desired.mask=p2caps&~LOP_CAP_ENEMY_ANIMATION;desired.enemy_anim=.5f;desired.binding=session.token;desired.reserved=LOP_CAP_ENEMY_ANIMATION;
            LOPPacket invalid=desired,decoded;invalid.enemy_anim=1.01f;assert(!lop_decode(&invalid,sizeof invalid,&decoded));
            invalid=desired;invalid.reserved_end=1;assert(!lop_decode(&invalid,sizeof invalid,&decoded));
            assert(mgt_mailbox_submit(slot,hi,lo,17,&desired,sizeof desired)==MGT_MAILBOX_OK);gameFrame();
            assert(mgt_mailbox_read(slot,hi,lo,17,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_SUCCESS);
            assert(strstr(report,"\"active\":14680064")&&strstr(report,"\"enemyAnimationFactor\":1056964608")&&(atomic_load(&lop_stat_effects)&p2effects)==p2effects&&mgt_mailbox_ack(slot,hi,lo,17)==MGT_MAILBOX_OK);
            lop_abnormal_buff_witness[0]=(LOPAbnormalBuffWitness){.unique=123,.rule=1};
            old=session.token;lop_waiting_ready_event=true;lop_lifecycle_reset(false);
            assert(!lop_abnormal_buff_witness[0].unique&&!atomic_load(&lop_stat_effects)&&lop_enemy_anim_factor_from(atomic_load(&lop_enemy_anim_factor_bits))==1);
            lop_pc_ready_entry(player);assert(session.token!=old&&(atomic_load(&lop_stat_effects)&p2effects)==p2effects&&!lop_abnormal_buff_witness[0].unique);
            desired.binding=old;desired.enemy_anim=.25f;
            assert(mgt_mailbox_submit(slot,hi,lo,18,&desired,sizeof desired)==MGT_MAILBOX_OK);gameFrame();
            assert(mgt_mailbox_read(slot,hi,lo,18,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_ERROR && receipt.status==LOP_CHANGED);
            assert(mgt_mailbox_ack(slot,hi,lo,18)==MGT_MAILBOX_OK&&lop_enemy_anim_desired==.5f);
            lop_abnormal_buff_witness[0]=(LOPAbnormalBuffWitness){.unique=321,.rule=1};
            desired=lop_defaults();desired.operation=LOP_DISABLE_ALL;
            assert(mgt_mailbox_submit(slot,hi,lo,19,&desired,sizeof desired)==MGT_MAILBOX_OK);gameFrame();
            assert(mgt_mailbox_read(slot,hi,lo,19,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_SUCCESS);
            assert(strstr(report,"\"active\":0")&&strstr(report,"\"enemyAnimationFactor\":1065353216")&&!lop_abnormal_buff_witness[0].unique&&!atomic_load(&lop_stat_effects)&&mgt_mailbox_ack(slot,hi,lo,19)==MGT_MAILBOX_OK);
            resident_image=lop_groggy_image=lop_enemy_anim_image=0;
            atomic_store(&lop_abnormal_carcass_installed,false);atomic_store(&lop_abnormal_volume_installed,false);atomic_store(&lop_abnormal_build_installed,false);
            atomic_store(&lop_abnormal_handle_installed,false);atomic_store(&lop_abnormal_put_on_installed,false);atomic_store(&lop_abnormal_countdown_installed,false);
            atomic_store(&lop_groggy_hit_installed,false);atomic_store(&lop_groggy_calc_installed,false);atomic_store(&lop_enemy_anim_outer_installed,false);atomic_store(&lop_enemy_anim_compose_installed,false);
            atomic_store(&lop_item_approval_installed,false);atomic_store(&lop_item_consume_installed,false);lop_current_items_verified=false;
            lop_current_abnormal_immunity_verified=lop_current_abnormal_duration_verified=lop_current_groggy_verified=lop_current_enemy_anim_verified=false;
            puts("lies_of_p_scoped_abnormal_stagger_enemy_animation_receipts_ok");
            // Distinct immunity requires both original qualified entries,
            // this lease's verified native query and every new early-death source.
            resident_image=lop_invul_image=lop_abnormal_invul_image=lop_death_ergo_image=lop_invul_death_image=UINT64_C(0x100000000);
            lop_invul_installed=lop_abnormal_invul_installed=true;
            atomic_store(&lop_death_make_installed,true);atomic_store(&lop_death_query_installed,true);
            assert(!(lop_event_capabilities()&LOP_INVULNERABILITY));
            assert(!lop_optional_install_result(0,true,&lop_current_invul_verified));
            assert(!lop_optional_install_result(0,true,&lop_current_abnormal_invul_verified));
            assert(!(lop_event_capabilities()&LOP_INVULNERABILITY));
            assert(!lop_optional_install_result(0,true,&lop_current_death_verified));
            lop_invul_zone_installed=lop_invul_killzone_installed=lop_invul_environment_installed=true;
            assert(!lop_optional_install_result(0,true,&lop_current_invul_death_verified));
            assert(!(lop_intent_capabilities()&LOP_INVULNERABILITY)&&!(lop_event_capabilities()&LOP_INVULNERABILITY));
            lop_invul_fall_installed=true;
            lop_current_invul_death_verified=false; // historical complete group is not this lease
            assert(!(lop_intent_capabilities()&LOP_INVULNERABILITY)&&!(lop_event_capabilities()&LOP_INVULNERABILITY));
            assert(!lop_optional_install_result(0,true,&lop_current_invul_death_verified));
            assert(!(lop_intent_capabilities()&LOP_INVULNERABILITY)); // status group required too
            atomic_store(&lop_abnormal_carcass_installed,true);atomic_store(&lop_abnormal_volume_installed,true);atomic_store(&lop_abnormal_build_installed,true);
            atomic_store(&lop_abnormal_handle_installed,true);atomic_store(&lop_abnormal_put_on_installed,true);atomic_store(&lop_abnormal_countdown_installed,true);
            atomic_store(&lop_inv_status_bp_installed,true);atomic_store(&lop_inv_status_carcass_installed,true);
            assert(!lop_optional_install_result(0,true,&lop_current_inv_status_verified));
            assert(!(lop_intent_capabilities()&LOP_INVULNERABILITY)); // old entry groups must be freshly verified
            assert(!lop_optional_install_result(0,true,&lop_current_abnormal_immunity_verified));
            assert(!(lop_intent_capabilities()&LOP_INVULNERABILITY));
            assert(!lop_optional_install_result(0,true,&lop_current_abnormal_duration_verified));
            lop_current_inv_status_verified=false;
            assert(!(lop_intent_capabilities()&LOP_INVULNERABILITY));
            assert(!lop_optional_install_result(0,true,&lop_current_inv_status_verified));
            assert(lop_intent_capabilities()&LOP_INVULNERABILITY);
            uint64_t invul_generation=lop_invul_death_generation;
            old=session.token;lop_waiting_ready_event=true;lop_lifecycle_reset(false);
            assert(lop_invul_death_generation>invul_generation);
            desired=lop_defaults();desired.mask=LOP_INVULNERABILITY;
            assert(mgt_mailbox_submit(slot,hi,lo,20,&desired,sizeof desired)==MGT_MAILBOX_OK);gameFrame();
            assert(mgt_mailbox_read(slot,hi,lo,20,&receipt,report,sizeof report)==MGT_MAILBOX_OK&&receipt.outcome==MGT_MAILBOX_SUCCESS);
            assert(strstr(report,"\"binding\":\"0\"")&&strstr(report,"\"active\":0")&&!atomic_load(&lop_stat_effects)&&mgt_mailbox_ack(slot,hi,lo,20)==MGT_MAILBOX_OK);
            lop_pc_ready_entry(player);
            assert(session.token!=old&&(atomic_load(&lop_stat_effects)&LOP_EFFECT_INVULNERABLE)&&!(atomic_load(&lop_stat_effects)&LOP_EFFECT_KEEP_HEALTH));
            assert(!(atomic_load(&lop_stat_effects)&(LOP_ABNORMAL_IMMUNITY_EFFECT_BIT|LOP_ABNORMAL_DURATION_EFFECT_BIT)));
            inv_status_bridge_journey();
            uint64_t status_generation=lop_inv_status_gate.generation;
            LOPInvulDeathScope invul_witness;
            assert(lop_invul_death_capture(player,lop_invul_death_generation,&invul_witness)&&lop_invul_death_living(&invul_witness));
            unsigned invul_deaths=fixture_death_calls;
            uint64_t invul_token=session.token;
            LOPStatValue invul_hp=lop_fixture.values[0];
            lop_pc_death_entry(player); // actual current live-death wrapper bypasses before reset
            assert(fixture_death_calls==invul_deaths&&session.token==invul_token&&!lop_waiting_ready_event&&
                lop_fixture.values[0].current==invul_hp.current);
            assert(!lop_invulnerability_live_death_admit(fenemy));
            assert(!fixture_scoped_health_consume(UINT64_C(0x100000000),UINT64_C(0x1013d1c00),lop_fixture.component,10,false));
            desired.binding=session.token;desired.mask=LOP_INVULNERABILITY|1u;
            assert(mgt_mailbox_submit(slot,hi,lo,21,&desired,sizeof desired)==MGT_MAILBOX_OK);gameFrame();
            assert(mgt_mailbox_read(slot,hi,lo,21,&receipt,report,sizeof report)==MGT_MAILBOX_OK&&receipt.outcome==MGT_MAILBOX_SUCCESS);
            assert(strstr(report,"\"active\":33")&&atomic_load(&lop_stat_effects)==(LOP_EFFECT_INVULNERABLE|LOP_EFFECT_KEEP_HEALTH)&&mgt_mailbox_ack(slot,hi,lo,21)==MGT_MAILBOX_OK);
            assert(lop_invul_death_generation>invul_witness.generation&&!lop_invul_death_living(&invul_witness));
            assert(lop_inv_status_gate.generation>status_generation&&!lop_inv_status_gate.active);
            assert(lop_invul_death_capture(player,lop_invul_death_generation,&invul_witness));
            lop_fixture.values[0].current=0; // late exhausted health is NOT a revive
            lop_pc_death_entry(player);
            assert(fixture_death_calls==++invul_deaths&&!session.token&&lop_waiting_ready_event&&
                lop_fixture.values[0].current==0&&!lop_invul_death_living(&invul_witness));
            lop_fixture.values[0]=invul_hp;lop_pc_ready_entry(player);
            assert(session.token&&session.token!=invul_token&&(atomic_load(&lop_stat_effects)&LOP_EFFECT_INVULNERABLE));
            desired.binding=session.token;
            assert(fixture_scoped_health_consume(UINT64_C(0x100000000),UINT64_C(0x1013d1c00),lop_fixture.component,10,false));
            desired.mask=1u;
            assert(mgt_mailbox_submit(slot,hi,lo,22,&desired,sizeof desired)==MGT_MAILBOX_OK);gameFrame();
            assert(mgt_mailbox_read(slot,hi,lo,22,&receipt,report,sizeof report)==MGT_MAILBOX_OK&&receipt.outcome==MGT_MAILBOX_SUCCESS);
            assert(strstr(report,"\"active\":1")&&atomic_load(&lop_stat_effects)==LOP_EFFECT_KEEP_HEALTH&&mgt_mailbox_ack(slot,hi,lo,22)==MGT_MAILBOX_OK);
            assert(!lop_invulnerability_live_death_admit(player));
            lop_pc_death_entry(player); // Keep Health alone retains the native death path
            assert(fixture_death_calls==++invul_deaths&&!session.token&&lop_waiting_ready_event);
            lop_pc_ready_entry(player);
            invul_generation=lop_invul_death_generation;status_generation=lop_inv_status_gate.generation;
            desired=lop_defaults();desired.operation=LOP_DISABLE_ALL;
            assert(mgt_mailbox_submit(slot,hi,lo,23,&desired,sizeof desired)==MGT_MAILBOX_OK);gameFrame();
            assert(mgt_mailbox_read(slot,hi,lo,23,&receipt,report,sizeof report)==MGT_MAILBOX_OK&&receipt.outcome==MGT_MAILBOX_SUCCESS);
            assert(strstr(report,"\"active\":0")&&!atomic_load(&lop_stat_effects)&&mgt_mailbox_ack(slot,hi,lo,23)==MGT_MAILBOX_OK);
            assert(lop_invul_death_generation>invul_generation&&!lop_invulnerability_live_death_admit(player));
            assert(lop_inv_status_gate.generation>status_generation&&!lop_inv_status_gate.active&&!lop_inv_status_enabled(lop_inv_status_current_verified()));
            resident_image=lop_invul_image=lop_abnormal_invul_image=lop_death_ergo_image=lop_invul_death_image=0;
            lop_invul_zone_installed=lop_invul_killzone_installed=lop_invul_environment_installed=lop_invul_fall_installed=false;
            lop_invul_installed=lop_abnormal_invul_installed=false;
            atomic_store(&lop_death_make_installed,false);atomic_store(&lop_death_query_installed,false);
            lop_current_death_verified=lop_current_invul_verified=lop_current_abnormal_invul_verified=lop_current_invul_death_verified=false;
            lop_current_inv_status_verified=lop_current_abnormal_immunity_verified=lop_current_abnormal_duration_verified=false;
            atomic_store(&lop_inv_status_bp_installed,false);atomic_store(&lop_inv_status_carcass_installed,false);
            atomic_store(&lop_abnormal_carcass_installed,false);atomic_store(&lop_abnormal_volume_installed,false);atomic_store(&lop_abnormal_build_installed,false);
            atomic_store(&lop_abnormal_handle_installed,false);atomic_store(&lop_abnormal_put_on_installed,false);atomic_store(&lop_abnormal_countdown_installed,false);
            puts("lies_of_p_distinct_invulnerability_health_native_receipts_ok");
            puts("lies_of_p_expanded_invulnerability_live_death_before_lifecycle_ok");
            // A retained stateful obligation whose owner is hidden after
            // transition is known pending, never fabricated restoration.
            // No synthetic native image or unverified actor may be written.
            lop_weight_owner=(LOPWeightOwnership){.may_own=true,.pending=true,.awaiting_ready=true};
            int weight_before=writes;
            desired=lop_defaults();desired.operation=LOP_WEIGHT;desired.value=0;desired.binding=session.token;
            assert(mgt_mailbox_submit(slot,hi,lo,24,&desired,sizeof desired)==MGT_MAILBOX_OK);gameFrame();
            assert(mgt_mailbox_read(slot,hi,lo,24,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_SUCCESS);
            assert(strstr(report,"\"weightArmed\":false")&&strstr(report,"\"weightPending\":true")&&!strstr(report,"\"weightActive\"")&&!process_tainted&&writes==weight_before&&mgt_mailbox_ack(slot,hi,lo,24)==MGT_MAILBOX_OK);
            desired=lop_defaults();desired.operation=LOP_DISABLE_ALL;
            assert(mgt_mailbox_submit(slot,hi,lo,25,&desired,sizeof desired)==MGT_MAILBOX_OK);gameFrame();
            assert(mgt_mailbox_read(slot,hi,lo,25,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_SUCCESS);
            assert(!mgtMailboxRetirableObservation(&active_lease));
            assert(strstr(report,"\"weightPending\":true")&&!atomic_load(&lop_stat_effects)&&!process_tainted&&writes==weight_before&&mgt_mailbox_ack(slot,hi,lo,25)==MGT_MAILBOX_OK);
        }
        if(pass<2) {
            // Even if the old native marker remains true, closing one lease
            // must not reset the process's unresolved character lifecycle.
            lop_waiting_ready_event=true;
            lop_lifecycle_reset(false);
            assert(lop_pc_ready_marker(player));
        }
        assert(mgt_mailbox_close(slot,hi,lo)==MGT_MAILBOX_OK);
        gameFrame();
        assert(!atomic_load(&leased) && !atomic_load(&lop_stat_desired));
        fixture_retire_mapping(slot,wake);
        if(pass==1) {
            lop_pc_ready_entry(player); // real event while detached
            assert(!lop_waiting_ready_event && !session.token && !lop_event_binding.token);
            assert(lop_weight_cleanup_pending()&&!process_tainted); // no exact retained owner/image proof
            lop_weight_owner=(LOPWeightOwnership){0}; // independent synthetic fixture cleanup only
            puts("lies_of_p_weight_known_pending_disconnect_no_poison_ok");
        }
    }
    atomic_store(&lop_consume_installed,false);
    atomic_store(&lop_lifecycle_installed,false);
    atomic_store(&lop_load_installed,false);
    lop_combat_fixture_link(player,0,NULL);
    puts("lies_of_p_process_ready_barrier_across_leases_ok");
    player=&objects[1];
}
#endif

#if defined(__arm64__) || defined(__aarch64__)
static LOPPacket selected_packet(uint32_t op,uint64_t token,int32_t qty,uint64_t nonce){
    LOPPacket packet=lop_defaults();
    packet.operation=op;packet.binding=token;packet.value=qty;
    packet.reserved_tail=(uint32_t)nonce;packet.reserved_end=(uint32_t)(nonce>>32);
    return packet;
}
static void selected_wire_cases(void){
    LOPPacket p=selected_packet(LOP_SELECTED_QUERY,17,0,0),decoded;
    assert(lop_decode(&p,sizeof p,&decoded));
    p.reserved_tail=1;assert(!lop_decode(&p,sizeof p,&decoded));p.reserved_tail=0;
    p.value=1;assert(!lop_decode(&p,sizeof p,&decoded));p.value=0;
    p.binding=0;assert(!lop_decode(&p,sizeof p,&decoded));
    p=selected_packet(LOP_SELECTED_SET,17,30,UINT64_C(0xf123456789abcdef));
    assert(lop_decode(&p,sizeof p,&decoded)&&lop_selection_nonce(&decoded)==UINT64_C(0xf123456789abcdef));
    p.reserved=1;assert(!lop_decode(&p,sizeof p,&decoded));p.reserved=0;
    p.value=0;assert(!lop_decode(&p,sizeof p,&decoded));p.value=31;assert(!lop_decode(&p,sizeof p,&decoded));p.value=1;
    p.binding=0;assert(!lop_decode(&p,sizeof p,&decoded));p.binding=17;
    p.reserved_tail=p.reserved_end=0;assert(!lop_decode(&p,sizeof p,&decoded));
    for(uint32_t op=LOP_READ;op<=LOP_DISABLE_ALL;++op){
        p=selected_packet(op,op==LOP_READ||op==LOP_DISABLE_ALL?0:17,0,1);
        assert(!lop_decode(&p,sizeof p,&decoded));
    }
    p=selected_packet(LOP_APPLY,17,0,0);p.mask=LOP_CAP_SELECTED_ITEM;
    assert(!lop_decode(&p,sizeof p,&decoded)); // capability never intent.
}
static MGTMailboxReceipt selected_turn(MGTMailboxSlot *slot,uint64_t hi,uint64_t lo,
    uint64_t seq,LOPPacket packet,char *report){
    unsigned before=(unsigned)atomic_load(&slot->claimed_count);
    assert(mgt_mailbox_submit(slot,hi,lo,seq,&packet,sizeof packet)==MGT_MAILBOX_OK);
    gameFrame();memset(report,0,LOP_REPORT_CAPACITY);
    MGTMailboxReceipt receipt;
    assert(mgt_mailbox_read(slot,hi,lo,seq,&receipt,report,LOP_REPORT_CAPACITY)==MGT_MAILBOX_OK);
    assert(atomic_load(&slot->claimed_count)==before+1);
    bool observation=packet.operation==LOP_READ||packet.operation==LOP_SELECTED_QUERY||
        packet.operation==LOP_HUMANITY_QUERY||packet.operation==LOP_WHEEL_QUERY;
    if(receipt.outcome==MGT_MAILBOX_SUCCESS)
        assert(mgtMailboxRetirableObservation(&active_lease)==observation);
    if(receipt.outcome!=MGT_MAILBOX_UNKNOWN)
        assert(mgt_mailbox_ack(slot,hi,lo,seq)==MGT_MAILBOX_OK);
    return receipt;
}
static void selected_inventory_mailbox(MGTUnrealAPI *ue){
    selected_wire_cases();api=fixture_runtime(ue);
    atomic_store(&lop_consume_installed,true);atomic_store(&lop_lifecycle_installed,true);
    atomic_store(&lop_load_installed,true);lop_lifecycle_image=UINT64_C(0x100000000);
    lop_combat_fixture_link(player,0,(void *)(lop_lifecycle_image+LOP_PC_VPTR_RVA));
    fixture_init_complete=true;lop_pc_ready_original=fixture_ready_original;lop_pc_ready_entry(player);
    selected_supported=true;selected_visible=true;selected_held=3;selected_row=11;
    selected_uncertain=selected_owner_lost=false;
    uint64_t prior_nonce=lop_query_nonce_counter;
    for(unsigned pass=0;pass<3;++pass){
        char path[]="/tmp/mgt-lop-selected-XXXXXX",diagnostic[128],report[LOP_REPORT_CAPACITY];
        int fd=mkstemp(path);
        assert(fd>=0&&unlink(path)==0&&fchmod(fd,0600)==0&&ftruncate(fd,sizeof(MGTMailboxSlot))==0);
        MGTMailboxSlot *slot=mmap(NULL,sizeof(*slot),PROT_READ|PROT_WRITE,MAP_SHARED,fd,0);
        assert(slot!=MAP_FAILED);
        uint64_t hi=101+pass,lo=111+pass,seq=0;uint32_t producer=(uint32_t)getppid();
        assert(mgt_mailbox_init(slot,hi,lo,producer,(uint32_t)getpid())==MGT_MAILBOX_OK);
        int wake=fixture_install(fd,hi,lo,producer,diagnostic,sizeof diagnostic);
        unsigned reads=selected_captures,sets=selected_writes;
#define TURN(op,token,qty,nonce) selected_turn(slot,hi,lo,++seq,selected_packet(op,token,qty,nonce),report)
#define SUCCESS(expr) do {MGTMailboxReceipt r=(expr);assert(r.outcome==MGT_MAILBOX_SUCCESS&&!r.status);} while(0)
#define REFUSAL(expr,code) do {MGTMailboxReceipt r=(expr);assert(r.outcome==MGT_MAILBOX_ERROR&&r.status==(code)&&!process_tainted);} while(0)
        assert(!lop_selected_cache.nonce&&lop_query_nonce_counter==prior_nonce);
        SUCCESS(TURN(LOP_READ,0,0,0));
        uint64_t token=session.token;
        assert(token&&(lop_event_capabilities()&LOP_CAP_SELECTED_ITEM)&&
            !(lop_intent_capabilities()&LOP_CAP_SELECTED_ITEM)&&!strstr(report,"\"selectedRule\"")&&selected_captures==reads);
        SUCCESS(TURN(LOP_SELECTED_QUERY,token,0,0));
        uint64_t nonce=lop_selected_cache.nonce;char nonce_field[64];
        snprintf(nonce_field,sizeof nonce_field,"\"selectedNonce\":\"%llu\"",(unsigned long long)nonce);
        assert(nonce>prior_nonce&&strstr(report,nonce_field)&&strstr(report,"\"selectedRule\":18")&&
            strstr(report,"\"selectedCount\":3")&&strstr(report,"\"selectedCap\":30")&&
            strstr(report,"\"selectedStored\":20")&&strstr(report,"\"selectedSavePending\":false")&&selected_writes==sets);
        if(pass==0){
            SUCCESS(TURN(LOP_READ,0,0,0));assert(!strstr(report,"\"selectedNonce\"")&&selected_captures==reads+1);
            SUCCESS(TURN(LOP_SELECTED_QUERY,token,0,0));uint64_t fresh=lop_selected_cache.nonce;
            assert(fresh>nonce);
            REFUSAL(TURN(LOP_SELECTED_SET,token,5,nonce),LOP_CHANGED);assert(lop_selected_cache.nonce==fresh&&selected_writes==sets);
            SUCCESS(TURN(LOP_SELECTED_SET,token,5,fresh));
            assert(strstr(report,"\"selectedCount\":5")&&strstr(report,"\"selectedSavePending\":true")&&
                !strstr(report,"\"selectedNonce\"")&&!lop_selected_cache.nonce&&selected_writes==sets+1);
            assert(mgt_mailbox_submit(slot,hi,lo,seq,&(LOPPacket){0},sizeof(LOPPacket))!=MGT_MAILBOX_OK);
            REFUSAL(TURN(LOP_SELECTED_SET,token,8,fresh),LOP_CHANGED);assert(selected_writes==sets+1);
            SUCCESS(TURN(LOP_SELECTED_QUERY,token,0,0));nonce=lop_selected_cache.nonce;++selected_row;
            REFUSAL(TURN(LOP_SELECTED_SET,token,6,nonce),LOP_CHANGED);assert(!lop_selected_cache.nonce&&selected_writes==sets+1);
            SUCCESS(TURN(LOP_SELECTED_QUERY,token,0,0));nonce=lop_selected_cache.nonce;
            selected_visible=false;REFUSAL(TURN(LOP_SELECTED_QUERY,token,0,0),LOP_NOT_READY);
            assert(!lop_selected_cache.nonce&&selected_writes==sets+1);selected_visible=true;
            SUCCESS(TURN(LOP_SELECTED_QUERY,token,0,0));nonce=lop_selected_cache.nonce;
            REFUSAL(TURN(LOP_SELECTED_QUERY,token^1,0,0),LOP_CHANGED);assert(!lop_selected_cache.nonce&&selected_writes==sets+1);
            SUCCESS(TURN(LOP_SELECTED_QUERY,token,0,0));nonce=lop_selected_cache.nonce;
            SUCCESS(TURN(LOP_DISABLE_ALL,0,0,0));assert(!lop_selected_cache.nonce&&!strstr(report,"\"selectedRule\""));
            REFUSAL(TURN(LOP_SELECTED_SET,token,6,nonce),LOP_CHANGED);assert(selected_writes==sets+1);
            SUCCESS(TURN(LOP_SELECTED_QUERY,token,0,0));nonce=lop_selected_cache.nonce;
            lop_waiting_ready_event=true;lop_lifecycle_reset(false);assert(!lop_selected_cache.nonce);
            lop_pc_ready_entry(player);assert(session.token&&session.token!=token);
            REFUSAL(TURN(LOP_SELECTED_SET,session.token,6,nonce),LOP_CHANGED);
            // Lose the ACK of an actual successful query. The replacement
            // lease must retire this nonce and remain available for a new one.
            LOPPacket query=selected_packet(LOP_SELECTED_QUERY,session.token,0,0);
            assert(mgt_mailbox_submit(slot,hi,lo,++seq,&query,sizeof query)==MGT_MAILBOX_OK);
            gameFrame();
            MGTMailboxReceipt seen;
            assert(mgt_mailbox_read(slot,hi,lo,seq,&seen,report,sizeof report)==MGT_MAILBOX_OK);
            assert(seen.outcome==MGT_MAILBOX_SUCCESS&&mgtMailboxRetirableObservation(&active_lease));
            prior_nonce=lop_query_nonce_counter;assert(lop_selected_cache.nonce==prior_nonce);
            assert(mgt_mailbox_close(slot,hi,lo)==MGT_MAILBOX_OK);gameFrame();
            assert(!lop_selected_cache.nonce&&lop_query_nonce_counter==prior_nonce&&!process_tainted);
        } else {
            selected_uncertain=pass==1;selected_owner_lost=pass==2;
            MGTMailboxReceipt result=TURN(LOP_SELECTED_SET,token,7,nonce);
            assert(result.outcome==MGT_MAILBOX_ERROR&&result.status==LOP_UNCONFIRMED&&
                !process_tainted&&!(mgt_mailbox_flags(slot)&MGT_MAILBOX_POISONED_FLAG));
            assert(!lop_selected_cache.nonce&&selected_writes==sets+1);
            selected_uncertain=selected_owner_lost=false;
            if(pass==2)lop_pc_ready_entry(player); // distinct verified native owner
            SUCCESS(TURN(LOP_READ,0,0,0));token=session.token;assert(token);
            REFUSAL(TURN(LOP_SELECTED_SET,token,7,nonce),LOP_CHANGED);
            SUCCESS(TURN(LOP_SELECTED_QUERY,token,0,0));
            assert(strstr(report,"\"selectedCount\":7")&&selected_writes==sets+1);
            prior_nonce=lop_query_nonce_counter;
            assert(mgt_mailbox_close(slot,hi,lo)==MGT_MAILBOX_OK);gameFrame();
            assert(!process_tainted&&!lop_selected_cache.nonce);
        }
        fixture_retire_mapping(slot,wake);
        selected_held=3;selected_uncertain=selected_owner_lost=false;
#undef TURN
#undef SUCCESS
#undef REFUSAL
    }
    selected_supported=false;
    atomic_store(&lop_consume_installed,false);atomic_store(&lop_lifecycle_installed,false);atomic_store(&lop_load_installed,false);
    lop_combat_fixture_link(player,0,NULL);player=&objects[1];
    puts("lies_of_p_selected_inventory_native_command_nonce_receipt_no_replay_ok");
}
#endif

#if defined(__arm64__) || defined(__aarch64__)
static LOPPacket acquisition_packet(uint32_t op,uint64_t token,int32_t value,uint64_t nonce,bool confirmed){
    LOPPacket p=selected_packet(op,token,value,nonce);p.reserved=confirmed?1:0;return p;
}
static void acquisition_wire_cases(void){
    LOPPacket p,decoded;
    const uint32_t queries[]={LOP_HUMANITY_QUERY,LOP_WHEEL_QUERY};
    const uint32_t writes[]={LOP_HUMANITY_INCREASE,LOP_WHEEL_GRANT};
    for(unsigned i=0;i<2;++i){
        p=acquisition_packet(queries[i],17,0,0,false);assert(lop_decode(&p,sizeof p,&decoded));
        p.reserved=1;assert(!lop_decode(&p,sizeof p,&decoded));p.reserved=0;
        p.reserved_end=1;assert(!lop_decode(&p,sizeof p,&decoded));p.reserved_end=0;
        p.value=1;assert(!lop_decode(&p,sizeof p,&decoded));p.value=0;p.binding=0;assert(!lop_decode(&p,sizeof p,&decoded));
        int32_t cap=i==0?1800:30;
        p=acquisition_packet(writes[i],17,cap,UINT64_C(0xf0123456789abcde),true);
        assert(lop_decode(&p,sizeof p,&decoded)&&lop_selection_nonce(&decoded)==UINT64_C(0xf0123456789abcde));
        p.reserved=0;assert(!lop_decode(&p,sizeof p,&decoded));p.reserved=2;assert(!lop_decode(&p,sizeof p,&decoded));p.reserved=1;
        p.value=cap+1;assert(!lop_decode(&p,sizeof p,&decoded));p.value=0;assert(!lop_decode(&p,sizeof p,&decoded));p.value=1;
        p.binding=0;assert(!lop_decode(&p,sizeof p,&decoded));p.binding=17;
        p.reserved_tail=p.reserved_end=0;assert(!lop_decode(&p,sizeof p,&decoded));
    }
    p=selected_packet(LOP_APPLY,17,0,0);p.mask=LOP_CAP_HUMANITY;assert(!lop_decode(&p,sizeof p,&decoded));
    p.mask=LOP_CAP_WHEEL;assert(!lop_decode(&p,sizeof p,&decoded));
}
static void acquisition_mailbox(MGTUnrealAPI*ue){
    acquisition_wire_cases();api=fixture_runtime(ue);
    atomic_store(&lop_consume_installed,true);atomic_store(&lop_lifecycle_installed,true);
    atomic_store(&lop_load_installed,true);lop_lifecycle_image=UINT64_C(0x100000000);
    lop_combat_fixture_link(player,0,(void *)(lop_lifecycle_image+LOP_PC_VPTR_RVA));
    fixture_init_complete=true;lop_pc_ready_original=fixture_ready_original;lop_pc_ready_entry(player);
    acquisition_supported=acquisition_visible=true;selected_supported=selected_visible=true;selected_held=3;selected_row=11;
    acquisition_data_id=100;acquisition_instance_id=101;
    uint64_t prior_nonce=lop_query_nonce_counter;
    for(unsigned pass=0;pass<3;++pass){
        humanity_live=(LOPHumanityValue){.system=201,.db=202,.pc_info=203,.constants=204,.delegate=205,.listener_name=206,.timer=207,.points=119,.band=1};
        wheel_live=(LOPGrantValue){.system=301,.inventory=302,.locker=303,.asset=304,.stack=305,.buffer=306,.name=307,.occupied=3,.stored=20,.capacity=30};
        acquisition_unknown=acquisition_owner_lost=acquisition_refused=false;
        char path[]="/tmp/mgt-lop-acq-XXXXXX",diagnostic[128],report[LOP_REPORT_CAPACITY];
        int fd=mkstemp(path);assert(fd>=0&&unlink(path)==0&&fchmod(fd,0600)==0&&ftruncate(fd,sizeof(MGTMailboxSlot))==0);
        MGTMailboxSlot*slot=mmap(NULL,sizeof(*slot),PROT_READ|PROT_WRITE,MAP_SHARED,fd,0);assert(slot!=MAP_FAILED);
        uint64_t hi=121+pass,lo=131+pass,seq=0;uint32_t producer=(uint32_t)getppid();
        assert(mgt_mailbox_init(slot,hi,lo,producer,(uint32_t)getpid())==MGT_MAILBOX_OK);
        int wake=fixture_install(fd,hi,lo,producer,diagnostic,sizeof diagnostic);
        unsigned begins=acquisition_begins,hq=humanity_queries,wq=wheel_queries,hw=humanity_writes,ww=wheel_writes;
#define ACQ(op,token,val,nonce,confirm) selected_turn(slot,hi,lo,++seq,acquisition_packet(op,token,val,nonce,confirm),report)
#define OK(expr) do{MGTMailboxReceipt z=(expr);assert(z.outcome==MGT_MAILBOX_SUCCESS&&!z.status);}while(0)
#define ACQ_REFUSED(expr,code) do{MGTMailboxReceipt z=(expr);assert(z.outcome==MGT_MAILBOX_ERROR&&z.status==(code)&&!process_tainted);}while(0)
#define CACHE_EMPTY() (!lop_humanity_cache.nonce&&!lop_wheel_cache.nonce&&!lop_selected_cache.nonce)
        assert(CACHE_EMPTY()&&lop_query_nonce_counter==prior_nonce);
        OK(ACQ(LOP_READ,0,0,0,false));uint64_t token=session.token;
        assert(token&&(lop_event_capabilities()&(LOP_CAP_HUMANITY|LOP_CAP_WHEEL))==(LOP_CAP_HUMANITY|LOP_CAP_WHEEL)&&
            !(lop_intent_capabilities()&(LOP_CAP_HUMANITY|LOP_CAP_WHEEL))&&acquisition_begins==begins&&
            !strstr(report,"\"acqHumanityPoints\"")&&!strstr(report,"\"wheelCount\""));
        if(pass<2){
            OK(ACQ(LOP_HUMANITY_QUERY,token,0,0,false));uint64_t hn=lop_humanity_cache.nonce;
            assert(hn>prior_nonce&&strstr(report,"\"acqHumanityPoints\":119")&&strstr(report,"\"acqHumanityBand\":1")&&
                strstr(report,"\"acqHumanityNonce\"")&&strstr(report,"\"acqHumanitySavePending\":false")&&!strstr(report,"\"wheelCount\""));
            if(pass==0){
                OK(ACQ(LOP_READ,0,0,0,false));assert(humanity_queries==hq+1&&wheel_queries==wq&&!strstr(report,"\"acqHumanityNonce\""));
                OK(ACQ(LOP_WHEEL_QUERY,token,0,0,false));uint64_t wn=lop_wheel_cache.nonce;assert(wn>hn&&!lop_humanity_cache.nonce);
                assert(strstr(report,"\"wheelCount\":3")&&strstr(report,"\"wheelCap\":30")&&strstr(report,"\"wheelStored\":20")&&
                    strstr(report,"\"wheelSavePending\":false")&&strstr(report,"\"wheelNonce\"")&&!strstr(report,"\"acqHumanityPoints\""));
                ACQ_REFUSED(ACQ(LOP_HUMANITY_INCREASE,token,1,hn,true),LOP_CHANGED);assert(lop_wheel_cache.nonce==wn&&humanity_writes==hw);
                ACQ_REFUSED(ACQ(LOP_WHEEL_GRANT,token,28,wn,true),LOP_INVALID);assert(CACHE_EMPTY()&&wheel_writes==ww);
                OK(ACQ(LOP_WHEEL_QUERY,token,0,0,false));wn=lop_wheel_cache.nonce;++wheel_live.stack;
                ACQ_REFUSED(ACQ(LOP_WHEEL_GRANT,token,1,wn,true),LOP_CHANGED);assert(CACHE_EMPTY()&&wheel_writes==ww);
                OK(ACQ(LOP_WHEEL_QUERY,token,0,0,false));wn=lop_wheel_cache.nonce;
                ACQ_REFUSED(ACQ(LOP_WHEEL_GRANT,token,1,wn,false),LOP_INVALID);assert(lop_wheel_cache.nonce==wn&&wheel_writes==ww);
                acquisition_refused=true;ACQ_REFUSED(ACQ(LOP_WHEEL_GRANT,token,1,wn,true),LOP_INVALID);
                assert(CACHE_EMPTY()&&wheel_writes==ww);acquisition_refused=false;
                OK(ACQ(LOP_WHEEL_QUERY,token,0,0,false));wn=lop_wheel_cache.nonce;unsigned before_query=wheel_queries;
                OK(ACQ(LOP_WHEEL_GRANT,token,2,wn,true));
                assert(CACHE_EMPTY()&&wheel_writes==ww+1&&wheel_queries==before_query&&strstr(report,"\"wheelCount\":5")&&
                    strstr(report,"\"wheelSavePending\":true")&&!strstr(report,"\"wheelNonce\"")&&wheel_live.stored==20);
                ACQ_REFUSED(ACQ(LOP_WHEEL_GRANT,token,2,wn,true),LOP_CHANGED);assert(wheel_writes==ww+1);
                OK(ACQ(LOP_HUMANITY_QUERY,token,0,0,false));hn=lop_humanity_cache.nonce;
                OK(ACQ(LOP_SELECTED_QUERY,token,0,0,false));assert(lop_selected_cache.nonce>hn&&!lop_humanity_cache.nonce);
                ACQ_REFUSED(ACQ(LOP_HUMANITY_INCREASE,token,1,hn,true),LOP_CHANGED);
                OK(ACQ(LOP_HUMANITY_QUERY,token,0,0,false));hn=lop_humanity_cache.nonce;assert(!lop_selected_cache.nonce);
                ++acquisition_data_id;ACQ_REFUSED(ACQ(LOP_HUMANITY_INCREASE,token,1,hn,true),LOP_CHANGED);assert(CACHE_EMPTY()&&humanity_writes==hw);
                OK(ACQ(LOP_HUMANITY_QUERY,token,0,0,false));hn=lop_humanity_cache.nonce;++humanity_live.timer;
                ACQ_REFUSED(ACQ(LOP_HUMANITY_INCREASE,token,1,hn,true),LOP_CHANGED);assert(CACHE_EMPTY()&&humanity_writes==hw);
                OK(ACQ(LOP_HUMANITY_QUERY,token,0,0,false));hn=lop_humanity_cache.nonce;
                ACQ_REFUSED(ACQ(LOP_HUMANITY_INCREASE,token,1800,hn,true),LOP_INVALID);assert(CACHE_EMPTY()&&humanity_writes==hw);
                OK(ACQ(LOP_HUMANITY_QUERY,token,0,0,false));hn=lop_humanity_cache.nonce;before_query=humanity_queries;
                OK(ACQ(LOP_HUMANITY_INCREASE,token,1,hn,true));
                assert(CACHE_EMPTY()&&humanity_writes==hw+1&&humanity_queries==before_query&&
                    strstr(report,"\"acqHumanityPoints\":120")&&strstr(report,"\"acqHumanityBand\":2")&&
                    strstr(report,"\"acqHumanitySavePending\":true")&&!strstr(report,"\"acqHumanityNonce\"")&&
                    strstr(report,"\"humanity\":120")&&strstr(report,"\"humanityLevel\":2"));
                ACQ_REFUSED(ACQ(LOP_HUMANITY_INCREASE,token,1,hn,true),LOP_CHANGED);assert(humanity_writes==hw+1);
                OK(ACQ(LOP_HUMANITY_QUERY,token,0,0,false));hn=lop_humanity_cache.nonce;
                acquisition_visible=false;ACQ_REFUSED(ACQ(LOP_WHEEL_QUERY,token,0,0,false),LOP_NOT_READY);assert(CACHE_EMPTY());acquisition_visible=true;
                OK(ACQ(LOP_HUMANITY_QUERY,token,0,0,false));OK(ACQ(LOP_DISABLE_ALL,0,0,0,false));assert(CACHE_EMPTY());
                OK(ACQ(LOP_WHEEL_QUERY,token,0,0,false));wn=lop_wheel_cache.nonce;
                lop_waiting_ready_event=true;lop_lifecycle_reset(false);assert(CACHE_EMPTY());
                lop_pc_ready_entry(player);assert(session.token&&session.token!=token);
                ACQ_REFUSED(ACQ(LOP_WHEEL_GRANT,session.token,1,wn,true),LOP_CHANGED);
                OK(ACQ(LOP_HUMANITY_QUERY,session.token,0,0,false));prior_nonce=lop_query_nonce_counter;
                assert(mgt_mailbox_close(slot,hi,lo)==MGT_MAILBOX_OK);gameFrame();
                assert(CACHE_EMPTY()&&lop_query_nonce_counter==prior_nonce&&!process_tainted);
            } else {
                acquisition_unknown=true;
                MGTMailboxReceipt z=ACQ(LOP_HUMANITY_INCREASE,token,1,hn,true);
                assert(z.outcome==MGT_MAILBOX_ERROR&&z.status==LOP_UNCONFIRMED&&humanity_writes==hw+1&&!process_tainted);
                assert(CACHE_EMPTY()&&!(mgt_mailbox_flags(slot)&MGT_MAILBOX_POISONED_FLAG));
                acquisition_unknown=false;
                OK(ACQ(LOP_READ,0,0,0,false));
                ACQ_REFUSED(ACQ(LOP_HUMANITY_INCREASE,token,1,hn,true),LOP_CHANGED);
                OK(ACQ(LOP_HUMANITY_QUERY,token,0,0,false));
                assert(humanity_writes==hw+1&&strstr(report,"\"acqHumanityPoints\":120"));
                prior_nonce=lop_query_nonce_counter;
            }
        } else {
            OK(ACQ(LOP_WHEEL_QUERY,token,0,0,false));uint64_t wn=lop_wheel_cache.nonce;assert(wn>prior_nonce);
            acquisition_owner_lost=true;
            MGTMailboxReceipt z=ACQ(LOP_WHEEL_GRANT,token,1,wn,true);
            assert(z.outcome==MGT_MAILBOX_ERROR&&z.status==LOP_UNCONFIRMED&&wheel_writes==ww+1&&!process_tainted);
            assert(CACHE_EMPTY()&&!(mgt_mailbox_flags(slot)&MGT_MAILBOX_POISONED_FLAG));
            acquisition_owner_lost=false;lop_pc_ready_entry(player);
            OK(ACQ(LOP_READ,0,0,0,false));token=session.token;assert(token);
            ACQ_REFUSED(ACQ(LOP_WHEEL_GRANT,token,1,wn,true),LOP_CHANGED);
            OK(ACQ(LOP_WHEEL_QUERY,token,0,0,false));
            assert(wheel_writes==ww+1&&strstr(report,"\"wheelCount\":4"));
            prior_nonce=lop_query_nonce_counter;
        }
        if(pass) {
            assert(mgt_mailbox_close(slot,hi,lo)==MGT_MAILBOX_OK);gameFrame();
            assert(CACHE_EMPTY()&&!process_tainted);
        }
        fixture_retire_mapping(slot,wake);
#undef ACQ
#undef OK
#undef ACQ_REFUSED
#undef CACHE_EMPTY
    }
    acquisition_supported=selected_supported=false;
    atomic_store(&lop_consume_installed,false);atomic_store(&lop_lifecycle_installed,false);atomic_store(&lop_load_installed,false);
    lop_combat_fixture_link(player,0,NULL);player=&objects[1];
    puts("lies_of_p_acquisition_native_command_typed_provenance_consent_no_replay_ok");
}
#endif

#if defined(__arm64__) || defined(__aarch64__)
static bool durability_metric(uint32_t metric){return metric==LOP_METRIC_DURABILITY||metric==LOP_METRIC_MAX_DURABILITY;}
static LOPPacket metric_packet(uint32_t metric,uint64_t token,int32_t value,uint64_t item){
    LOPPacket p=selected_packet(LOP_METRIC,token,value,item);p.mask=metric;return p;
}
static void metric_wire_cases(void){
    LOPPacket decoded;
    int32_t lowest[LOP_METRIC_COUNT]={1,0,0,0,1,0,1},highest[LOP_METRIC_COUNT];
    for(uint32_t i=0;i<LOP_METRIC_COUNT;++i){
        if(i>=LOP_METRIC_MAX_HEALTH)lowest[i]=1;
        highest[i]=i==LOP_METRIC_HUMANITY?1800:i==LOP_METRIC_HUMANITY_LEVEL?10:INT32_MAX;
    }
    for(uint32_t i=0;i<LOP_METRIC_COUNT;++i){
        uint64_t item=durability_metric(i)?UINT64_C(0xf123456789abcdef):0;
        LOPPacket p=metric_packet(i,17,lowest[i],item);assert(lop_decode(&p,sizeof p,&decoded)&&lop_selection_nonce(&decoded)==item);
        p.value=highest[i];assert(lop_decode(&p,sizeof p,&decoded));
        if(highest[i]<INT32_MAX){p.value=highest[i]+1;assert(!lop_decode(&p,sizeof p,&decoded));}
        p.value=lowest[i]-1;assert(!lop_decode(&p,sizeof p,&decoded));
        p=metric_packet(i,0,lowest[i],item);assert(!lop_decode(&p,sizeof p,&decoded));
        p=metric_packet(i,17,lowest[i],durability_metric(i)?0:1);assert(!lop_decode(&p,sizeof p,&decoded));
    }
    LOPPacket p=metric_packet(LOP_METRIC_COUNT,17,1,0);assert(!lop_decode(&p,sizeof p,&decoded));
    p=selected_packet(LOP_ERGO,17,1,0);p.mask=1;assert(!lop_decode(&p,sizeof p,&decoded));
}
static int32_t fixture_weapon_points(void){
    int32_t n;memcpy(&n,lop_fighter.weapon+LOP_WEAPON_ITEM_SHARPNESS_OFFSET,sizeof n);return n;
}
static void metric_mailbox(MGTUnrealAPI *ue){
    metric_wire_cases();api=fixture_runtime(ue);
    atomic_store(&lop_consume_installed,true);atomic_store(&lop_lifecycle_installed,true);
    atomic_store(&lop_load_installed,true);lop_lifecycle_image=UINT64_C(0x100000000);
    lop_combat_fixture_link(player,0,(void *)(lop_lifecycle_image+LOP_PC_VPTR_RVA));
    memset(fixture_durability_slot,0,sizeof fixture_durability_slot);
    lop_combat_fixture_link(lop_fighter.equipment,LOP_EQUIPMENT_SLOT_STATE_OFFSET,fixture_durability_slot);
    fixture_durability_point=25;fixture_durability_max=100;
    fixture_init_complete=true;lop_pc_ready_original=fixture_ready_original;lop_pc_ready_entry(player);
    acquisition_supported=acquisition_visible=true;
    acquisition_unknown=acquisition_owner_lost=acquisition_refused=false;
    humanity_live=(LOPHumanityValue){.system=201,.db=202,.pc_info=203,.constants=204,.delegate=205,.listener_name=206,.timer=207,.points=119,.band=1};
    char path[]="/tmp/mgt-lop-metric-XXXXXX",diagnostic[128],report[LOP_REPORT_CAPACITY];
    int fd=mkstemp(path);assert(fd>=0&&unlink(path)==0&&fchmod(fd,0600)==0&&ftruncate(fd,sizeof(MGTMailboxSlot))==0);
    MGTMailboxSlot *slot=mmap(NULL,sizeof(*slot),PROT_READ|PROT_WRITE,MAP_SHARED,fd,0);assert(slot!=MAP_FAILED);
    uint64_t hi=141,lo=151,seq=0;uint32_t producer=(uint32_t)getppid();
    assert(mgt_mailbox_init(slot,hi,lo,producer,(uint32_t)getpid())==MGT_MAILBOX_OK);
    int wake=fixture_install(fd,hi,lo,producer,diagnostic,sizeof diagnostic);
#define SET(metric,val) selected_turn(slot,hi,lo,++seq,metric_packet(metric,token,val,durability_metric(metric)?weapon_owner:0),report)
#define SET_OK(metric,val) do{MGTMailboxReceipt z=SET(metric,val);assert(z.outcome==MGT_MAILBOX_SUCCESS&&!z.status);}while(0)
#define SET_ENDS(metric,val,code) do{MGTMailboxReceipt z=SET(metric,val);assert(z.outcome==MGT_MAILBOX_ERROR&&z.status==(code)&&!process_tainted);}while(0)
    uint64_t token=0,weapon_owner=0;
    assert(selected_turn(slot,hi,lo,++seq,selected_packet(LOP_READ,0,0,0),report).outcome==MGT_MAILBOX_SUCCESS);
    token=session.token;assert(token);
    weapon_owner=mgt_unreal_identity(&api.ue,lop_fighter.weapon);
    char owner_field[64];snprintf(owner_field,sizeof owner_field,"\"weaponOwner\":\"%llu\"",(unsigned long long)weapon_owner);
    assert(weapon_owner&&strstr(report,owner_field));

    SET_OK(0,100);assert(strstr(report,"\"vitals\":[[100,100],[30,80],[200,300],[20,150]]"));
    SET_OK(0,1);SET_OK(1,80);SET_OK(2,0);SET_OK(3,150);
    assert(strstr(report,"\"vitals\":[[1,100],[80,80],[0,300],[150,150]]"));
    SET_ENDS(3,151,LOP_INVALID);
    token^=1;SET_ENDS(0,50,LOP_CHANGED);SET_ENDS(LOP_METRIC_HUMANITY,200,LOP_CHANGED);token^=1;
    assert(lop_fixture.values[0].current==1&&lop_fixture.values[3].current==150);

    // A maximum is heard once and takes a higher current value down with it.
    SET_OK(LOP_METRIC_MAX_HEALTH,250);SET_OK(LOP_METRIC_MAX_HEALTH+3,40);
    assert(strstr(report,"\"vitals\":[[1,250],[80,80],[0,300],[40,40]]")&&lop_fixture.heard_adds==2);
    lop_fixture.multiplier=15000;
    // 101 does not exist at 150%; retain the gauge and base contribution.
    const unsigned heardBefore=lop_fixture.heard_adds;
    SET_ENDS(LOP_METRIC_MAX_HEALTH+1,101,LOP_INVALID);
    assert(lop_fixture.values[1].maximum==80&&lop_fixture.values[1].current==80&&lop_fixture.heard_adds==heardBefore);
    SET_OK(LOP_METRIC_MAX_HEALTH+1,102);assert(strstr(report,"[80,102]"));
    SET_OK(LOP_METRIC_MAX_HEALTH+1,120); // restore the base before reverting the fixture multiplier
    lop_fixture.multiplier=10000;
    token^=1;SET_ENDS(LOP_METRIC_MAX_HEALTH,50,LOP_CHANGED);token^=1;assert(lop_fixture.values[0].maximum==250);

    int32_t points=25;memcpy(lop_fighter.weapon+LOP_WEAPON_ITEM_SHARPNESS_OFFSET,&points,sizeof points);
    // Same player, same lease, another physical item in a different selected slot.
    // The earlier card is still A, and neither its points nor B (nor the shared
    // maximum buff) may change on an A->B stale edit.
    int32_t alternate_points=40;memcpy(lop_fighter.alternate_weapon+LOP_WEAPON_ITEM_SHARPNESS_OFFSET,&alternate_points,sizeof alternate_points);
    fixture_durability_alternate=true;
    int32_t selected=1;memcpy(fixture_durability_slot+0xc,&selected,sizeof selected);
    const int32_t old_maximum=lop_fixture.sharpness;
    const unsigned old_writes=lop_fighter.sharpness_writes;
    SET_ENDS(LOP_METRIC_DURABILITY,45,LOP_CHANGED);
    SET_ENDS(LOP_METRIC_MAX_DURABILITY,150,LOP_CHANGED);
    int32_t untouched;memcpy(&untouched,lop_fighter.alternate_weapon+LOP_WEAPON_ITEM_SHARPNESS_OFFSET,sizeof untouched);
    assert(session.token==token&&fixture_weapon_points()==25&&untouched==40&&lop_fixture.sharpness==old_maximum&&lop_fighter.sharpness_writes==old_writes);
    assert(selected_turn(slot,hi,lo,++seq,selected_packet(LOP_READ,0,0,0),report).outcome==MGT_MAILBOX_SUCCESS);
    uint64_t alternate_owner=mgt_unreal_identity(&api.ue,lop_fighter.alternate_weapon);
    snprintf(owner_field,sizeof owner_field,"\"weaponOwner\":\"%llu\"",(unsigned long long)alternate_owner);
    assert(alternate_owner&&alternate_owner!=weapon_owner&&strstr(report,owner_field));
    fixture_durability_alternate=false;selected=0;memcpy(fixture_durability_slot+0xc,&selected,sizeof selected);
    // Same address with replaced weak serial is also not the old item.
    ++objects[10].serial;
    SET_ENDS(LOP_METRIC_DURABILITY,45,LOP_CHANGED);
    SET_ENDS(LOP_METRIC_MAX_DURABILITY,150,LOP_CHANGED);
    assert(fixture_weapon_points()==25&&lop_fixture.sharpness==old_maximum&&lop_fighter.sharpness_writes==old_writes);
    weapon_owner=mgt_unreal_identity(&api.ue,lop_fighter.weapon);
    assert(selected_turn(slot,hi,lo,++seq,selected_packet(LOP_READ,0,0,0),report).outcome==MGT_MAILBOX_SUCCESS);
    snprintf(owner_field,sizeof owner_field,"\"weaponOwner\":\"%llu\"",(unsigned long long)weapon_owner);
    assert(strstr(report,owner_field)&&session.token==token);
    SET_OK(LOP_METRIC_DURABILITY,90);assert(fixture_weapon_points()==90&&strstr(report,"\"sharpness\":90,\"maxSharpness\":100")&&
        lop_fighter.sharpness_writes==1);
    SET_ENDS(LOP_METRIC_DURABILITY,101,LOP_INVALID);assert(fixture_weapon_points()==90);
    SET_OK(LOP_METRIC_MAX_DURABILITY,50);assert(fixture_weapon_points()==50&&strstr(report,"\"sharpness\":50,\"maxSharpness\":50"));
    SET_OK(LOP_METRIC_MAX_DURABILITY,250);assert(fixture_weapon_points()==50&&strstr(report,"\"sharpness\":50,\"maxSharpness\":250"));
    lop_fighter.zones[0]=lop_fighter.zones[1]=lop_fighter.zones[2]=40; // equal zones only move together
    const int32_t sameSharpness=lop_fixture.sharpness;
    const unsigned writesBefore=lop_fighter.sharpness_writes, heardBeforeDurability=lop_fixture.heard_adds;
    SET_ENDS(LOP_METRIC_MAX_DURABILITY,200,LOP_INVALID);
    assert(lop_fixture.sharpness==sameSharpness&&fixture_weapon_points()==50&&
           lop_fighter.sharpness_writes==writesBefore&&lop_fixture.heard_adds==heardBeforeDurability);
    SET_OK(LOP_METRIC_MAX_DURABILITY,198);assert(strstr(report,"\"sharpness\":50,\"maxSharpness\":198"));
    points=0;memcpy(lop_fighter.weapon+LOP_WEAPON_ITEM_SHARPNESS_OFFSET,&points,sizeof points);
    SET_ENDS(LOP_METRIC_DURABILITY,50,LOP_NOT_READY);assert(!fixture_weapon_points()); // a broken weapon is not repaired
    int32_t sharpness=lop_fixture.sharpness;
    SET_ENDS(LOP_METRIC_MAX_DURABILITY,300,LOP_NOT_READY);assert(lop_fixture.sharpness==sharpness);

    SET_OK(0,1);assert(strstr(report,"\"level\":18")&&strstr(report,"\"attributes\":[13,11,12,13,14,15]"));
    SET_OK(LOP_METRIC_VITALITY,20);
    assert(strstr(report,"\"level\":25")&&strstr(report,"\"attributes\":[20,11,12,13,14,15]")&&lop_fighter.recalculations==1);
    assert(strstr(report,"\"levelRange\":[10,543],\"attributeRanges\":[[12,103],[10,100],[11,100],[11,100],[12,100],[14,100]]"));
    SET_ENDS(LOP_METRIC_VITALITY,11,LOP_INVALID);SET_ENDS(LOP_METRIC_VITALITY,104,LOP_INVALID);
    SET_OK(LOP_METRIC_LEVEL,18);
    assert(strstr(report,"\"level\":18")&&strstr(report,"\"attributes\":[15,11,12,13,13,14]")&&lop_fighter.recalculations==2);
    SET_ENDS(LOP_METRIC_LEVEL,9,LOP_INVALID);SET_ENDS(LOP_METRIC_LEVEL,544,LOP_INVALID);
    unsigned attribute_writes=lop_fighter.attribute_writes;
    lop_fighter.instance[LOP_GAME_INSTANCE_STATE_OFFSET]=7; // the game would save the level without its points
    SET_ENDS(LOP_METRIC_LEVEL,30,LOP_NOT_READY);SET_ENDS(LOP_METRIC_VITALITY+5,30,LOP_NOT_READY);
    SET_OK(0,2);assert(strstr(report,"\"level\":18")&&!strstr(report,"levelRange")&&lop_fighter.attribute_writes==attribute_writes);
    lop_fighter.instance[LOP_GAME_INSTANCE_STATE_OFFSET]=6;

    unsigned added=humanity_writes;
    SET_OK(LOP_METRIC_HUMANITY,120);
    assert(humanity_writes==added+1&&strstr(report,"\"humanity\":120")&&strstr(report,"\"humanityLevel\":2")&&!strstr(report,"\"acqHumanityPoints\""));
    SET_OK(LOP_METRIC_HUMANITY,120);SET_OK(LOP_METRIC_HUMANITY_LEVEL,2);
    assert(humanity_writes==added+1&&humanity_live.points==120);
    uint64_t timer=humanity_live.timer;
    SET_OK(LOP_METRIC_HUMANITY,119);assert(strstr(report,"\"humanity\":119")&&strstr(report,"\"humanityLevel\":1"));
    SET_OK(LOP_METRIC_HUMANITY_LEVEL,1);assert(humanity_writes==added+2&&humanity_live.points==119&&humanity_live.timer==timer);
    SET_OK(LOP_METRIC_HUMANITY_LEVEL,4);SET_OK(LOP_METRIC_HUMANITY_LEVEL,2);assert(humanity_writes==added+4&&humanity_live.points==120);
    SET_OK(LOP_METRIC_HUMANITY_LEVEL,4);assert(humanity_writes==added+5&&humanity_live.points==371&&strstr(report,"\"humanityLevel\":4"));
    acquisition_visible=false;SET_ENDS(LOP_METRIC_HUMANITY,400,LOP_NOT_READY);acquisition_visible=true;
    acquisition_unknown=true;SET_ENDS(LOP_METRIC_HUMANITY,400,LOP_UNCONFIRMED);acquisition_unknown=false;
    assert(humanity_writes==added+6);
    lop_fighter.lose_owner=true;SET_ENDS(LOP_METRIC_LEVEL,30,LOP_UNCONFIRMED); // the character died while the game recalculated
#undef SET
#undef SET_OK
#undef SET_ENDS
    assert(mgt_mailbox_close(slot,hi,lo)==MGT_MAILBOX_OK);gameFrame();assert(!process_tainted);
    fixture_retire_mapping(slot,wake);
    acquisition_supported=false;
    atomic_store(&lop_consume_installed,false);atomic_store(&lop_lifecycle_installed,false);atomic_store(&lop_load_installed,false);
    lop_combat_fixture_link(player,0,NULL);player=&objects[1];
    puts("lies_of_p_absolute_metric_edits_one_write_exact_readback_ok");
}
static void reinforcement_mailbox(MGTUnrealAPI *ue){
    // Existing owned slot, actual packet/lease/capability/lifecycle dispatcher.
    // The exact forge adapter has its own focused same-event debit fixture.
    api=fixture_runtime(ue);
    atomic_store(&lop_consume_installed,true);atomic_store(&lop_lifecycle_installed,true);
    atomic_store(&lop_load_installed,true);lop_lifecycle_image=UINT64_C(0x100000000);
    lop_combat_fixture_link(player,0,(void *)(lop_lifecycle_image+LOP_PC_VPTR_RVA));
    fixture_init_complete=true;lop_pc_ready_original=fixture_ready_original;lop_pc_ready_entry(player);
    LOPPacket p=lop_defaults(),decoded;p.mask=LOP_KEEP_REINFORCEMENT_MATERIALS;
    assert(lop_decode(&p,sizeof p,&decoded));p.operation=LOP_READ;assert(!lop_decode(&p,sizeof p,&decoded));
    for(unsigned pass=0;pass<2;++pass){
        char path[]="/tmp/mgt-lop-reinforcement-XXXXXX",diagnostic[128],report[LOP_REPORT_CAPACITY],field[64];
        int fd=mkstemp(path);assert(fd>=0&&unlink(path)==0&&fchmod(fd,0600)==0&&ftruncate(fd,sizeof(MGTMailboxSlot))==0);
        MGTMailboxSlot*slot=mmap(NULL,sizeof(*slot),PROT_READ|PROT_WRITE,MAP_SHARED,fd,0);assert(slot!=MAP_FAILED);
        uint64_t hi=141+pass,lo=151+pass,seq=0;uint32_t producer=(uint32_t)getppid();
        assert(mgt_mailbox_init(slot,hi,lo,producer,(uint32_t)getpid())==MGT_MAILBOX_OK);
        int wake=fixture_install(fd,hi,lo,producer,diagnostic,sizeof diagnostic);
        // Historical patched flags alone never confer a current capability.
        atomic_store(&lop_reinforce_exec_installed,true);atomic_store(&lop_reinforce_debit_installed,true);
        p=lop_defaults();p.operation=LOP_READ;
        MGTMailboxReceipt r=selected_turn(slot,hi,lo,++seq,p,report);assert(r.outcome==MGT_MAILBOX_SUCCESS&&session.token);
        assert(!lop_current_reinforce_verified&&!(lop_intent_capabilities()&LOP_KEEP_REINFORCEMENT_MATERIALS)&&
            !(lop_event_capabilities()&LOP_KEEP_REINFORCEMENT_MATERIALS)&&!lop_reinforce_gate.active);
        p=lop_defaults();p.mask=LOP_KEEP_REINFORCEMENT_MATERIALS;p.binding=session.token;
        r=selected_turn(slot,hi,lo,++seq,p,report);
        assert(r.outcome==MGT_MAILBOX_ERROR&&r.status==LOP_EVENT_UNAVAILABLE&&!atomic_load(&lop_stat_effects));
        if(!pass){
            // Reverification still requires both actual resident entries.
            atomic_store(&lop_reinforce_debit_installed,false);
            assert(!lop_optional_install_result(0,true,&lop_current_reinforce_verified));
            assert(!(lop_event_capabilities()&LOP_KEEP_REINFORCEMENT_MATERIALS));
            atomic_store(&lop_reinforce_debit_installed,true);
            assert(lop_event_capabilities()&LOP_KEEP_REINFORCEMENT_MATERIALS);
            uint64_t token=session.token,generation=lop_reinforce_gate.generation;
            LOPReinforceAdmission witness={.generation=generation};
            lop_reinforce_gate.active=&witness;
            lop_waiting_ready_event=true;lop_lifecycle_reset(false);
            assert(!lop_reinforce_gate.active&&lop_reinforce_gate.generation>generation&&!atomic_load(&lop_stat_effects));
            // Menu intent is allowed but not active/no actual forge or gauge write.
            LOPStatValue native_gauges[4];memcpy(native_gauges,lop_fixture.values,sizeof native_gauges);int speed_writes=writes;
            p=lop_defaults();p.mask=LOP_KEEP_REINFORCEMENT_MATERIALS;
            r=selected_turn(slot,hi,lo,++seq,p,report);
            snprintf(field,sizeof field,"\"intentCapabilities\":%u",lop_intent_capabilities());
            assert(r.outcome==MGT_MAILBOX_SUCCESS&&strstr(report,"\"binding\":\"0\"")&&strstr(report,"\"active\":0")&&
                strstr(report,"\"capabilities\":0")&&strstr(report,field)&&
                atomic_load(&lop_stat_desired)==LOP_KEEP_REINFORCEMENT_MATERIALS&&!atomic_load(&lop_stat_effects));
            lop_pc_ready_entry(player);
            assert(session.token&&session.token!=token&&(atomic_load(&lop_stat_effects)&LOP_REINFORCE_BIT));
            token=session.token;
            p=lop_defaults();p.operation=LOP_READ;
            r=selected_turn(slot,hi,lo,++seq,p,report);
            snprintf(field,sizeof field,"\"capabilities\":%u",lop_event_capabilities());
            assert(r.outcome==MGT_MAILBOX_SUCCESS&&strstr(report,field)&&strstr(report,"\"active\":268435456")&&
                !memcmp(native_gauges,lop_fixture.values,sizeof native_gauges)&&writes==speed_writes);
            // A stale command does not change the currently armed policy.
            generation=lop_reinforce_gate.generation;witness.generation=generation;lop_reinforce_gate.active=&witness;
            p=lop_defaults();p.binding=token^1;p.mask=LOP_KEEP_REINFORCEMENT_MATERIALS;
            r=selected_turn(slot,hi,lo,++seq,p,report);
            assert(r.outcome==MGT_MAILBOX_ERROR&&r.status==LOP_CHANGED&&lop_reinforce_gate.active==&witness&&
                lop_reinforce_gate.generation==generation&&(atomic_load(&lop_stat_effects)&LOP_REINFORCE_BIT));
            // Explicit OFF invalidates the same-event gate; later ON cannot
            // recover that old stack admission, even with the same owner.
            // OFF is a neutral full-policy application, not a replay.
            p=lop_defaults();p.binding=token;
            r=selected_turn(slot,hi,lo,++seq,p,report);
            assert(r.outcome==MGT_MAILBOX_SUCCESS&&strstr(report,"\"active\":0")&&!lop_reinforce_gate.active&&
                lop_reinforce_gate.generation>generation&&!(atomic_load(&lop_stat_effects)&LOP_REINFORCE_BIT));
            generation=lop_reinforce_gate.generation;p.mask=LOP_KEEP_REINFORCEMENT_MATERIALS;
            r=selected_turn(slot,hi,lo,++seq,p,report);
            assert(r.outcome==MGT_MAILBOX_SUCCESS&&strstr(report,"\"active\":268435456")&&
                !lop_reinforce_gate.active&&lop_reinforce_gate.generation>generation);
            generation=lop_reinforce_gate.generation;witness.generation=generation;lop_reinforce_gate.active=&witness;
            lop_waiting_ready_event=true;lop_lifecycle_reset(false);
            assert(!lop_reinforce_gate.active&&lop_reinforce_gate.generation>generation&&!atomic_load(&lop_stat_effects));
            lop_pc_ready_entry(player);assert(session.token!=token&&(atomic_load(&lop_stat_effects)&LOP_REINFORCE_BIT));
            generation=lop_reinforce_gate.generation;witness.generation=generation;lop_reinforce_gate.active=&witness;
            p=lop_defaults();p.operation=LOP_DISABLE_ALL;
            r=selected_turn(slot,hi,lo,++seq,p,report);
            assert(r.outcome==MGT_MAILBOX_SUCCESS&&strstr(report,"\"active\":0")&&!lop_reinforce_gate.active&&
                lop_reinforce_gate.generation>generation&&!atomic_load(&lop_stat_desired));
            p=lop_defaults();p.binding=session.token;p.mask=LOP_KEEP_REINFORCEMENT_MATERIALS;
            r=selected_turn(slot,hi,lo,++seq,p,report);assert(r.outcome==MGT_MAILBOX_SUCCESS);
            generation=lop_reinforce_gate.generation;witness.generation=generation;lop_reinforce_gate.active=&witness;
            assert(mgt_mailbox_close(slot,hi,lo)==MGT_MAILBOX_OK);gameFrame();
            assert(!lop_reinforce_gate.active&&lop_reinforce_gate.generation>generation&&!lop_current_reinforce_verified&&
                !atomic_load(&lop_stat_effects)&&!atomic_load(&lop_stat_desired));
        }else{
            assert(mgt_mailbox_close(slot,hi,lo)==MGT_MAILBOX_OK);gameFrame();
            // A later failed verification of historical resident entries is
            // restart-required even though no new feature was admitted.
            assert(lop_optional_install_result(INSTALL_RESTART_REQUIRED,true,&lop_current_reinforce_verified)==
                INSTALL_RESTART_REQUIRED&&process_tainted&&!lop_current_reinforce_verified);
            process_tainted=0; // independent owned fixture scenario only
        }
        fixture_retire_mapping(slot,wake);
    }
    atomic_store(&lop_reinforce_exec_installed,false);atomic_store(&lop_reinforce_debit_installed,false);
    atomic_store(&lop_consume_installed,false);atomic_store(&lop_lifecycle_installed,false);atomic_store(&lop_load_installed,false);
    lop_combat_fixture_link(player,0,NULL);player=&objects[1];
    puts("lies_of_p_reinforcement_native_toggle_current_generation_receipts_ok");
}
#endif

#if defined(__arm64__) || defined(__aarch64__)
static unsigned grinder_original_approvals,grinder_original_costs;
static bool grinder_invalidate_inside;
static void fixture_grinder_original_cost(void*sys,void*item,int32_t cost){
    (void)sys;(void)item;(void)cost;++grinder_original_costs;
    assert(!lop_grindstone_gate.debit); // unknown/fallback high cost cannot borrow an outer witness
    if(grinder_invalidate_inside)lop_grindstone_invalidate();
}
static void fixture_grinder_original_approval(void*sys,void*item,int32_t cost,void*actor,bool notify){
    (void)actor;(void)notify;++grinder_original_approvals;
    assert(!lop_grindstone_gate.approval&&!lop_grindstone_gate.debit);
    // Actual central unknown nested high bridge, not another fake entry.
    lop_item_consume_with_grindstone(fixture_grinder_original_cost,&lop_item_native_bindings,0,0,sys,item,cost);
}
static unsigned grinder_offthread_approval_calls,grinder_offthread_cost_calls;
static void fixture_grinder_offthread_cost(void *sys,void *item,int32_t cost){
    (void)sys;(void)item;(void)cost;++grinder_offthread_cost_calls;
}
static void fixture_grinder_offthread_approval(void*sys,void*item,int32_t cost,void*actor,bool notify){
    (void)sys;(void)item;(void)cost;(void)actor;(void)notify;++grinder_offthread_approval_calls;
}
static void *fixture_grinder_wrong_thread(void *unused){
    (void)unused;
    assert(!MGT_MAILBOX_ON_GAME_THREAD()&&!lop_grindstone_bridge_current());
    lop_item_approval_with_grindstone(fixture_grinder_offthread_approval,&lop_item_native_bindings,0,0,NULL,NULL,0,NULL,false);
    lop_item_consume_with_grindstone(fixture_grinder_offthread_cost,&lop_item_native_bindings,0,0,NULL,NULL,0);
    return NULL;
}
static void grinder_bridge_fixture(void){
    LOPGrindstoneApproval old={.generation=lop_grindstone_gate.generation};
    LOPGrindstoneDebit debit={&old,false};
    unsigned approvals=grinder_original_approvals,costs=grinder_original_costs;
    bool approval_installed=atomic_load(&lop_item_approval_installed),consume_installed=atomic_load(&lop_item_consume_installed);
    // Both original paths (historical pair or partial/uninstalled fallback)
    // still mask the current outer witnesses before calling exactly once.
    for(unsigned installed=0;installed<2;++installed){
        atomic_store(&lop_item_approval_installed,installed!=0);atomic_store(&lop_item_consume_installed,installed!=0);
        lop_grindstone_gate.approval=&old;lop_grindstone_gate.debit=&debit;
        lop_item_approval_with_grindstone(fixture_grinder_original_approval,&lop_item_native_bindings,0,0,NULL,NULL,0,NULL,false);
        assert(grinder_original_approvals==++approvals&&grinder_original_costs==++costs&&
            lop_grindstone_gate.approval==&old&&lop_grindstone_gate.debit==&debit);
        lop_item_consume_with_grindstone(fixture_grinder_original_cost,&lop_item_native_bindings,0,0,NULL,NULL,0);
        assert(grinder_original_costs==++costs&&lop_grindstone_gate.approval==&old&&lop_grindstone_gate.debit==&debit);
    }
    // Off-thread invocation uses only old original pipeline; cannot mask,
    // capture, invalidate, or restore the UE-thread's in-flight witnesses.
    unsigned oa=grinder_offthread_approval_calls,oc=grinder_offthread_cost_calls;
    pthread_t thread;
    assert(pthread_create(&thread,NULL,fixture_grinder_wrong_thread,NULL)==0&&pthread_join(thread,NULL)==0);
    assert(grinder_offthread_approval_calls==oa+1&&grinder_offthread_cost_calls==oc+1&&
        lop_grindstone_gate.approval==&old&&lop_grindstone_gate.debit==&debit);
    grinder_invalidate_inside=true;
    lop_item_approval_with_grindstone(fixture_grinder_original_approval,&lop_item_native_bindings,0,0,NULL,NULL,0,NULL,false);
    assert(grinder_original_approvals==++approvals&&grinder_original_costs==++costs&&
        !lop_grindstone_gate.approval&&!lop_grindstone_gate.debit&&lop_grindstone_gate.generation>old.generation);
    grinder_invalidate_inside=false;
    atomic_store(&lop_item_approval_installed,approval_installed);atomic_store(&lop_item_consume_installed,consume_installed);
}
static void grindstone_mailbox(MGTUnrealAPI *ue){
    api=fixture_runtime(ue);
    atomic_store(&lop_consume_installed,true);atomic_store(&lop_lifecycle_installed,true);
    atomic_store(&lop_load_installed,true);lop_lifecycle_image=UINT64_C(0x100000000);
    lop_combat_fixture_link(player,0,(void *)(lop_lifecycle_image+LOP_PC_VPTR_RVA));
    fixture_init_complete=true;lop_pc_ready_original=fixture_ready_original;lop_pc_ready_entry(player);
    LOPPacket p=lop_defaults(),decoded;p.mask=LOP_KEEP_SPECIAL_GRINDSTONE;
    assert(lop_decode(&p,sizeof p,&decoded));p.operation=LOP_READ;assert(!lop_decode(&p,sizeof p,&decoded));
    for(unsigned pass=0;pass<2;++pass){
        char path[]="/tmp/mgt-lop-grindstone-XXXXXX",diagnostic[128],report[LOP_REPORT_CAPACITY];
        int fd=mkstemp(path);assert(fd>=0&&unlink(path)==0&&fchmod(fd,0600)==0&&ftruncate(fd,sizeof(MGTMailboxSlot))==0);
        MGTMailboxSlot*slot=mmap(NULL,sizeof(*slot),PROT_READ|PROT_WRITE,MAP_SHARED,fd,0);assert(slot!=MAP_FAILED);
        uint64_t hi=161+pass,lo=171+pass,seq=0;uint32_t producer=(uint32_t)getppid();
        assert(mgt_mailbox_init(slot,hi,lo,producer,(uint32_t)getpid())==MGT_MAILBOX_OK);
        int wake=fixture_install(fd,hi,lo,producer,diagnostic,sizeof diagnostic);
        atomic_store(&lop_grindstone_low_installed,true);atomic_store(&lop_item_approval_installed,true);
        atomic_store(&lop_item_consume_installed,true);
        p=lop_defaults();p.operation=LOP_READ;
        MGTMailboxReceipt r=selected_turn(slot,hi,lo,++seq,p,report);assert(r.outcome==MGT_MAILBOX_SUCCESS&&session.token);
        assert(!lop_current_grindstone_verified&&!lop_current_items_verified&&
            !(lop_event_capabilities()&LOP_KEEP_SPECIAL_GRINDSTONE)&&!(lop_intent_capabilities()&LOP_KEEP_SPECIAL_GRINDSTONE));
        p=lop_defaults();p.mask=LOP_KEEP_SPECIAL_GRINDSTONE;p.binding=session.token;
        r=selected_turn(slot,hi,lo,++seq,p,report);assert(r.outcome==MGT_MAILBOX_ERROR&&r.status==LOP_EVENT_UNAVAILABLE);
        if(!pass){
            assert(!lop_optional_install_result(0,true,&lop_current_grindstone_verified));
            assert(!(lop_event_capabilities()&LOP_KEEP_SPECIAL_GRINDSTONE)); // low alone no current high pair
            atomic_store(&lop_item_consume_installed,false);
            assert(!lop_optional_install_result(0,true,&lop_current_items_verified)); // incomplete pair no cap
            assert(!(lop_event_capabilities()&LOP_KEEP_SPECIAL_GRINDSTONE));
            atomic_store(&lop_item_consume_installed,true);
            assert(lop_event_capabilities()&LOP_KEEP_SPECIAL_GRINDSTONE);
            // Actual direct bridge masks nested/fallback even when feature
            // is disabled/unknown, and invalidated parent cannot resurrect.
            grinder_bridge_fixture();
            uint64_t prior=session.token,generation=lop_grindstone_gate.generation;
            LOPGrindstoneApproval witness={.generation=generation};LOPGrindstoneDebit debit={&witness,false};
            lop_grindstone_gate.approval=&witness;lop_grindstone_gate.debit=&debit;
            lop_waiting_ready_event=true;lop_lifecycle_reset(false);
            assert(!lop_grindstone_gate.approval&&!lop_grindstone_gate.debit&&lop_grindstone_gate.generation>generation);
            p=lop_defaults();p.mask=LOP_KEEP_SPECIAL_GRINDSTONE;
            r=selected_turn(slot,hi,lo,++seq,p,report);assert(r.outcome==MGT_MAILBOX_SUCCESS&&strstr(report,"\"binding\":\"0\"")&&
                strstr(report,"\"capabilities\":0")&&strstr(report,"\"active\":0")&&
                (lop_intent_capabilities()&LOP_KEEP_SPECIAL_GRINDSTONE)&&atomic_load(&lop_stat_desired)==LOP_KEEP_SPECIAL_GRINDSTONE);
            lop_pc_ready_entry(player);assert(session.token&&session.token!=prior&&(atomic_load(&lop_stat_effects)&LOP_GRINDSTONE_BIT));
            p=lop_defaults();p.operation=LOP_READ;r=selected_turn(slot,hi,lo,++seq,p,report);
            assert(r.outcome==MGT_MAILBOX_SUCCESS&&strstr(report,"\"active\":536870912"));
            p=lop_defaults();p.binding=prior;p.mask=LOP_KEEP_SPECIAL_GRINDSTONE;
            r=selected_turn(slot,hi,lo,++seq,p,report);assert(r.outcome==MGT_MAILBOX_ERROR&&r.status==LOP_CHANGED&&
                (atomic_load(&lop_stat_effects)&LOP_GRINDSTONE_BIT));
            // Explicit OFF then ON with the same owner invalidates instead
            // of restoring any captured low/approval stack pointer.
            generation=lop_grindstone_gate.generation;witness.generation=generation;
            lop_grindstone_gate.approval=&witness;lop_grindstone_gate.debit=&debit;
            p=lop_defaults();p.binding=session.token;r=selected_turn(slot,hi,lo,++seq,p,report);
            assert(r.outcome==MGT_MAILBOX_SUCCESS&&strstr(report,"\"active\":0")&&
                !lop_grindstone_gate.approval&&!lop_grindstone_gate.debit&&lop_grindstone_gate.generation>generation);
            generation=lop_grindstone_gate.generation;p.mask=LOP_KEEP_SPECIAL_GRINDSTONE;
            r=selected_turn(slot,hi,lo,++seq,p,report);
            assert(r.outcome==MGT_MAILBOX_SUCCESS&&strstr(report,"\"active\":536870912")&&
                !lop_grindstone_gate.approval&&!lop_grindstone_gate.debit&&lop_grindstone_gate.generation>generation);
            generation=lop_grindstone_gate.generation;witness.generation=generation;
            lop_grindstone_gate.approval=&witness;lop_grindstone_gate.debit=&debit;
            lop_waiting_ready_event=true;lop_lifecycle_reset(false);
            assert(!lop_grindstone_gate.approval&&!lop_grindstone_gate.debit&&lop_grindstone_gate.generation>generation);
            lop_pc_ready_entry(player);assert(atomic_load(&lop_stat_effects)&LOP_GRINDSTONE_BIT);
            generation=lop_grindstone_gate.generation;witness.generation=generation;
            lop_grindstone_gate.approval=&witness;lop_grindstone_gate.debit=&debit;
            p=lop_defaults();p.operation=LOP_DISABLE_ALL;
            r=selected_turn(slot,hi,lo,++seq,p,report);
            assert(r.outcome==MGT_MAILBOX_SUCCESS&&strstr(report,"\"active\":0")&&!atomic_load(&lop_stat_desired)&&
                !lop_grindstone_gate.approval&&!lop_grindstone_gate.debit&&lop_grindstone_gate.generation>generation);
            p=lop_defaults();p.binding=session.token;p.mask=LOP_KEEP_SPECIAL_GRINDSTONE;
            r=selected_turn(slot,hi,lo,++seq,p,report);assert(r.outcome==MGT_MAILBOX_SUCCESS);
            generation=lop_grindstone_gate.generation;witness.generation=generation;
            lop_grindstone_gate.approval=&witness;lop_grindstone_gate.debit=&debit;
            assert(mgt_mailbox_close(slot,hi,lo)==MGT_MAILBOX_OK);gameFrame();
            assert(!lop_grindstone_gate.approval&&!lop_grindstone_gate.debit&&lop_grindstone_gate.generation>generation&&
                !lop_current_grindstone_verified&&!lop_current_items_verified&&!atomic_load(&lop_stat_desired));
        }else{
            assert(mgt_mailbox_close(slot,hi,lo)==MGT_MAILBOX_OK);gameFrame();
            assert(lop_optional_install_result(INSTALL_RESTART_REQUIRED,true,&lop_current_grindstone_verified)==
                INSTALL_RESTART_REQUIRED&&process_tainted&&!lop_current_grindstone_verified);
            process_tainted=0; // isolated owned fixture scenario only
        }
        fixture_retire_mapping(slot,wake);
    }
    atomic_store(&lop_grindstone_low_installed,false);atomic_store(&lop_item_approval_installed,false);atomic_store(&lop_item_consume_installed,false);
    atomic_store(&lop_consume_installed,false);atomic_store(&lop_lifecycle_installed,false);atomic_store(&lop_load_installed,false);
    lop_combat_fixture_link(player,0,NULL);player=&objects[1];
    puts("lies_of_p_grindstone_native_shared_bridge_generation_toggle_ok");
}
#endif

#if defined(__arm64__) || defined(__aarch64__)
static void unknown_speed_mailbox(MGTUnrealAPI *ue) {
    // Independent owned synthetic lease: native SetGlobalTimeDilation
    // clamps the requested 3.0 to 2.0. An attempted but unconfirmed value is
    // unknown, never accepted, replayed or silently restored.
    api=fixture_runtime(ue);
    atomic_store(&lop_consume_installed,true);atomic_store(&lop_lifecycle_installed,true);atomic_store(&lop_load_installed,true);
    lop_lifecycle_image=UINT64_C(0x100000000);
    lop_combat_fixture_link(player,0,(void *)(lop_lifecycle_image+LOP_PC_VPTR_RVA));
    fixture_init_complete=true;lop_pc_ready_original=fixture_ready_original;lop_pc_ready_entry(player);
    char path[]="/tmp/mgt-lop-speed-XXXXXX",diagnostic[128];
    int fd=mkstemp(path);
    assert(fd>=0 && unlink(path)==0 && fchmod(fd,0600)==0 && ftruncate(fd,sizeof(MGTMailboxSlot))==0);
    MGTMailboxSlot *slot=mmap(NULL,sizeof(*slot),PROT_READ|PROT_WRITE,MAP_SHARED,fd,0);
    assert(slot!=MAP_FAILED);
    uint64_t hi=91,lo=92;uint32_t producer=(uint32_t)getppid();
    assert(mgt_mailbox_init(slot,hi,lo,producer,(uint32_t)getpid())==MGT_MAILBOX_OK);
    int wake=fixture_install(fd,hi,lo,producer,diagnostic,sizeof diagnostic);
    LOPPacket packet={.operation=LOP_READ,.speed=1, .ergo_gain=1,.damage=1,.defense=1,.movement=1,.guard=1,.attack_speed=1,.enemy_anim=1};MGTMailboxReceipt receipt;char report[LOP_REPORT_CAPACITY];
    assert(mgt_mailbox_submit(slot,hi,lo,1,&packet,sizeof packet)==MGT_MAILBOX_OK);gameFrame();
    assert(mgt_mailbox_read(slot,hi,lo,1,&receipt,report,sizeof report)==MGT_MAILBOX_OK && receipt.outcome==MGT_MAILBOX_SUCCESS && session.token);
    assert(mgt_mailbox_ack(slot,hi,lo,1)==MGT_MAILBOX_OK);
    int before=writes;
    packet=(LOPPacket){.operation=LOP_APPLY,.speed=3, .ergo_gain=1,.damage=1,.defense=1,.movement=1,.guard=1,.attack_speed=1,.enemy_anim=1,.binding=session.token};
    assert(mgt_mailbox_submit(slot,hi,lo,2,&packet,sizeof packet)==MGT_MAILBOX_OK);gameFrame();
    assert(mgt_mailbox_read(slot,hi,lo,2,&receipt,report,sizeof report)==MGT_MAILBOX_OK &&
        receipt.outcome==MGT_MAILBOX_ERROR && receipt.status==LOP_UNCONFIRMED);
    assert(!process_tainted && !lop_world_speed.unknown && lop_world_speed.owned &&
        lop_world_speed.written==2 && dilation==2 && writes==before+1 &&
        mgt_mailbox_ack(slot,hi,lo,2)==MGT_MAILBOX_OK);
    packet=lop_defaults();packet.operation=LOP_READ;
    assert(mgt_mailbox_submit(slot,hi,lo,3,&packet,sizeof packet)==MGT_MAILBOX_OK);gameFrame();
    assert(mgt_mailbox_read(slot,hi,lo,3,&receipt,report,sizeof report)==MGT_MAILBOX_OK &&
        receipt.outcome==MGT_MAILBOX_SUCCESS && strstr(report,"\"speedOwned\":true") &&
        mgt_mailbox_ack(slot,hi,lo,3)==MGT_MAILBOX_OK);
    packet=lop_defaults();packet.mask=2;packet.binding=session.token;
    packet.reserved=LOP_APPLY_PRESERVE_SPEED;
    LOPPacket decoded;assert(lop_decode(&packet,sizeof packet,&decoded));
    packet.speed=1.5f;assert(!lop_decode(&packet,sizeof packet,&decoded));packet.speed=1;
    assert(mgt_mailbox_submit(slot,hi,lo,4,&packet,sizeof packet)==MGT_MAILBOX_OK);gameFrame();
    assert(mgt_mailbox_read(slot,hi,lo,4,&receipt,report,sizeof report)==MGT_MAILBOX_OK &&
        receipt.outcome==MGT_MAILBOX_SUCCESS && (atomic_load(&lop_stat_effects)&LOP_EFFECT_STAMINA) &&
        !lop_factor_locks && lop_world_speed.owned && dilation==2 && writes==before+1 &&
        mgt_mailbox_ack(slot,hi,lo,4)==MGT_MAILBOX_OK);
    packet=lop_defaults();packet.speed=1.5f;packet.binding=session.token;
    assert(mgt_mailbox_submit(slot,hi,lo,5,&packet,sizeof packet)==MGT_MAILBOX_OK);gameFrame();
    assert(mgt_mailbox_read(slot,hi,lo,5,&receipt,report,sizeof report)==MGT_MAILBOX_OK &&
        receipt.outcome==MGT_MAILBOX_SUCCESS && lop_world_speed.owned && dilation==1.5f &&
        writes==before+2 && mgt_mailbox_ack(slot,hi,lo,5)==MGT_MAILBOX_OK);
    packet=lop_defaults();packet.operation=LOP_DISABLE_ALL;
    assert(mgt_mailbox_submit(slot,hi,lo,6,&packet,sizeof packet)==MGT_MAILBOX_OK);gameFrame();
    assert(mgt_mailbox_read(slot,hi,lo,6,&receipt,report,sizeof report)==MGT_MAILBOX_OK &&
        receipt.outcome==MGT_MAILBOX_SUCCESS && !lop_world_speed.owned && dilation==1 &&
        writes==before+3 && mgt_mailbox_ack(slot,hi,lo,6)==MGT_MAILBOX_OK);
    // A real setter whose exact world/settings readback vanished is unsafe.
    api.ue.set_dilation=set_dilation_then_lose_settings;
    packet=lop_defaults();packet.speed=1.5f;packet.binding=session.token;
    assert(mgt_mailbox_submit(slot,hi,lo,7,&packet,sizeof packet)==MGT_MAILBOX_OK);gameFrame();
    assert(mgt_mailbox_read(slot,hi,lo,7,&receipt,report,sizeof report)==MGT_MAILBOX_OK &&
        receipt.outcome==MGT_MAILBOX_UNKNOWN && receipt.status==LOP_UNCONFIRMED);
    assert(process_tainted && lop_world_speed.unknown && dilation==1.5f && writes==before+4 &&
        (mgt_mailbox_flags(slot)&MGT_MAILBOX_POISONED_FLAG));
    assert(mgt_mailbox_submit(slot,hi,lo,8,&packet,sizeof packet)!=MGT_MAILBOX_OK);
    gameFrame();assert(writes==before+4);
    settings=&objects[2];
    fixture_retire_mapping(slot,wake);
    // Separate synthetic process scenario below, never production retry.
    process_tainted=0;lop_world_speed=(LOPWorldSpeed){0};atomic_store(&leased,false);
    lop_waiting_ready_event=false;lop_retire_events();
    atomic_store(&lop_consume_installed,false);atomic_store(&lop_lifecycle_installed,false);atomic_store(&lop_load_installed,false);
    player=&objects[1];
    puts("lies_of_p_world_speed_unknown_poison_no_replay_ok");
}
#endif

static void report_capacity(void) {
    // Serialization stress only: deliberately maximal-width numeric fields,
    // not a semantically valid game observation or an accepted wire report.
    LOPSession sample = {.token = UINT64_MAX};
    LOPScene scene = {.ergo = 999999999, .speed = 3, .ergo_gain=1,.damage=1,.defense=1,.movement=1,.guard=1,.attack_speed=1,.enemy_anim=1, .active = UINT32_MAX};
    scene.stats.valid = UINT32_MAX;
    for (int i = 0; i < LOP_STAT_COUNT; ++i)
        scene.stats.values[i] = (LOPStatValue){INT32_MIN, INT32_MIN};
    scene.combat = (LOPCombatReport){.level = INT32_MIN, .next_level_ergo = INT32_MAX,
        .humanity = INT32_MIN, .humanity_level = INT32_MIN, .sharpness = INT32_MIN,
        .max_sharpness = INT32_MIN, .data_valid = true, .attributes_valid = true,
        .can_repair = true, .weapon_owner = UINT64_MAX, .active_attributes = UINT32_MAX};
    for (int i = 0; i < LOP_ATTRIBUTE_COUNT; ++i) scene.combat.attributes[i] = INT32_MIN;
    char reply[LOP_REPORT_CAPACITY];
    assert(lop_report(&sample, &scene, reply, sizeof reply));
    size_t count = strlen(reply);
    assert(count < 1024 && count + 1 <= MGT_MAILBOX_RESULT_CAPACITY);
    assert(!lop_report(&sample, &scene, reply, count));
    assert(lop_report(&sample, &scene, reply, count + 1));
}

static void *game_thread(void *context) {
    MGTUnrealAPI *api = context;
    assert(!pthread_main_np());
    thread_id = pthread_mach_thread_np(pthread_self());
    initialized = 1;
    assert(pending && pending());
    Block_release(pending);
    pending = NULL;
    assert(completed == 1);

    assert(!mgt_unreal_world(api));
    playing = true;
    assert(mgt_unreal_world(api) == world);
    collecting = 1;
    assert(!mgt_unreal_world(api));
    collecting = 0;
    assert(!mgt_unreal_player(api, world, player_class));
    local = true;
    assert(!mgt_unreal_player(api, world, player_class));
    right_class = true;
    assert(mgt_unreal_player(api, world, player_class) == player);
    assert(!mgt_unreal_player(api, settings, player_class));
    uint64_t original = mgt_unreal_identity(api, player);
    objects[1].dying = true;
    assert(!mgt_unreal_identity(api, player));
    assert(!mgt_unreal_player(api, world, player_class));
    objects[1].dying = false;
    objects[1].serial++;
    assert(original && original != mgt_unreal_identity(api, player));

    dilation = 2;
    assert(mgt_unreal_speed(api, world) == 2 && isnan(mgt_unreal_speed(api, player)));
    dilation = 0;
    assert(isnan(mgt_unreal_speed(api, world)));
    dilation = 2;
    objects[2].dying = true;
    assert(isnan(mgt_unreal_speed(api, world)));
    objects[2].dying = false;
    settings = NULL;
    assert(isnan(mgt_unreal_speed(api, world)));
    settings = &objects[2];
    event_gate_journey(api);
    runtime_journey(api);
    interrupted_native_mutations(api);
    optional_reverify_journey();
    mailbox_journey(api);
#if defined(__arm64__) || defined(__aarch64__)
    waiting_across_leases_journey(api);
    selected_inventory_mailbox(api);
    acquisition_mailbox(api);
    metric_mailbox(api);
    reinforcement_mailbox(api);
    grindstone_mailbox(api);
#endif
    report_capacity();
#if defined(__arm64__) || defined(__aarch64__)
    unknown_speed_mailbox(api);
#endif
    exiting = 1;
    assert(!mgt_unreal_world(api));
    return NULL;
}

/* The stack frame must be gone before the queue delivers either block. */
__attribute__((noinline)) static void submit(MGTUnrealAPI *api, int ticket) {
    assert(mgt_unreal_enqueue(api, ^{
        assert(mgt_unreal_is_game_thread(api));
        completed += ticket;
    }));
}

int main(void) {
    @autoreleasepool {
        MGTUnrealAPI api = {
            .task_class = [FAppleAsyncTask class], .thread_id = &thread_id,
            .thread_initialized = &initialized, .running = &running,
            .exit_requested = &exiting, .collecting = &collecting, .engine = &world, .world = &world,
            .is_game_world = is_game_world, .has_begun_play = has_begun,
            .get_player = get_player, .is_local = is_local, .get_class = get_class,
            .is_child = is_child, .weak_assign = make_weak, .weak_get = resolve,
            .world_settings = world_settings, .get_dilation = get_dilation, .set_dilation = set_dilation
        };
        assert(!mgt_unreal_bind(0, &api));
        assert(!mgt_unreal_enqueue(&api, ^{}));
        running = 1;
        assert(!mgt_unreal_world(&api));
        assert(!mgt_unreal_enqueue(&api, NULL));
        // Wrong-thread task delivery may not establish readiness or run service.
        MGTUnrealEventGate wrong = {.api = &api, .service = event_service};
        assert(mgt_unreal_event_request(&wrong));
        deliver();
        assert(!atomic_load(&wrong.ready) && !atomic_load(&wrong.queued) && !event_services);
        submit(&api, 1);
        assert(!completed && pending);
        pthread_t thread;
        assert(pthread_create(&thread, NULL, game_thread, &api) == 0);
        assert(pthread_join(thread, NULL) == 0);
        assert(!mgt_unreal_enqueue(&api, ^{}));
        assert(!pending && completed == 1);
        assert(!mgt_unreal_is_game_thread(&api));
    }
#if defined(__arm64__) || defined(__aarch64__)
    arm64_entry_journey();
    pinned_slots_journey();
#endif
    puts("Unreal game-thread queue, native scene ownership, idle witness, interrupted writes and real mailbox lease passed");
    return 0;
}
