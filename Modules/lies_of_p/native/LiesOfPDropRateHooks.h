#ifndef MGT_LOP_DROP_RATE_HOOKS_H
#define MGT_LOP_DROP_RATE_HOOKS_H

// Both hooks run after the native [0,100] sample, immediately before its
// comparison. Neither the RNG, the package rows nor the selection draw is
// replaced. A successful sample is passed through unchanged.
enum {
    LOP_DROP_RATE_EFFECT_BIT = 1u << 23,
    LOP_DROP_RATE_PACKAGE = 0x16165c8,
    LOP_DROP_RATE_GROUP = 0x1617f50,
    LOP_DROP_RATE_DEATH_RETURN = 0x1527288,
    LOP_DROP_RATE_ADD_RETURN = 0x1616134,
    LOP_DROP_RATE_MAKE_RETURN = 0x1616690
};
static atomic_bool lop_drop_rate_package_installed, lop_drop_rate_group_installed;
static inline bool lop_drop_rate_partially_installed(void) {
    return atomic_load(&lop_drop_rate_package_installed) || atomic_load(&lop_drop_rate_group_installed);
}
static inline bool lop_drop_rate_hooks_ready(void) {
    return atomic_load(&lop_drop_rate_package_installed) && atomic_load(&lop_drop_rate_group_installed) &&
        resident_image && !process_tainted;
}

// MakeDropItemData saves the caller's x22..x19 immediately below x29.
// AddDropItemData holds its actor, system, owner and reason in those four
// registers. Validate the exact direct calls before treating them as such.
// The group function is also used by deferred grants and simulation.
typedef struct {
    void *actor, *system;
    uintptr_t owner, reason, add_frame, add_return;
} LOPDropRateCall;
_Static_assert(sizeof(LOPDropRateCall)==0x30, "arm64 MakeDropItemData frame");
static inline bool lop_drop_rate_source(uintptr_t image, uintptr_t fp, bool group, LOPDropRateCall *call) {
    if (!image || fp<0x20 || (fp&15) || fp>UINTPTR_MAX-0x200) return false;
    if (group) {
        uintptr_t link[2];
        if (!readSelf(fp,link,sizeof link) || link[0]!=fp+0x170 ||
            link[1]-image!=LOP_DROP_RATE_MAKE_RETURN) return false;
        fp=link[0];
    }
    uintptr_t death_return;
    return readSelf(fp-0x20,call,sizeof *call) && call->add_frame==fp+0x80 &&
        call->add_return-image==LOP_DROP_RATE_ADD_RETURN &&
        readSelf(call->add_frame+8,&death_return,sizeof death_return) &&
        death_return-image==LOP_DROP_RATE_DEATH_RETURN &&
        (uint8_t)call->owner==1 && (uint8_t)call->reason==1 && call->actor && call->system;
}

static inline bool lop_drop_rate_eligible(const LOPDropRateCall *call) {
    const LOPItemHookBindings *b=&lop_item_native_bindings;
    LOPStatHookScope stats;
    LOPEventOwner owner;
    void *actor=call->actor, *drop=call->system;
    uint8_t simulate[2], generate;
    if (!lop_item_base_scope(&stats,&owner) || actor==owner.player ||
        b->drop_system()!=drop || !b->kind(drop,LOP_ITEM_KIND_DROP) ||
        !lop_item_field(drop,0xf8,simulate,sizeof simulate) || simulate[0] || simulate[1] ||
        !b->kind(actor,LOP_ITEM_KIND_NPC) || b->actor_world(actor)!=stats.scope.world ||
        !api.stats.is_dead(actor)) return false;
    const uint64_t actor_id=mgt_unreal_identity(&api.ue,actor);
    const uint64_t drop_id=mgt_unreal_identity(&api.ue,drop);
    void *death=b->death_info(actor);
    // Native bEnableGenerateItem and hostility apply to every enemy grade. There
    // is no requirement for a melee killing blow, respawn or Ergo payout.
    return b->kind(death,LOP_ITEM_KIND_DEATH_INFO) && lop_item_resolve_weak(death,0x28,actor) &&
        lop_item_field(death,0x262,&generate,1) && generate==1 &&
        lop_damage_enemy(owner.player,actor) && lop_item_identity_is(actor,actor_id) &&
        lop_item_identity_is(drop,drop_id) && b->drop_system()==drop &&
        lop_stat_hook_current(&stats) && lop_stat_effect_current(stats.binding,LOP_DROP_RATE_EFFECT_BIT);
}

__attribute__((used,noinline)) static int32_t lop_drop_rate_roll(int32_t roll,int32_t chance,
                                                                 uintptr_t fp,bool group) {
    LOPDropRateCall call;
    // Native comparisons are inclusive. Clamp only an actual miss to the
    // positive threshold. In the group path w19 is also the selection
    // denominator, which must stay at its native sum even when below 100.
    if (chance>0 && roll>chance && roll<=100 &&
        (atomic_load(&lop_stat_effects)&LOP_DROP_RATE_EFFECT_BIT) &&
        MGT_MAILBOX_ON_GAME_THREAD() && lop_drop_rate_hooks_ready() &&
        lop_item_hooks_image==resident_image && lop_drop_rate_source(resident_image,fp,group,&call) &&
        lop_drop_rate_eligible(&call)) return chance;
    return roll;
}

