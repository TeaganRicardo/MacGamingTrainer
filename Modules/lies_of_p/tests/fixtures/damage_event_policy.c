#include <assert.h>
#include <stdio.h>
#include "../../native/LiesOfPDamagePolicy.h"

typedef enum { PLAYER, NPC, PROJECTILE, OTHER } Kind;
typedef struct Actor {
    Kind kind; struct Actor *owner;
    bool living, hostile, ordinary, defeat_safe, hp_known, protected_state;
    uint8_t grade;
    int32_t hp, max_hp;
} Actor;
typedef struct {
    bool current, retire_on_original, retire_on_hp, change_on_hp, phase_on_hp;
    unsigned checks, retire_at, original_calls, hp_reads, enemy_calls, change_hp_on_read;
    int32_t original_total;
    void *original_receiver, *original_attacker, *original_victim;
    int32_t *original_out;
} Witness;

static Actor player, npc, projectile, other_npc, unknown;
static Witness witness;

static bool current(void *raw) {
    Witness *w = raw;
    ++w->checks;
    if (w->retire_at && w->checks >= w->retire_at) w->current = false;
    return w->current;
}
static bool is_character(void *raw) { Actor *a = raw; return a->kind == PLAYER || a->kind == NPC; }
static bool is_npc(void *raw) { return ((Actor *)raw)->kind == NPC; }
static bool is_projectile(void *raw) { return ((Actor *)raw)->kind == PROJECTILE; }
static void *projectile_owner(void *raw) { return ((Actor *)raw)->owner; }
static bool is_living(void *raw) { Actor *a = raw; return a->living && a->hp_known && a->hp > 0; }
static bool is_enemy(void *s, void *v) {
    Actor *source=s, *victim=v;
    ++witness.enemy_calls;
    return (source->kind == PLAYER && victim->kind == NPC && victim->hostile) ||
           (source->kind == NPC && source->hostile && victim->kind == PLAYER);
}
static bool ordinary_context(void *attacker, void *source, void *victim) {
    // The adapter's native protection witness is receiver-specific.
    return ((Actor *)attacker)->ordinary && ((Actor *)source)->ordinary &&
           ((Actor *)victim)->ordinary && !((Actor *)victim)->protected_state;
}
static bool defeat_context(void *attacker, void *source, void *victim) {
    return ordinary_context(attacker, source, victim) && ((Actor *)victim)->defeat_safe;
}
static bool read_hp(void *raw, int32_t *hp, int32_t *max_hp) {
    Actor *a=raw;
    ++witness.hp_reads;
    if (witness.retire_on_hp) witness.current=false;
    if (witness.change_on_hp) projectile.owner=&other_npc; // weak old owner still alive
    if (witness.phase_on_hp) a->ordinary=false;
    if (!a->hp_known) return false;
    if (witness.hp_reads == 2 && witness.change_hp_on_read == 1) --a->hp;
    if (witness.hp_reads == 2 && witness.change_hp_on_read == 2) ++a->max_hp;
    *hp=a->hp; *max_hp=a->max_hp;
    return true;
}
static LOPDamagePolicyAPI api = {is_character,is_npc,is_projectile,projectile_owner,is_living,
                                 is_enemy,ordinary_context,defeat_context,read_hp};

static void original(void *self, void *attacker, void *victim, int32_t *out) {
    ++witness.original_calls;
    witness.original_receiver=self;
    witness.original_attacker=attacker;
    witness.original_victim=victim;
    witness.original_out=out;
    if (out) *out=witness.original_total;
    if (witness.retire_on_original) witness.current=false;
}

static LOPDamageOwner reset(bool incoming, bool use_projectile) {
    player=(Actor){.kind=PLAYER,.living=true,.ordinary=true,.hp_known=true,.hp=60,.max_hp=100};
    npc=(Actor){.kind=NPC,.living=true,.hostile=true,.ordinary=true,.defeat_safe=true,
                .hp_known=true,.grade=1,.hp=80,.max_hp=200};
    other_npc=npc;
    unknown=(Actor){.kind=OTHER,.living=true,.hp_known=true,.hp=40,.max_hp=100};
    Actor *source=incoming?&npc:&player;
    projectile=(Actor){.kind=PROJECTILE,.owner=source,.ordinary=true};
    witness=(Witness){.current=true,.original_total=30};
    return (LOPDamageOwner){&player,use_projectile?&projectile:source,source,
                            incoming?&player:&npc,{current,&witness}};
}
static int32_t run(LOPDamageOwner owner, LOPDamageAdmission admission, int32_t value,
                   double attack, double defense, bool kill) {
    int32_t result=12345; // original, not our code, replaces the value
    witness.original_total=value;
    lop_damage_dispatch_total(original,&api,owner,admission,owner.victim,owner.attacker,
                              owner.victim,&result,attack,defense,kill);
    assert(witness.original_calls==1 && witness.original_receiver==owner.victim &&
           witness.original_attacker==owner.attacker && witness.original_victim==owner.victim &&
           witness.original_out==&result);
    return result;
}
#define TOTAL LOP_DAMAGE_ORDINARY_TOTAL
#define DEFEAT LOP_DAMAGE_ORDINARY_DEFEAT_TOTAL

