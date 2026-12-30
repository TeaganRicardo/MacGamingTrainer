#include <assert.h>
#include <stdbool.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

// Owned frames and objects. No game code is loaded or executed. On Apple
// arm64 the actual entry wrappers return through fixture continuations.
#define IMAGE UINT64_C(0x100000000)
static uintptr_t resident_image=IMAGE, lop_item_hooks_image=IMAGE;
static bool on_thread=true, process_tainted, live=true, hostile=true, dead=true;
static bool same_world=true, body_matches=true, replace_actor, revoke, disable;
static uint64_t actor_id=2;
static unsigned char actor, player, world, drop[0x100], death[0x270];
static _Alignas(16) unsigned char frames[0x200];
static atomic_uint_fast32_t lop_stat_effects;
#define MGT_MAILBOX_ON_GAME_THREAD() (on_thread)
typedef struct {void *world;} LocalScope;
typedef struct {LocalScope scope; uint64_t binding;} LOPStatHookScope;
typedef struct {void *player;} LOPEventOwner;
enum {LOP_ITEM_KIND_NPC, LOP_ITEM_KIND_DROP, LOP_ITEM_KIND_DEATH_INFO};
typedef struct {
    bool (*kind)(void *,int);
    void *(*drop_system)(void), *(*actor_world)(const void *), *(*death_info)(void *);
} LOPItemHookBindings;
static bool kind(void *obj,int type) {
    return (obj==&actor && type==LOP_ITEM_KIND_NPC) || (obj==drop && type==LOP_ITEM_KIND_DROP) ||
        (obj==death && type==LOP_ITEM_KIND_DEATH_INFO);
}
static void *system_drop(void) {return drop;}
static void *actor_world(const void *p) {assert(p==&actor);return same_world?&world:NULL;}
static void *death_info(void *p) {assert(p==&actor);return death;}
static bool is_dead(void *p) {assert(p==&actor);return dead;}
static LOPItemHookBindings lop_item_native_bindings={kind,system_drop,actor_world,death_info};
static struct {int ue; struct {bool (*is_dead)(void *);} stats;} api={0,{is_dead}};
static bool lop_stat_hook_current(LOPStatHookScope *s) {return live && on_thread && s->binding==7;}
static bool lop_stat_effect_current(uint64_t binding,uint32_t bit) {
    return live && on_thread && binding==7 && (atomic_load(&lop_stat_effects)&bit);
}
static bool lop_item_base_scope(LOPStatHookScope *s,LOPEventOwner *owner) {
    assert(on_thread);
    *s=(LOPStatHookScope){{&world},7}; owner->player=&player;
    return live;
}
static uint64_t mgt_unreal_identity(int *unused,void *p) {
    (void)unused;
    return p==&actor?actor_id:p==drop?3:0;
}
static bool lop_item_identity_is(void *p,uint64_t id) {return id && mgt_unreal_identity(&api.ue,p)==id;}
static bool lop_read_field(const void *obj,size_t offset,void *out,size_t size) {
    size_t limit=obj==drop?sizeof drop:obj==death?sizeof death:0;
    if (!limit || offset>=limit || size>limit-offset) return false;
    memcpy(out,(const unsigned char *)obj+offset,size);
    return true;
}
static bool lop_item_resolve_weak(void *obj,size_t offset,void *p) {
    return obj==death && offset==0x28 && p==&actor && body_matches;
}
static bool lop_damage_enemy(void *a,void *b) {
    assert(a==&player && b==&actor);
    if (replace_actor) ++actor_id;
    if (revoke) live=false;
    if (disable) atomic_store(&lop_stat_effects,0);
    return hostile;
}
static bool readSelf(uintptr_t address,void *out,size_t length) {
    uintptr_t start=(uintptr_t)frames;
    if (address<start || address-start>sizeof frames || length>sizeof frames-(address-start)) return false;
    memcpy(out,(const void *)address,length);
    return true;
}