#if defined(__APPLE__) && (defined(__arm64__) || defined(__aarch64__))
__attribute__((used)) static uintptr_t lop_drop_rate_package_resume, lop_drop_rate_group_resume;

// At both sites the preceding BL has killed volatile registers. The only
// live additional value at the package site is w8 (adjusted chance). The
// group total lives in callee-saved w19. Both continuations start with CMP.
__attribute__((used,naked,noinline)) static void lop_drop_rate_package_entry(void) {
    __asm__ volatile(
        "fcvtzs w9,s0\ncmp w9,#100\nmov w10,#100\ncsel w9,w9,w10,lt\n"
        "stp x8,x30,[sp,#-16]!\nmov w0,w9\nmov w1,w8\nmov x2,x29\nmov w3,#0\n"
        "bl _lop_drop_rate_roll\nmov w9,w0\nldp x8,x30,[sp],#16\n"
        "adrp x16,_lop_drop_rate_package_resume@PAGE\n"
        "ldr x16,[x16,_lop_drop_rate_package_resume@PAGEOFF]\nbr x16\n");
}
__attribute__((used,naked,noinline)) static void lop_drop_rate_group_entry(void) {
    __asm__ volatile(
        "fcvtzs w8,s0\ncmp w8,#100\nmov w9,#100\ncsel w8,w8,w9,lt\n"
        "stp x29,x30,[sp,#-16]!\nmov w0,w8\nmov w1,w19\nmov x2,x29\nmov w3,#1\n"
        "bl _lop_drop_rate_roll\nmov w8,w0\nldp x29,x30,[sp],#16\n"
        "adrp x16,_lop_drop_rate_group_resume@PAGE\n"
        "ldr x16,[x16,_lop_drop_rate_group_resume@PAGEOFF]\nbr x16\n");
}

__attribute__((used)) static int lop_install_drop_rate_entries(uintptr_t image,uint64_t deadline) {
    if (!MGT_MAILBOX_ON_GAME_THREAD() || !lop_item_bind_native(image)) return INSTALL_FAILURE;
    static const uint32_t package[]={0x1e380009,0x7101913f,0x52800c8a,0x1a8ab129};
    static const uint32_t group[]={0x1e380008,0x7101911f,0x52800c89,0x1a89b108};
    static const struct { uintptr_t rva; size_t count; uint32_t words[6]; } pins[]={
        // DeadCharacter -> AddDropItemData -> MakeDropItemData -> CheckPackageConfigure
        {0x1527270,6,{0x340000c8,0x9407614b,0xaa1303e1,0x52800022,0x52800023,0x9403bad2}},
        {0x1615ddc,5,{0xa90557f6,0xa9064ff4,0xa9077bfd,0x9101c3fd,0xaa0003f5}},
        {0x1615e00,3,{0xaa0303f3,0xaa0203f4,0xaa0103f6}},
        {0x1616120,5,{0xaa1503e0,0xaa1803e1,0xaa1403e2,0xaa1303e3,0x94000002}},
        {0x1616150,4,{0xa91457f6,0xa9154ff4,0xa9167bfd,0x910583fd}},
        {0x1616680,4,{0x91011001,0x910163e2,0xaa1303e0,0x94000587}},
        {0x1617cc0,3,{0xa9107bfd,0x910403fd,0xa90103e2}},
        // Positive package gate, two chance draws and their continuations,
        // group weight accumulation and the separate untouched choice draw.
        {0x1616544,3,{0xb9403c15,0x710006bf,0x54fffb2b}},
        {0x1616584,1,{0x94cd0d35}},
        {0x16165d8,2,{0x6b08013f,0x54fff6ac}},
        {0x1617ee0,2,{0xb9406408,0x0b130113}},
        {0x1617f2c,1,{0x94cd06cb}},
        {0x1617f60,2,{0x6b08027f,0x54fff78b}},
        {0x1617f7c,1,{0x94cd06b7}}
    };
    for (size_t i=0;i<sizeof pins/sizeof *pins;i++)
        if (!lop_item_exact_words(image,pins[i].rva,pins[i].words,pins[i].count))
            return INSTALL_RESTART_REQUIRED;
    if ((!atomic_load(&lop_drop_rate_package_installed) && !lop_item_exact_words(image,LOP_DROP_RATE_PACKAGE,package,4)) ||
        (!atomic_load(&lop_drop_rate_group_installed) && !lop_item_exact_words(image,LOP_DROP_RATE_GROUP,group,4)))
        return INSTALL_RESTART_REQUIRED;
    int rc=lop_item_pinned_install(image,LOP_DROP_RATE_PACKAGE,package,(uintptr_t)lop_drop_rate_package_entry,
        &lop_drop_rate_package_resume,&lop_drop_rate_package_installed,deadline);
    if (rc) return rc;
    return lop_item_pinned_install(image,LOP_DROP_RATE_GROUP,group,(uintptr_t)lop_drop_rate_group_entry,
        &lop_drop_rate_group_resume,&lop_drop_rate_group_installed,deadline);
}
#endif
#endif
