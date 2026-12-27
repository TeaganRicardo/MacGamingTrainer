// ARM64 gameplay rules for Steam 27054572. DaveDirect verifies the installed
// files. Independently check the loaded GameAssembly (not the launcher) and
// the exact calculations before offering each switch. Never edit game files.
//
// FishAISystem and CarvingLootBody keep the primary bonus in w19. Both
// LootBox.Add variants and the popup use that same copy. Use the game's
// perfect net bonus for the primary drop only. In particular the caller's
// original bonus still goes to AddDropPlusItem_Impl and RollPlusItem.
// The drone records its card and queues a separate dummy popup AFTER rolling
// the extra item. Capture its perfect bonus there, even if disabled before
// the animation plays. No rewriting loot slots or shared grade constants.
//
// Both cooking paths pass Place in w1 to UpdateWasabiCount. The debit is
// -Place (Main 0, Branch 1), leaving all grinding, explicit edits, tutorial
// checks and normal UI notifications in the game's own update routine.
typedef struct {
    DaveFlags feature;
    uint32_t offset, original, enabled;
} DaveRule;
static const DaveRule rules[] = {
    {DAVE_CATCH,  0x1526944, 0xaa0103f3, 0x52800053}, // FishAISystem.AddDropItem_Impl
    {DAVE_CATCH,  0x2314f44, 0xaa0103f3, 0x52800053}, // CarvingLootBody.AddDropItem_Impl
    {DAVE_CATCH,  0x152e5b8, 0xb9404008, 0x52800049}, // SuccessLiftFishByDrone: net bonus
    {DAVE_CATCH,  0x152e5bc, 0xb9401689, 0xb9001689}, // captured popup bonus
    {DAVE_CATCH,  0x152e5c0, 0x0b080121, 0x52800061}, // card grade
    // CollectCrab selects a final grade (not a bonus) before grouping
    // by species and grade. The catch record and deferred loot share it.
    {DAVE_CATCH,  0x1d857a8, 0x1a800108, 0x52800068}, // csel w8, w8, w0, eq -> mov w8, #3
    {DAVE_WASABI, 0x21d7594, 0x12800002, 0x4b0103e2}, // SushiBarStaff.StartCook
    {DAVE_WASABI, 0x21d765c, 0x12800002, 0x4b0103e2}, // OperationData.UsingWasabiInCooking
    // Compare the overload threshold to itself for pickup admission. On
    // refresh take the game's normal under-limit path, including removal of
    // any existing slow and overload icon. Leave both cargo readings alone.
    {DAVE_WEIGHT, 0x1f64330, 0xbd402e60, 0xbd404260}, // LootBox.CheckOverloadedState
    {DAVE_WEIGHT, 0x1f66c1c, 0x5400026c, 0xd503201f}, // LootBox.RefreshOverweight
    // Pass zero cost to these instant-use callbacks. This keeps the final
    // use in its slot while preserving the action, notification and cleanup.
    // Remote triggers have a separate installed count and keep their costs.
    {DAVE_TOOLS, 0x1be59fc, 0x52800021, 0x52800001}, // Ammo
    {DAVE_TOOLS, 0x1be6ee4, 0x52800021, 0x52800001}, // CamouflagePowder
    {DAVE_TOOLS, 0x1be7de8, 0x52800021, 0x52800001}, // GunUpgradeKit
    {DAVE_TOOLS, 0x1be834c, 0x52800021, 0x52800001}, // InstallDevice (SensorBomb)
    {DAVE_TOOLS, 0x1be9434, 0x52800021, 0x52800001}, // OxygenCapsule
    {DAVE_TOOLS, 0x1bea880, 0x52800021, 0x52800001}, // SubO2Tank
    // SubHelperItemInventory.ConsumeBatterySubHelper keeps the current
    // charge through its usual write and UI update (fmov s0, s8).
    {DAVE_TOOLS, 0x1d9c010, 0x1e203900, 0x1e204100},
    // SushiBarMenuManager.Order, after slot, cookability and queue checks.
    // The verified Place enum is Main 0, Branch 1. Debit Place | isAutoCooking
    // from nowPlateCount, clamped at zero. Restock only automatic slots
    // at zero, then let Order handle the save, queue and sale normally.
    {DAVE_MENU, 0x220c498, 0x51000709, 0x3940a90a}, // ldrb w10, [x8, #0x2a]
    {DAVE_MENU, 0x220c49c, 0x0aa97d2a, 0x2a0a0289}, // orr w9, w20, w10
    {DAVE_MENU, 0x220c4a0, 0xb900190a, 0x6b090309}, // subs w9, w24, w9
    {DAVE_MENU, 0x220c4a4, 0x3940a90a, 0x0aa97d29}, // bic w9, w9, w9, asr #31
    {DAVE_MENU, 0x220c4a8, 0x7100055f, 0xb9001909}, // str w9, [x8, #0x18]
    {DAVE_MENU, 0x220c4ac, 0x7a400920, 0x7a41d940}, // ccmp w10, #1, #0, le
    {DAVE_MENU, 0x220c4b0, 0x5400024c, 0x54000241}, // b.ne past AddMenu
    // GunWeaponHandler.DecreaseBullet: skip `sub w8, w8, #1` while keeping
    // the clamp, store, fire eligibility, and UI notification native.
    {DAVE_AMMO, 0x1bd82a0, 0x51000508, 0xd503201f}, // sub w8, w8, #1 -> nop
    // Inlined PlayerCharacter.AvailableLiftDroneCount decrements (`sub w9, w9, #1`).
    {DAVE_DRONES, 0x1e6e0c0, 0x51000529, 0xd503201f},
    {DAVE_DRONES, 0x1e6ec5c, 0x51000529, 0xd503201f},
    {DAVE_DRONES, 0x1e97048, 0x51000529, 0xd503201f},
    {DAVE_DRONES, 0x216f480, 0x51000529, 0xd503201f},
    // Inlined PlayerCharacter.AvailableCrabTrapCount decrement (`sub w9, w9, #1`).
    {DAVE_TRAPS, 0x1d87844, 0x51000529, 0xd503201f},
    // Common.Contents.DaveMoveValue.Update: after `fsub s0, s1, s0` (s1=old, s0=new),
    // floor new stamina at old stamina (`fmaxnm s0, s0, s1`) so sprinting does not
    // debit stamina while ordinary recovery (`rate < 0`) and max/zero clamps remain native.
    {DAVE_STAMINA, 0x1025d04, 0xbd402501, 0x1e216800}, // fmaxnm s0, s0, s1
    {DAVE_STAMINA, 0x1025d08, 0x1e212000, 0xbd402501}, // ldr s1, [x8, #0x24]
    {DAVE_STAMINA, 0x1025d0c, 0x1e20cc21, 0x1e217800}, // fminnm s0, s0, s1
    {DAVE_STAMINA, 0x1025d10, 0x1e202008, 0x6f00e401}, // movi.2d v1, #0
    {DAVE_STAMINA, 0x1025d14, 0x6f00e400, 0x1e216800}, // fmaxnm s0, s0, s1
    {DAVE_STAMINA, 0x1025d18, 0x1e214c00, 0xd503201f}, // nop
    // SushiBarAnalyticsTodayData.CalcRating averages its running sum in place.
    // Store the finished five-star rating there, exactly as the game would.
    {DAVE_PERFECT_SERVICE, 0x21a9b3c, 0xbd402401, 0x1e229000}, // fmov s0, #5
    {DAVE_PERFECT_SERVICE, 0x21a9b40, 0x1e2e1000, 0xbd002400}, // str s0, [x0, #0x24]
    {DAVE_PERFECT_SERVICE, 0x21a9b44, 0x1e202020, 0xd65f03c0}, // ret
};
enum { RULE_COUNT = sizeof(rules) / sizeof(*rules) };
static uint32_t *ruleWords[RULE_COUNT];
static bool ruleOwned[RULE_COUNT];
static DaveFlags blockedRules;
// The loaded GameAssembly is the build these offsets were read from.
static bool verifiedAssembly;