#if defined(__APPLE__) && (defined(__arm64__) || defined(__aarch64__))
#define NATIVE_ARM_FIXTURE 1
enum {INSTALL_FAILURE=1,INSTALL_RESTART_REQUIRED=2};
static uintptr_t mismatch;
static unsigned installs;
static FILE *binary;
static bool lop_item_bind_native(uintptr_t image) {return image==IMAGE;}
static bool lop_exact_words(uintptr_t image,uintptr_t rva,const uint32_t *words,size_t count) {
    assert(image==IMAGE && count>0 && count<=6);
    if (rva==mismatch) return false;
    if (binary) {
        uint32_t actual[6];
        assert(fseek(binary,(long)rva,SEEK_SET)==0 && fread(actual,sizeof *actual,count,binary)==count);
        assert(!memcmp(actual,words,count*sizeof *actual));
    }
    return true;
}
static int lop_pinned_install(uintptr_t image,uintptr_t rva,const uint32_t *words,uintptr_t wrapper,
                                   uintptr_t *resume,atomic_bool *installed,uint64_t deadline) {
    assert(image==IMAGE && deadline && resume);
    assert(lop_exact_words(image,rva,words,4));
    assert(!memcmp((const void *)wrapper,words,16));  // exact 4 displaced operations
    ++installs;
    atomic_store(installed,true);
    return 0;
}
#include "../../native/Unreal/HookDescriptors.h"
#endif

#include "../../native/LiesOfPDropRateHooks.h"

#ifdef NATIVE_ARM_FIXTURE
// Pack the restored threshold/weight and the resulting roll into one
// return value. The same 16-byte trampolines are used by the resident.
__attribute__((naked,noinline)) static uint64_t package(int32_t chance,uintptr_t fp,float sample) {
    __asm__ volatile("stp x29,x30,[sp,#-16]!\nmov x29,x1\nmov w8,w0\nb _lop_drop_rate_package_entry\n");
}
__attribute__((naked,noinline)) static void package_return(void) {
    __asm__ volatile("mov w0,w9\nbfi x0,x8,#32,#32\nldp x29,x30,[sp],#16\nret\n");
}
__attribute__((naked,noinline)) static uint64_t group(int32_t chance,uintptr_t fp,float sample) {
    __asm__ volatile("stp x29,x30,[sp,#-32]!\nstr x19,[sp,#16]\nmov x29,x1\nmov w19,w0\nb _lop_drop_rate_group_entry\n");
}
__attribute__((naked,noinline)) static void group_return(void) {
    __asm__ volatile("mov w0,w8\nbfi x0,x19,#32,#32\nldr x19,[sp,#16]\nldp x29,x30,[sp],#32\nret\n");
}
static void test_entries(int argc,char **argv,uintptr_t fp) {
    if (argc==2) {binary=fopen(argv[1],"rb");assert(binary);}
    assert(!lop_drop_rate_partially_installed());
    mismatch=LOP_DROP_RATE_GROUP;
    assert(lop_install_drop_rate_entries(IMAGE,1)==INSTALL_RESTART_REQUIRED && !installs);
    mismatch=0x1617f7c; // weighted choice call site differs
    assert(lop_install_drop_rate_entries(IMAGE,1)==INSTALL_RESTART_REQUIRED && !installs);
    mismatch=0;
    assert(!lop_install_drop_rate_entries(IMAGE,1) && installs==2 && lop_drop_rate_hooks_ready());
    if (binary) {
        // Additional untouched nested-set draws, quantity/stack operations.
        assert(lop_exact_words(IMAGE,0x161806c,(const uint32_t[]){0x94000787},1));
        assert(lop_exact_words(IMAGE,0x161a1f8,(const uint32_t[]){0x94ccfe18},1));
        assert(lop_exact_words(IMAGE,0x161a33c,(const uint32_t[]){0x94ccfdc7},1));
        assert(lop_exact_words(IMAGE,0x161a3fc,(const uint32_t[]){0xb9406be8,0x1b197d08,0xb9006be8},3));
        fclose(binary); binary=NULL;
        puts("lies_of_p_drop_rate_image_words_ok");
    }
    lop_drop_rate_package_resume=(uintptr_t)package_return;
    lop_drop_rate_group_resume=(uintptr_t)group_return;
    for (unsigned enabled=0;enabled<=1;enabled++) {
        atomic_store(&lop_stat_effects,enabled?LOP_DROP_RATE_EFFECT_BIT:0);
        for (unsigned chance=0;chance<=100;chance++) for (unsigned roll=0;roll<=101;roll++) {
            float sample=roll+0.25f;
            unsigned clamped=roll>100?100:roll;
            unsigned expected=enabled && chance && clamped>chance?chance:clamped;
            uint64_t pair=((uint64_t)chance<<32)|expected;
            assert(package(chance,fp+0x170,sample)==pair);
            assert(group(chance,fp,sample)==pair);
        }
    }
}
#endif

