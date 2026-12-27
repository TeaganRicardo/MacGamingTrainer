#define MGT_LOP_DAMAGE_ADAPTER_FIXTURE 1
#include <assert.h>
#include <stdio.h>
#include "../../native/LiesOfPDamageHooks.h"

static int player,npc,foreign;
static LOPOrdinaryHitWitness standard(void) {
    return (LOPOrdinaryHitWitness){
        .received_actor=&npc,.attacker=&player,.context_attacker=&player,.context_victim=&npc,
        .skill=11,.context_skill=11,.row_skill=11,.skill_type=1,.grade=1,.npc_kind=1,.npc_faction=6,.respawn=1};
}
static unsigned original_calls;
static LOPNativeDamageResult receive(void *actor,const void *params) {
    assert(actor==&npc&&params==&player);++original_calls;
    return (LOPNativeDamageResult){{0x123,0x456,0x789,0xabc,0xdef}};
}
int main(void) {
    // Native fallback and exact generated stock BP class are the only
    // two qualified context shapes. Wrong package/name/metaclass/base or
    // retired weak identity never inherits the native ordinary adapter.
    assert(lop_damage_context_class_allowed(true,true,false,false,true,0,0,0,0));
    assert(lop_damage_context_class_allowed(true,false,true,true,true,11,11,22,22));
    assert(!lop_damage_context_class_allowed(true,false,true,true,true,12,11,22,22));
    assert(!lop_damage_context_class_allowed(true,false,true,true,true,11,11,23,22));
    assert(!lop_damage_context_class_allowed(true,false,false,true,true,11,11,22,22));
    assert(!lop_damage_context_class_allowed(true,false,true,false,true,11,11,22,22));
    assert(!lop_damage_context_class_allowed(false,false,true,true,true,11,11,22,22));
    assert(!lop_damage_context_class_allowed(true,false,true,true,false,11,11,22,22));
    assert(!lop_damage_context_class_allowed(true,true,false,false,false,0,0,0,0));
    assert(!lop_damage_context_class_allowed(true,false,true,true,true,0,0,0,0));
    static const uint8_t allowed[]={1,2,3,5,7,8,9,13};
    static const uint8_t refused[]={0,4,6,10,11,12,14,255};
    for(unsigned i=0;i<sizeof allowed;++i) {
        LOPOrdinaryHitWitness w=standard();w.skill_type=allowed[i];assert(lop_damage_native_ordinary(w));
    }
    for(unsigned i=0;i<sizeof refused;++i) {
        LOPOrdinaryHitWitness w=standard();w.skill_type=refused[i];assert(!lop_damage_native_ordinary(w));
    }
    for(unsigned f=1;f<=8;f<<=1) {
        LOPOrdinaryHitWitness w=standard();w.flags=(uint8_t)f;assert(!lop_damage_native_ordinary(w));
    }
    for(unsigned f=0x8;f<=0x40;f<<=1) {
        LOPOrdinaryHitWitness guard=standard();guard.processed_guard=(uint16_t)f;
        assert(!lop_damage_native_ordinary(guard)); // params flags remain zero
    }
    // Exact KeepHealth-only ordinary guarded chip is independent of
    // multiplier admission. Actorless/script/fall/death/reflect unknown
    // are never promoted merely because the inner native LR is shared.
    LOPOrdinaryHitWitness health=standard();assert(lop_damage_native_health_hit(health));
    health.flags=1;health.processed_guard=8;assert(lop_damage_native_health_hit(health));
    assert(!lop_damage_native_ordinary(health));
    health.processed_guard=16;assert(lop_damage_native_health_hit(health));
    health.processed_guard=0;assert(lop_damage_native_health_hit(health));
    health=standard();health.flags=4;assert(lop_damage_native_health_hit(health));
    health.flags=2;assert(lop_damage_native_health_hit(health));
    health.flags=8;assert(lop_damage_native_health_hit(health));
    health.flags=16;assert(lop_damage_native_health_hit(health)); // upper bitfield padding
    health=standard();health.processed_guard=1;assert(!lop_damage_native_health_hit(health));
    health=standard();health.processed_guard=2;assert(!lop_damage_native_health_hit(health));
    health=standard();health.processed_guard=0x20;assert(lop_damage_native_health_hit(health));
    health=standard();health.processed_guard=0x40;assert(lop_damage_native_health_hit(health));
    health=standard();health.grade=5;health.respawn=0;health.npc_phase=1;health.npc_immune=1;
    health.npc_kind=3;health.npc_faction=11;assert(lop_damage_native_health_hit(health));
    health.protected_state=true;assert(lop_damage_native_health_hit(health));
    health=standard();health.attacker=NULL;assert(!lop_damage_native_health_hit(health));
    health=standard();health.row_skill=12;assert(!lop_damage_native_health_hit(health));
    health=standard();health.skill_type=10;assert(!lop_damage_native_health_hit(health));
    // Native protected-story HP floor / stat block qualify the stronger
    // ordinary outgoing one-hit independently of plain damage factors.
    LOPOrdinaryHitWitness defeat=standard();
    assert(lop_damage_native_defeat_possible(defeat,true,8,0,0));
    assert(!lop_damage_native_defeat_possible(defeat,false,8,0,0));
    assert(!lop_damage_native_defeat_possible(defeat,true,0,0,0));
    assert(!lop_damage_native_defeat_possible(defeat,true,8,1,0));
    assert(!lop_damage_native_defeat_possible(defeat,true,8,0,1));
    defeat.processed_guard=0x8;assert(!lop_damage_native_defeat_possible(defeat,true,8,0,0));
    // A boss's static initial-phase and immunity table do not prove
    // an active native floor/protection. Its admitted hit may defeat it.
    defeat=standard();defeat.npc_phase=1;defeat.npc_immune=1;defeat.grade=5;defeat.respawn=0;
    assert(lop_damage_native_defeat_possible(defeat,true,8,0,0));
    assert(!lop_damage_native_defeat_possible(defeat,true,8,1,0));
    assert(!lop_damage_native_defeat_possible(defeat,true,8,0,1));
    defeat=standard();defeat.protected_state=true;assert(!lop_damage_native_defeat_possible(defeat,true,8,0,0));
    LOPOrdinaryHitWitness w=standard();w.npc_kind=2;w.npc_faction=7;assert(lop_damage_native_ordinary(w));
    w=standard();w.grade=5;assert(lop_damage_native_ordinary(w));
    w=standard();w.grade=2;assert(lop_damage_native_ordinary(w));
    w=standard();w.respawn=0;assert(lop_damage_native_ordinary(w));
    w=standard();w.npc_kind=3;assert(lop_damage_native_ordinary(w));
    w=standard();w.npc_faction=11;assert(lop_damage_native_ordinary(w));
    w=standard();w.npc_phase=1;assert(lop_damage_native_ordinary(w));
    w=standard();w.npc_immune=1;assert(lop_damage_native_ordinary(w));
    w=standard();w.protected_state=true;assert(!lop_damage_native_ordinary(w));
    w=standard();w.context_attacker=&foreign;assert(!lop_damage_native_ordinary(w));
    w=standard();w.context_victim=&foreign;assert(!lop_damage_native_ordinary(w));
    w=standard();w.row_skill=12;assert(!lop_damage_native_ordinary(w));
    w=standard();w.context_skill=12;assert(!lop_damage_native_ordinary(w));
    w=standard();w.attacker=&npc;assert(!lop_damage_native_ordinary(w));
    uintptr_t image=UINT64_C(0x100000000);
    assert(lop_damage_native_base_call(image,image+LOP_DAMAGE_PC_BASE_LR,false));
    assert(lop_damage_native_base_call(image,image+LOP_DAMAGE_NPC_BASE_LR,true));
    assert(!lop_damage_native_base_call(image,image+LOP_DAMAGE_PC_BASE_LR,true));
    // Actorless packet matching does not authorize a source by itself.
    // The virtual-entry caller verifies its exact DamageVolume/fall LR
    // and cause before calling the typed wrapper. Base claims once, on
    // matching actor+packet only; script/foreign/nested packets cannot.
    LOPHealthActorlessParams env={.weak_index=-1,.amount=10,.cause=44};
    LOPHealthActorlessParams fall=env;fall.flags=4;
    assert(lop_health_actorless_shape(env)&&lop_health_actorless_shape(fall));
    assert(lop_health_actorless_same(env,env)&&!lop_health_actorless_same(env,fall));
    LOPHealthActorlessParams wrong=env;wrong.cause=45;assert(!lop_health_actorless_same(env,wrong));
    wrong=env;wrong.amount=0;assert(!lop_health_actorless_shape(wrong));
    wrong=env;wrong.attacker=&foreign;assert(!lop_health_actorless_shape(wrong));
    wrong=env;wrong.component=&foreign;assert(!lop_health_actorless_shape(wrong));
    wrong=env;wrong.weak_serial=1;assert(!lop_health_actorless_shape(wrong));
    wrong=env;wrong.flags=8;assert(!lop_health_actorless_shape(wrong));
    wrong=env;wrong.flags=0xf0;assert(lop_health_actorless_same(env,wrong)); // unused padding
    bool claimed=false;
    assert(!lop_health_actorless_claim_base(&claimed,image,image+LOP_DAMAGE_NPC_BASE_LR,&player,&env,&player,&env));
    assert(!lop_health_actorless_claim_base(&claimed,image,image+LOP_DAMAGE_PC_BASE_LR,&player,&env,&npc,&env));
    assert(!lop_health_actorless_claim_base(&claimed,image,image+LOP_DAMAGE_PC_BASE_LR,&player,&env,&player,&fall));
    assert(!claimed&&lop_health_actorless_claim_base(&claimed,image,image+LOP_DAMAGE_PC_BASE_LR,&player,&env,&player,&env));
    assert(claimed&&!lop_health_actorless_claim_base(&claimed,image,image+LOP_DAMAGE_PC_BASE_LR,&player,&env,&player,&env));
    assert(lop_damage_native_final_call(image,image+LOP_DAMAGE_FINAL_LR));
    assert(!lop_damage_native_final_call(image,image+LOP_DAMAGE_NPC_PRE_REGAIN_LR));
    assert(!lop_damage_native_final_call(image,image+LOP_DAMAGE_BASE_RVA));
    LOPNativeReceive original=receive;
    LOPNativeDamageResult result=original(&npc,&player);
    assert(original_calls==1&&result.words[0]==0x123&&result.words[1]==0x456&&
        result.words[2]==0x789&&result.words[3]==0xabc&&result.words[4]==0xdef);
    puts("Lies of P ordinary nonfatal damage context, distinct final settlement and 20-byte original native result passed");
}