#ifdef __APPLE__
#include <mach-o/getsect.h>

// In this build Unity stores its generated methods separately from __text.
static void bindRuleSection(const struct mach_header_64 *h) {
    unsigned long size = 0;
    uint8_t *text = getsectiondata(h, "__TEXT", "il2cpp", &size);
    if (!text || size < 4) return;
    uint32_t *bound[RULE_COUNT];
    for (unsigned n = 0; n < RULE_COUNT; n++) {
        uintptr_t address = (uintptr_t)h + rules[n].offset;
        if (address < (uintptr_t)text || address - (uintptr_t)text > size - 4) return;
        bound[n] = (uint32_t *)address;
    }
    memcpy(ruleWords, bound, sizeof(bound));
}
#endif

#ifdef DAVE_RULE_FIXTURE
static bool commitRuleGroup(unsigned first, unsigned end, bool enable);
#else
#include <mach-o/dyld.h>
#include "MailboxPatch.h"

static const struct mach_header_64 *gameAssembly(void) {
    static const uint8_t uuid[] = {0x4a,0x8f,0x68,0x5d,0x78,0xed,0x3f,0x9f,0x9d,0x02,0xca,0x6f,0x98,0x23,0xa2,0xac};
    for (uint32_t i = 0; i < _dyld_image_count(); ++i) {
        const struct mach_header_64 *h = (const void *)_dyld_get_image_header(i);
        const char *path = _dyld_get_image_name(i);
        const char *name = path ? strrchr(path, '/') : NULL;
        if (!h || !name || strcmp(name, "/GameAssembly.dylib") ||
            h->magic != MH_MAGIC_64 || h->filetype != MH_DYLIB || h->cputype != CPU_TYPE_ARM64) continue;
        const uint8_t *p = (const uint8_t *)(h + 1), *end = p + h->sizeofcmds;
        bool verified = false;
        for (uint32_t j = 0; j < h->ncmds; j++) {
            const struct load_command *lc = (const void *)p;
            if ((size_t)(end - p) < sizeof(*lc) || lc->cmdsize < sizeof(*lc) || lc->cmdsize > (size_t)(end - p)) return NULL;
            if (lc->cmd == LC_UUID && lc->cmdsize == sizeof(struct uuid_command))
                verified = !memcmp(((const struct uuid_command *)lc)->uuid, uuid, sizeof(uuid));
            p += lc->cmdsize;
        }
        return verified ? h : NULL;
    }
    return NULL;
}

