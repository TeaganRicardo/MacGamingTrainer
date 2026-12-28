#ifndef MGT_LOP_CRITICAL_HOOKS_H
#define MGT_LOP_CRITICAL_HOOKS_H
#include <math.h>
#include <stdatomic.h>
#include "LiesOfPHitScript.h"

// LOP_CRITICAL_EFFECT_BIT belongs to the shared outgoing-hit scope. The
// override uses the game's one original draw and one original comparison.
// -1 is deliberately distinct from a user's 0% choice.
enum { LOP_CRITICAL_COMPARE = 0x3fc5a10, LOP_CRITICAL_START = 0x36a39,
       LOP_CRITICAL_END = LOP_CRITICAL_START + 38 };
static atomic_int_least32_t lop_critical_percent = ATOMIC_VAR_INIT(-1);
static inline bool lop_critical_rate_set(int32_t value) {
    if (value < -1 || value > 100) return false;
    atomic_store(&lop_critical_percent, value);
    return true;
}
static inline int32_t lop_critical_rate(void) { return atomic_load(&lop_critical_percent); }

static inline bool lop_critical_shape(const uint8_t *b) {
    // LetBool(local, CallMath(GreaterEqual, localChance, localRoll)),
    // JumpIfNot(0x30bff, local). No other comparator uses this destination.
    return lop_hit_math_shape(b) && b[19]==0 && lop_hit_ptr(b,20) &&
        b[28]==0 && lop_hit_ptr(b,29) && lop_hit_ptr(b,20)!=lop_hit_ptr(b,29) &&
        b[37]==0x16 && b[38]==7 && lop_hit_word(b,39)==0x30bff &&
        b[43]==0 && lop_hit_ptr(b,44)==lop_hit_ptr(b,2);
}
static inline uint8_t lop_critical_result(int32_t rate,float draw,uint8_t native) {
    if (rate<0 || rate>100 || !isfinite(draw) || draw<0 || draw>1 || native>1) return native;
    return rate == 100 || (rate > 0 && draw <= (float)rate / 100.f);
}

#if (defined(__arm64__) || defined(__aarch64__)) && !defined(MGT_LOP_CRITICAL_FIXTURE)
static atomic_bool lop_critical_installed;
__attribute__((used)) static uintptr_t lop_critical_resume;
static inline bool lop_critical_partially_installed(void) { return atomic_load(&lop_critical_installed); }
static inline bool lop_critical_hooks_ready(void) {
    return atomic_load(&lop_critical_installed) && lop_groggy_hit_ready();
}

static bool lop_critical_sample(LOPGroggyScope *s,LOPHitQuery *query,void *frame,float *draw,bool final) {
    int32_t off=0;
    void *attacker=NULL,*victim=NULL;
    if (s->invalidated || !(s->requested & LOP_CRITICAL_EFFECT_BIT) || !lop_hit_current(s) ||
        !lop_item_field(s->context,0x28,&attacker,8) || attacker!=s->attacker ||
        !lop_item_field(s->context,0x30,&victim,8) || victim!=s->victim ||
        !lop_hit_query(query,frame,s->component,LOP_CRITICAL_COMPARE,LOP_CRITICAL_START,
                       LOP_CRITICAL_END,LOP_HIT_SHAPE_MAX,final) ||
        !lop_critical_shape(query->shape)) return false;
    // FFrame.Locals and the exact reflected float field used as RHS.
    void *field=(void *)lop_hit_ptr(query->shape,29);
    return lop_hit_field_offset(query->frame.node,field,"CallFunc_RandomFloatInRange_ReturnValue",
                                0x1dd12c8,4,&off) &&
           lop_item_field(query->frame.locals,(size_t)off,draw,sizeof *draw) &&
           isfinite(*draw) && *draw>=0 && *draw<=1;
}

__attribute__((used,naked,noinline)) static void lop_critical_original(void *self,void *frame,void *result) {
    __asm__ volatile(".long 0xd100c3ff\n.long 0xa9014ff4\n.long 0xa9027bfd\n.long 0x910083fd\n"
        "adrp x16, _lop_critical_resume@PAGE\nldr x16,[x16,_lop_critical_resume@PAGEOFF]\nbr x16\n");
}
__attribute__((used,noinline)) static void lop_critical_entry(void *self,void *frame,void *result) {
    LOPGroggyScope *s=MGT_MAILBOX_ON_GAME_THREAD()?lop_groggy_scope:NULL;
    LOPHitQuery query;
    float before=0,after=0;
    int32_t rate=lop_critical_rate();
    bool candidate=s && result && rate>=0 && !s->critical_used && lop_critical_hooks_ready() &&
        lop_critical_sample(s,&query,frame,&before,false);
    if (candidate) s->critical_used=true;
    lop_critical_original(self,frame,result);
    if (candidate && lop_groggy_scope==s && lop_critical_sample(s,&query,frame,&after,true) &&
        before==after && rate==lop_critical_rate() && !s->invalidated &&
        lop_stat_effect_current(s->local.binding,LOP_CRITICAL_EFFECT_BIT)) {
        uint8_t *answer=result;
        *answer=lop_critical_result(rate,after,*answer);
    }
}

__attribute__((used)) static int lop_install_critical_entries(uintptr_t image,uint64_t deadline) {
    static const uint32_t prefix[]={0xd100c3ff,0xa9014ff4,0xa9027bfd,0x910083fd};
    static const uint32_t compare[]={0x2d4103e1,0x1e212000,0x1a9fb7e8,0x39000268};
    static const uint32_t interpreter[]={0xf9401028,0xf8408509,0xf9001028,0xf9401128,0xf9408d00,0xf9406d23,0xd61f0060};
    if (!MGT_MAILBOX_ON_GAME_THREAD() || image!=resident_image || !lop_groggy_hit_ready() ||
        !lop_item_exact_words(image,0x1e00fc8,interpreter,6) ||
        !lop_item_exact_words(image,0x1e00fe0,interpreter+6,1) ||
        !lop_item_exact_words(image,0x3fc5abc,compare,4)) return INSTALL_FAILURE;
    return lop_item_pinned_install(image,LOP_CRITICAL_COMPARE,prefix,(uintptr_t)lop_critical_entry,
        &lop_critical_resume,&lop_critical_installed,deadline);
}
#endif
#endif
