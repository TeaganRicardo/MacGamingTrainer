#ifndef MGT_LOP_FLIGHT_HOOKS_H
#define MGT_LOP_FLIGHT_HOOKS_H
#include "Unreal/UnrealFlight.h"

// Replace only a local walking/falling physics step. We never persist an
// engine movement mode, collision switch, gravity scale or raw object pointer.
// The next disabled/retired step runs the game's original physics directly.
enum {
    LOP_FLIGHT_EFFECT_BIT = 1u << 25,
    LOP_FLIGHT_WALK = 0x12b3820, LOP_FLIGHT_FALL = 0x12b205c,
    LOP_FLIGHT_PC_CLASS = 0x19556a0, LOP_FLIGHT_VIEW = 0x1596614,
    LOP_FLIGHT_IGNORED = 0x3b9204c, LOP_FLIGHT_PRESSED = 0x3c067c0,
    LOP_FLIGHT_UP = 0x66bd628, LOP_FLIGHT_DOWN = 0x66bd658,
    LOP_FLIGHT_STOP = 0x14e45cc, LOP_FLIGHT_OFFSET = 0x35fcc78
};
static atomic_bool lop_flight_walk_installed, lop_flight_fall_installed;
static inline bool lop_flight_partially_installed(void) {
    return atomic_load(&lop_flight_walk_installed) || atomic_load(&lop_flight_fall_installed);
}
static inline bool lop_flight_hooks_ready(void) {
    return atomic_load(&lop_flight_walk_installed) && atomic_load(&lop_flight_fall_installed) &&
           resident_image && resident_image == lop_movement_image && !process_tainted;
}

typedef struct {
    void *(*controller_class)(void);
    bool (*input_ignored)(void *);
    void (*view)(void *, MGTUnrealVector *, MGTUnrealRotator *);
    bool (*pressed)(void *, const void *);
    void (*stop)(void *);
    void (*offset)(void *, MGTUnrealVector, bool, void *, uint8_t);
} LOPFlightAPI;
static LOPFlightAPI lop_flight_api;

typedef struct {
    void *pawn, *component, *controller, *root;
    uint64_t controller_id, root_id;
} LOPFlightOwner;

static bool lop_flight_owner(LOPFlightOwner *owner_info, void *pawn, void *component) {
    void *controller = NULL, *owner = NULL, *kind = NULL;
    uintptr_t table;
    if (!lop_movement_field(pawn, 0x218, &controller, sizeof controller) ||
        !lop_movement_field(controller, 0x210, &owner, sizeof owner) || owner != pawn ||
        !lop_movement_field(controller, 0, &table, sizeof table) || !table ||
        !lop_movement_field(controller, 0x10, &kind, sizeof kind) ||
        !lop_movement_field(kind, 0, &table, sizeof table) || !table) return false;
    uint64_t controller_id = mgt_unreal_identity(&api.ue, controller);
    if (!controller_id || api.ue.get_class(controller) != kind) return false;
    void *expected = lop_flight_api.controller_class(), *root = NULL, *updated = NULL;
    if (!expected || (kind != expected && !api.ue.is_child(kind, expected)) ||
        !lop_movement_field(pawn, 0xf0, &root, sizeof root) || !root ||
        !lop_movement_field(component, 0xa8, &updated, sizeof updated) || updated != root) return false;
    *owner_info = (LOPFlightOwner){pawn, component, controller, root, controller_id, mgt_unreal_identity(&api.ue, root)};
    return owner_info->root_id != 0;
}

// The movement component and pawn can outlive their controller or root.
// A synchronous camera query or movement callback may replace either.
static bool lop_flight_controller_current(const LOPFlightOwner *owner) {
    void *controller = NULL, *pawn = NULL;
    return lop_movement_field(owner->pawn, 0x218, &controller, sizeof controller) &&
        controller == owner->controller &&
        lop_movement_field(controller, 0x210, &pawn, sizeof pawn) && pawn == owner->pawn &&
        mgt_unreal_identity(&api.ue, controller) == owner->controller_id;
}