static void bindGameRules(void) {
    const struct mach_header_64 *h = gameAssembly();
    if (!h) return;
    verifiedAssembly = true;
    bindRuleSection(h);
}

// Only the fixed, contiguous game calculations above, on Unity's main queue.
static bool commitRuleGroup(unsigned first, unsigned end, bool enable) {
    if (!pthread_main_np()) return false;
    uint32_t code[RULE_COUNT], original[RULE_COUNT];
    for (unsigned i = first; i < end; ++i) {
        original[i - first] = rules[i].original;
        code[i - first] = enable ? rules[i].enabled : rules[i].original;
    }
    return !mgtPatchCode((uintptr_t)ruleWords[first], code, original, (end - first) * sizeof(*code));
}
#endif

static bool ruleReady(DaveFlags feature) {
    if (blockedRules & feature) return false;
    for (unsigned i = 0; i < RULE_COUNT; i++) {
        if (rules[i].feature != feature) continue;
        if (!ruleWords[i] || *ruleWords[i] != (ruleOwned[i] ? rules[i].enabled : rules[i].original)) return false;
    }
    return true;
}

// Keep the drone's three adjacent calculations together. A partial install
// unwinds only our completed changes. Never take ownership of a foreign edit.
static bool setRule(DaveFlags feature, bool enable) {
    if (enable && !ruleReady(feature)) return false;
    bool ok = true;
    for (unsigned i = 0; i < RULE_COUNT;) {
        unsigned end = i + 1;
        while (end < RULE_COUNT && rules[end].feature == rules[i].feature &&
               rules[end].offset == rules[end - 1].offset + 4) ++end;
        if (rules[i].feature == feature && ruleOwned[i] != enable) {
            bool ours = true;
            for (unsigned j = i; j < end; j++)
                if (!ruleWords[j] || *ruleWords[j] != (enable ? rules[j].original : rules[j].enabled)) ours = false;
            if (!ours) {
                blockedRules |= feature;
                if (enable) { ok = false; break; }
                // Never overwrite a foreign replacement. A partially
                // replaced drone calculation is an uncertain release.
                for (unsigned j = i; j < end; ++j) {
                    if (ruleWords[j] && *ruleWords[j] == rules[j].enabled) ok = false;
                    ruleOwned[j] = false;
                }
            } else {
                bool done = commitRuleGroup(i, end, enable);
                for (unsigned j = i; j < end; ++j) {
                    ruleOwned[j] = *ruleWords[j] == rules[j].enabled;
                    if (*ruleWords[j] != (enable ? rules[j].enabled : rules[j].original)) done = false;
                }
                if (!done) {
                    blockedRules |= feature;
                    ok = false;
                    if (enable) break;
                }
            }
        }
        i = end;
    }
    if (!ok && enable) (void)setRule(feature, false);
    return ok;
}
