#include <assert.h>
#include <math.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include "../../native/Unreal/UnrealFlight.h"

// Execute the production step with deterministic native inputs. No game files
// or memory patches. The separate movement fixture covers component ownership.
#define MGT_LOP_FLIGHT_FIXTURE 1
static uint8_t player[0x300], movement[0xc00], controller[0x240], other[0x300];
static uintptr_t type = 42, root = 17, resident_image = 0x100000000, lop_movement_image = 0x100000000;
static bool thread_ok=true, live=true, ignored, scripted, process_tainted, lose_after_stop;
static uint64_t controller_generation=7, root_generation=11;
static bool swap_in_view, swap_root_after_stop, swap_controller_after_stop;
static atomic_uint lop_stat_effects;
static int lop_native_movement;
static int vertical, stops, offsets;
static float speed = 1.f;
static MGTUnrealVector last;
static MGTUnrealRotator camera;
#define MGT_MAILBOX_ON_GAME_THREAD() (thread_ok)

static void *controller_class(void) {return &type;}
static void *get_class(void *object) {return object == controller ? &type : NULL;}
static bool is_child(void *actual,void *expected) {return actual == expected;}
static struct {
    struct {void *(*get_class)(void *);bool (*is_child)(void *,void *);} ue;
    struct {int player_class;} stats;
} api = {{get_class,is_child},{4}};
static bool lop_movement_field(const void *obj,size_t offset,void *out,size_t size) {
    if (!obj) return false;
    memcpy(out,(const uint8_t *)obj+offset,size);
    return true;
}
static void link_at(uint8_t *obj,size_t offset,void *p){memcpy(obj+offset,&p,sizeof p);}
static void *mgt_unreal_world(void *ue) {return ue;}
static void *mgt_unreal_player(void *ue,void *world,int cls){return ue==world && cls==4 ? player:NULL;}
static uint64_t mgt_unreal_identity(void *ue,void *obj){
    assert(ue);
    return obj==&root ? root_generation : obj==controller ? controller_generation : 0;
}
typedef struct {struct {struct {void *player;} scope;int binding;} stats;} LOPMovementScope;
static bool lop_movement_scope(void *b,void *component,bool guard,LOPMovementScope *s) {
    s->stats.scope.player=player;s->stats.binding=12;
    return b && component==movement && !guard && live;
}
static bool lop_movement_native_override(const LOPMovementScope *s){return !s || scripted;}
static bool lop_movement_scope_current(const LOPMovementScope *s){return s && live;}
static bool lop_stat_effect_current(int binding,uint32_t bit){return live && binding==12 && (atomic_load(&lop_stat_effects)&bit);}
static float lop_movement_factor(void){return speed;}
#include "../../native/LiesOfPFlightHooks.h"

static bool input_ignored(void *p){assert(p==player);return ignored;}
static void view(void *p,MGTUnrealVector *eye,MGTUnrealRotator *v){
    assert(p==controller && eye);
    *v=camera;
    if(swap_in_view) ++controller_generation;
}
static bool pressed(void *p,const void *key) {
    assert(p==controller);
    return vertical && (uintptr_t)key-resident_image==(vertical>0?LOP_FLIGHT_UP:LOP_FLIGHT_DOWN);
}
static void stop(void *p){
    assert(p==movement);
    ++stops;
    if(lose_after_stop) live=false;
    if(swap_root_after_stop) ++root_generation;
    if(swap_controller_after_stop) ++controller_generation;
}
static void offset(void *p,MGTUnrealVector delta,bool sweep,void *hit,uint8_t teleport) {
    assert(p==player && sweep && !hit && !teleport);last=delta;offsets++;
}
static bool close_enough(float value,float expected){return fabsf(value-expected)<0.001f;}
int main(void) {
    link_at(player,0x218,controller);link_at(controller,0x210,player);
    link_at(controller,0,&type);link_at(controller,0x10,&type);
    link_at(movement,0x148,player);link_at(player,0xf0,&root);link_at(movement,0xa8,&root);
    lop_flight_api=(LOPFlightAPI){controller_class,input_ignored,view,pressed,stop,offset};
    assert(!lop_flight_partially_installed());
    atomic_store(&lop_flight_walk_installed,true);
    atomic_store(&lop_stat_effects,LOP_FLIGHT_EFFECT_BIT);
#define STEP() lop_flight_step(movement,1.f/60,1)
    assert(!STEP());
    atomic_store(&lop_flight_fall_installed,true);
    assert(STEP() && stops==1 && !offsets); // hover without stick drift
    vertical=1;assert(STEP() && close_enough(last.z,10));
    vertical=-1;assert(STEP() && close_enough(last.z,-10));
    vertical=0;
    MGTUnrealVector input={1,0,0};
    memcpy(movement+0xbbc,&input,sizeof input);
    camera.pitch=350;assert(STEP() && close_enough(last.x,10) && last.z==0);
    camera.pitch=90;assert(STEP() && close_enough(last.z,10) && close_enough(last.x,0));
    camera.pitch=270;assert(STEP() && close_enough(last.z,-10));
    camera.yaw=90;speed=2;assert(STEP() && close_enough(last.x,20) && close_enough(last.z,0));
    vertical=1;assert(STEP() && close_enough(hypotf(last.x,last.z),20));
    int before=stops, moves=offsets;
    atomic_store(&lop_stat_effects,0);assert(!STEP());atomic_store(&lop_stat_effects,LOP_FLIGHT_EFFECT_BIT);
    ignored=true;assert(!STEP());ignored=false;scripted=true;assert(!STEP());scripted=false;
    thread_ok=false;assert(!STEP());thread_ok=true;live=false;assert(!STEP());live=true;
    process_tainted=true;assert(!STEP());process_tainted=false;
    link_at(movement,0x148,other);assert(!STEP());link_at(movement,0x148,player);
    link_at(controller,0x210,other);assert(!STEP());link_at(controller,0x210,player);
    link_at(movement,0xa8,other);assert(!STEP());link_at(movement,0xa8,&root);
    assert(!lop_flight_step(movement,NAN,1) && !lop_flight_step(movement,0,1));
    assert(stops==before && offsets==moves);
    // A controller or collision root can be replaced at the same address
    // while the pawn and movement component themselves are still valid.
    swap_in_view=true;
    assert(!STEP() && stops==before && offsets==moves);
    swap_in_view=false;
    swap_root_after_stop=true;
    assert(STEP() && stops==before+1 && offsets==moves);
    swap_root_after_stop=false;
    swap_controller_after_stop=true;
    assert(STEP() && stops==before+2 && offsets==moves);
    swap_controller_after_stop=false;
    assert(STEP() && stops==before+3 && offsets==moves+1);
    lose_after_stop=true;assert(STEP() && stops==before+4 && offsets==moves+1 && !STEP());
    MGTUnrealVector delta;
    for(int pitch=-89;pitch<=89;pitch++) for(int yaw=0;yaw<360;yaw+=3) {
        assert(mgt_unreal_flight_delta((MGTUnrealVector){1,1,0},(MGTUnrealRotator){pitch,yaw,0},0,600,1,&delta));
        assert(close_enough(hypotf(hypotf(delta.x,delta.y),delta.z),30)); // clamp after stall
    }
    assert(!mgt_unreal_flight_delta((MGTUnrealVector){NAN,0,0},camera,0,600,.01f,&delta));
    puts("lies_of_p_flight_physics_input_ownership_release_ok");
}