static bool lop_flight_current(const LOPFlightOwner *owner, LOPMovementScope *scope) {
    void *root = NULL, *updated = NULL;
    return lop_movement_scope_current(scope) && !lop_movement_native_override(scope) &&
        lop_flight_controller_current(owner) &&
        lop_movement_field(owner->pawn, 0xf0, &root, sizeof root) && root == owner->root &&
        lop_movement_field(owner->component, 0xa8, &updated, sizeof updated) && updated == root &&
        mgt_unreal_identity(&api.ue, root) == owner->root_id &&
        lop_stat_effect_current(scope->stats.binding, LOP_FLIGHT_EFFECT_BIT);
}

static inline bool lop_flight_step(void *component, float seconds, int iteration) {
    if (!(atomic_load(&lop_stat_effects) & LOP_FLIGHT_EFFECT_BIT) ||
        !MGT_MAILBOX_ON_GAME_THREAD() || !lop_flight_hooks_ready() || !component ||
        !isfinite(seconds) || seconds <= 0 || iteration < 0) return false;
    // Reject NPCs before the complete movement/stat lease proof.
    void *pawn = NULL;
    LOPFlightOwner owner;
    if (!lop_movement_field(component, 0x148, &pawn, sizeof pawn) || !pawn ||
        pawn != mgt_unreal_player(&api.ue, mgt_unreal_world(&api.ue), api.stats.player_class)) return false;
    LOPMovementScope scope;
    if (!lop_movement_scope(&lop_native_movement, component, false, &scope) ||
        pawn != scope.stats.scope.player || !lop_flight_owner(&owner, pawn, component) ||
        lop_movement_native_override(&scope)) return false;
    const uintptr_t image = resident_image;
    if (lop_flight_api.input_ignored(pawn) || !lop_flight_controller_current(&owner)) return false;

    // ULCharacterMovementComponent::ConsumeInputVector caches this frame's
    // game-mapped input at +bbc (keyboard and gamepad). The arrow keys can
    // raise/lower the character in place without binding a global shortcut.
    MGTUnrealVector input, eye, move;
    MGTUnrealRotator view = {0};
    if (!lop_movement_field(component, 0xbbc, &input, sizeof input)) return false;
    lop_flight_api.view(owner.controller, &eye, &view);
    if (!lop_flight_controller_current(&owner)) return false;
    // FKey is passed indirectly in x1. The native IsInputKeyDown makes and
    // releases its own copy. The engine's immutable EKeys stay engine-owned.
    int vertical = (int)lop_flight_api.pressed(owner.controller, (const void *)(image + LOP_FLIGHT_UP)) -
                   (int)lop_flight_api.pressed(owner.controller, (const void *)(image + LOP_FLIGHT_DOWN));
    if (!mgt_unreal_flight_delta(input, view, vertical, 600.f * lop_movement_factor(), seconds, &move) ||
        !lop_flight_current(&owner, &scope)) return false;
    lop_flight_api.stop(component);
    // Never execute another physics step after StopMovementImmediately, even
    // if a synchronous engine delegate invalidates the current pawn.
    if ((move.x || move.y || move.z) && lop_flight_current(&owner, &scope))
        lop_flight_api.offset(pawn, move, true, NULL, 0); // swept root motion, no teleport
    return true;
}