int main(void) {
    LOPDamageOwner owner=reset(false,false);
    assert(run(owner,TOTAL,120,1.5,1,false)==180);
    assert(witness.hp_reads==0 && npc.hp==80); // pure amount; no HP or death write

    owner=reset(false,true);
    assert(run(owner,TOTAL,40,2,1,false)==80);
    owner=reset(true,false);
    assert(run(owner,TOTAL,150,3,2,false)==75); // direction-specific defense
    owner=reset(true,true);
    assert(run(owner,TOTAL,7,1,2,false)==3); // truncating native-positive rounding
    owner=reset(true,false);
    assert(run(owner,TOTAL,1,1,3,false)==1); // defense is not invulnerability
    owner=reset(false,false);
    assert(run(owner,TOTAL,3,0.25,1,false)==1);
    owner=reset(false,false);
    assert(run(owner,TOTAL,7,1.5,1,false)==10);

    owner=reset(false,false);
    assert(run(owner,TOTAL,INT32_MAX,3,1,false)==INT32_MAX); // reject overflow, retain native
    owner=reset(false,false);
    assert(run(owner,TOTAL,30,NAN,1,false)==30);
    owner=reset(true,false);
    assert(run(owner,TOTAL,30,1,INFINITY,false)==30);
    owner=reset(false,false);
    assert(run(owner,TOTAL,30,3.01,1,false)==30);
    owner=reset(true,false);
    assert(run(owner,TOTAL,30,1,0.24,false)==30);
    owner=reset(false,false);
    assert(run(owner,TOTAL,0,3,3,true)==0 && witness.hp_reads==0);
    owner=reset(false,false);
    assert(run(owner,TOTAL,-5,3,3,true)==-5 && witness.hp_reads==0);
    owner=reset(false,false);
    assert(run(owner,TOTAL,30,1,1,false)==30 && witness.checks==0);

    // Preserve unverified contexts and the separate native RegainHP path.
    owner=reset(false,false);
    assert(run(owner,LOP_DAMAGE_UNVERIFIED,30,3,3,true)==30 && witness.checks==0);
    owner=reset(false,false);
    assert(run(owner,LOP_DAMAGE_NPC_REGAIN_BOOKKEEPING,30,3,3,true)==30 && witness.checks==0);
    owner=reset(false,false); npc.ordinary=false;
    assert(run(owner,DEFEAT,30,3,1,true)==30);
    owner=reset(false,false); npc.hostile=false;
    assert(run(owner,DEFEAT,30,3,1,true)==30);
    owner=reset(true,false); npc.living=false;
    assert(run(owner,TOTAL,30,1,3,false)==30);
    // NPC metadata is not a directional or native settlement proof.
    // Verify positive outgoing damage, incoming defense and one-hit for
    // the previously excluded boss grade, plus unfamiliar grade values.
    owner=reset(false,false); npc.grade=0;
    assert(run(owner,TOTAL,30,3,1,false)==90);
    owner=reset(false,false); npc.grade=5;
    assert(run(owner,TOTAL,30,3,1,false)==90);
    owner=reset(true,false); npc.grade=5;
    assert(run(owner,TOTAL,30,1,3,false)==10);
    owner=reset(false,false); npc.grade=5;
    assert(run(owner,DEFEAT,30,1,1,true)==80 && witness.hp_reads==2 && npc.hp==80);
    owner=reset(false,false); player.protected_state=true; npc.grade=5;
    assert(run(owner,DEFEAT,30,2,3,true)==80 && npc.hp==80); // outgoing with local invulnerability
    owner=reset(true,false); npc.protected_state=true; npc.grade=5;
    assert(run(owner,TOTAL,30,2,3,false)==10 && player.hp==60); // incoming despite attacker immunity
    owner=reset(false,false); npc.protected_state=true; npc.grade=5;
    assert(run(owner,DEFEAT,30,2,3,true)==30 && witness.hp_reads==0); // actual victim protected
    owner=reset(false,false); npc.grade=5; npc.defeat_safe=false;
    assert(run(owner,DEFEAT,30,2,1,true)==60 && witness.hp_reads==0);

    owner=reset(false,false); owner.victim=&player;
    assert(run(owner,TOTAL,30,3,3,true)==30); // self hit
    owner=reset(false,false); owner.victim=&unknown;
    assert(run(owner,TOTAL,30,3,3,true)==30);
    owner=reset(false,true); projectile.owner=&other_npc;
    assert(run(owner,TOTAL,30,3,3,true)==30);
    owner=reset(false,true); projectile.owner=NULL;
    assert(run(owner,TOTAL,30,3,3,true)==30);
    owner=reset(false,false); owner.attacker=&unknown;
    assert(run(owner,TOTAL,30,3,3,true)==30);
    owner=reset(false,false); owner.current=(LOPOwnerFence){0};
    assert(run(owner,TOTAL,30,3,3,true)==30);
    owner=reset(false,false); witness.retire_on_original=true;
    assert(run(owner,TOTAL,30,3,3,true)==30);

    // A strong hypothetical proven-ordinary defeat admission raises only a
    // positive amount to actual current HP, never a max-HP or direct kill.
    owner=reset(false,true);
    assert(run(owner,DEFEAT,30,1,1,true)==80 && witness.hp_reads==2 && npc.hp==80);
    owner=reset(false,false);
    assert(run(owner,DEFEAT,100,1,1,true)==100); // don't reduce an already sufficient native hit
    owner=reset(false,false); npc.defeat_safe=false;
    assert(run(owner,DEFEAT,30,1,1,true)==30 && witness.hp_reads==0);
    owner=reset(false,false);
    assert(run(owner,TOTAL,30,1,1,true)==30 && witness.hp_reads==0);
    owner=reset(false,false); npc.grade=2;
    assert(run(owner,DEFEAT,30,2,1,true)==80 && witness.hp_reads==2);
    owner=reset(false,false); npc.hp=201;
    assert(run(owner,DEFEAT,30,1,1,true)==30 && witness.hp_reads==1);
    owner=reset(false,false); npc.hp=0;
    assert(run(owner,DEFEAT,30,1,1,true)==30 && witness.hp_reads==0);
    owner=reset(true,true);
    assert(run(owner,DEFEAT,30,1,1,true)==30 && witness.hp_reads==0); // no player one-hit

    // Replacement during the positive-Hp observation invalidates every
    // transformed amount, even if old weak objects remain alive.
    owner=reset(false,true); witness.change_on_hp=true;
    assert(run(owner,DEFEAT,30,2,1,true)==30 && witness.hp_reads==1 && witness.current);
    owner=reset(false,true); witness.phase_on_hp=true;
    assert(run(owner,DEFEAT,30,2,1,true)==30 && witness.hp_reads==1 && witness.current);
    owner=reset(false,true); witness.retire_on_hp=true;
    assert(run(owner,DEFEAT,30,2,1,true)==30 && witness.hp_reads==1 && !witness.current);

    for (unsigned change=1;change<=2;++change) {
        owner=reset(false,true); witness.change_hp_on_read=change;
        assert(run(owner,DEFEAT,30,2,1,true)==30 && witness.hp_reads==2 && witness.current);
    }

    owner=reset(false,true);
    assert(run(owner,DEFEAT,30,2,1,true)==80);
    unsigned all_checks=witness.checks;
    assert(all_checks>10);
    for(unsigned retire=1;retire<=all_checks;++retire) {
        owner=reset(false,true); witness.retire_at=retire;
        assert(run(owner,DEFEAT,30,2,1,true)==30 && !witness.current);
    }

    // Native original must be retained only once, even absent output.
    owner=reset(false,false);
    lop_damage_dispatch_total(original,&api,owner,TOTAL,owner.victim,owner.attacker,
                              owner.victim,NULL,3,3,true);
    assert(witness.original_calls==1 && witness.original_out==NULL);

    puts("damage event policy fixture passed");
    return 0;
}