static void set_word(size_t offset,uintptr_t value) {memcpy(frames+offset,&value,sizeof value);}
static void prepare(void) {
    uintptr_t fp=(uintptr_t)frames;
    set_word(0,fp+0x170); set_word(8,IMAGE+0x1616690);
    set_word(0x150,(uintptr_t)&actor); set_word(0x158,(uintptr_t)drop);
    set_word(0x160,1); set_word(0x168,1);
    set_word(0x170,fp+0x1f0); set_word(0x178,IMAGE+0x1616134); set_word(0x1f8,IMAGE+0x1527288);
    death[0x262]=1;
    atomic_store(&lop_stat_effects,LOP_DROP_RATE_EFFECT_BIT);
}
static void expect_miss(void) {
    uintptr_t fp=(uintptr_t)frames;
    assert(lop_drop_rate_roll(100,7,fp+0x170,false)==100);
    assert(lop_drop_rate_roll(100,19,fp,true)==100);
}
int main(int argc,char **argv) {
    const uintptr_t fp=(uintptr_t)frames;
    prepare();
#ifdef NATIVE_ARM_FIXTURE
    test_entries(argc,argv,fp);
#else
    (void)argv; assert(argc==1);
    atomic_store(&lop_drop_rate_package_installed,true);
    assert(lop_drop_rate_partially_installed());
    atomic_store(&lop_drop_rate_group_installed,true);
#endif
    assert(lop_drop_rate_roll(100,7,fp+0x170,false)==7);
    assert(lop_drop_rate_roll(100,19,fp,true)==19);
    assert(lop_drop_rate_roll(8,19,fp,true)==8);
    assert(lop_drop_rate_roll(100,0,fp,true)==100);
    assert(lop_drop_rate_roll(100,-1,fp+0x170,false)==100);
    assert(lop_drop_rate_roll(101,1,fp,true)==101);
    assert(lop_drop_rate_roll(100,10,UINTPTR_MAX-15,true)==100);
    assert(lop_drop_rate_roll(100,10,fp+4,true)==100);
    const uintptr_t other[]={0x1618384,0x161ed58}; // deferred grant and simulator
    for (size_t i=0;i<sizeof other/sizeof *other;i++) {
        set_word(8,IMAGE+other[i]); assert(lop_drop_rate_roll(100,1,fp,true)==100);
    }
    prepare();
    const size_t offsets[]={0x150,0x158,0x160,0x168,0x170,0x178,0x1f8};
    for (size_t i=0;i<sizeof offsets/sizeof *offsets;i++) {
        set_word(offsets[i],0);expect_miss();prepare();
    }
    atomic_store(&lop_drop_rate_group_installed,false);expect_miss();
    atomic_store(&lop_drop_rate_group_installed,true);
    atomic_store(&lop_stat_effects,0);expect_miss();prepare();
    process_tainted=true;expect_miss();process_tainted=false;
    on_thread=false;expect_miss();on_thread=true;
    drop[0xf8]=1;expect_miss();drop[0xf8]=0;
    drop[0xf9]=1;expect_miss();drop[0xf9]=0;
    death[0x262]=0;expect_miss();death[0x262]=1;
    hostile=false;expect_miss();hostile=true;
    dead=false;expect_miss();dead=true;
    same_world=false;expect_miss();same_world=true;
    body_matches=false;expect_miss();body_matches=true;
    replace_actor=true;expect_miss();replace_actor=false;
    revoke=true;expect_miss();revoke=false;live=true;
    disable=true;expect_miss();disable=false;prepare();
    assert(lop_drop_rate_roll(100,1,fp,true)==1);
    puts("lies_of_p_drop_rate_hooks_ok");
    return 0;
}