#if (defined(__arm64__) || defined(__aarch64__)) && !defined(MGT_LOP_FLIGHT_FIXTURE)
__attribute__((used)) static uintptr_t lop_flight_walk_resume, lop_flight_fall_resume;
#define LOP_FLIGHT_PHYSICS(name) \
__attribute__((used,naked,noinline)) static void lop_flight_##name##_original(void *self, float dt, int iteration) { \
    __asm__ volatile(".long 0x6db63bef\n.long 0x6d0133ed\n.long 0x6d022beb\n.long 0x6d0323e9\n" \
        "adrp x16, _lop_flight_" #name "_resume@PAGE\nldr x16, [x16, _lop_flight_" #name "_resume@PAGEOFF]\nbr x16\n"); \
} \
__attribute__((used,noinline)) static void lop_flight_##name##_entry(void *self, float dt, int iteration) { \
    if (!lop_flight_step(self, dt, iteration)) lop_flight_##name##_original(self, dt, iteration); \
}
LOP_FLIGHT_PHYSICS(walk)
LOP_FLIGHT_PHYSICS(fall)
#undef LOP_FLIGHT_PHYSICS

__attribute__((used)) static int lop_install_flight_entries(uintptr_t image, uint64_t deadline) {
    if (!MGT_MAILBOX_ON_GAME_THREAD() || image != resident_image ||
        !lop_movement_bind_native(image) || image > UINTPTR_MAX - LOP_FLIGHT_DOWN - 24) return INSTALL_FAILURE;
    static const LOPMovementWord pins[] = {
        {0x12b385c,0xf9405415},{0x12b2098,0xf9405414},
        {0x12afb38,0xbd0bbe60},{0x12afb3c,0xbd0bc261},{0x12afb40,0xbd0bc662},
        {LOP_FLIGHT_PC_CLASS,0xd10183ff},{0x159a3d8,0xf9410813},{LOP_FLIGHT_IGNORED,0xf9410c00},
        {LOP_FLIGHT_VIEW,0xd10103ff},{0x159663c,0xf9410aa8},
        {LOP_FLIGHT_PRESSED,0xd10103ff},{0x3c067d0,0xf9418400},{0x3c067fc,0x94091d04},
        {LOP_FLIGHT_STOP,0xf0028c48},{0x14e45d8,0xf80c4009},{0x14e45e0,0xb900cc08},
        {LOP_FLIGHT_OFFSET,0xf9407800},{0x35fcc80,0x14079619}
    };
    static const uint32_t original[] = {0x6db63bef,0x6d0133ed,0x6d022beb,0x6d0323e9};
    if (!lop_movement_verify_words(image,pins,sizeof pins / sizeof *pins) ||
        (!atomic_load(&lop_flight_walk_installed) && !lop_item_exact_words(image,LOP_FLIGHT_WALK,original,4)) ||
        (!atomic_load(&lop_flight_fall_installed) && !lop_item_exact_words(image,LOP_FLIGHT_FALL,original,4)))
        return INSTALL_FAILURE;
    if (!lop_flight_partially_installed()) {
        lop_flight_api = (LOPFlightAPI) {
            .controller_class = (__typeof__(lop_flight_api.controller_class))(image + LOP_FLIGHT_PC_CLASS),
            .input_ignored = (__typeof__(lop_flight_api.input_ignored))(image + LOP_FLIGHT_IGNORED),
            .view = (__typeof__(lop_flight_api.view))(image + LOP_FLIGHT_VIEW),
            .pressed = (__typeof__(lop_flight_api.pressed))(image + LOP_FLIGHT_PRESSED),
            .stop = (__typeof__(lop_flight_api.stop))(image + LOP_FLIGHT_STOP),
            .offset = (__typeof__(lop_flight_api.offset))(image + LOP_FLIGHT_OFFSET)
        };
    }
    int result = lop_movement_install_entry(image, LOP_FLIGHT_WALK, original, (uintptr_t)lop_flight_walk_entry,
        &lop_flight_walk_resume, &lop_flight_walk_installed, deadline);
    if (result) return result;
    return lop_movement_install_entry(image, LOP_FLIGHT_FALL, original, (uintptr_t)lop_flight_fall_entry,
        &lop_flight_fall_resume, &lop_flight_fall_installed, deadline);
}
#endif
#endif
