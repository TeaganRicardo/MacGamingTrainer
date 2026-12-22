// ARM64 gameplay rules for Steam 27054572. DaveDirect verifies the installed
// files. Independently check the loaded GameAssembly (not the launcher) and
// the exact calculations before offering either switch. Never edit game files.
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
    {DAVE_WASABI, 0x21d7594, 0x12800002, 0x4b0103e2}, // SushiBarStaff.StartCook
    {DAVE_WASABI, 0x21d765c, 0x12800002, 0x4b0103e2}, // OperationData.UsingWasabiInCooking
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
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <libkern/OSCacheControl.h>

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
// Keep writes private and never request simultaneous write and execute.
static bool commitRuleGroup(unsigned first, unsigned end, bool enable) {
    mach_vm_address_t page = (uintptr_t)ruleWords[first] & ~(mach_vm_address_t)(vm_page_size - 1);
    if (!pthread_main_np() || (uintptr_t)ruleWords[end - 1] + 4 > page + vm_page_size) return false;
    vm_region_basic_info_data_64_t info;
    mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t object = MACH_PORT_NULL;
    mach_vm_address_t base = page;
    mach_vm_size_t bytes = 0;
    kern_return_t kr = mach_vm_region(mach_task_self(), &base, &bytes, VM_REGION_BASIC_INFO_64,
                                     (vm_region_info_t)&info, &count, &object);
    if (object != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), object);
    if (kr != KERN_SUCCESS || base > page || page - base + vm_page_size > bytes ||
        info.protection != (VM_PROT_READ | VM_PROT_EXECUTE)) return false;
    if (mach_vm_protect(mach_task_self(), page, vm_page_size, FALSE,
                        VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY) != KERN_SUCCESS) return false;
    for (unsigned i = first; i < end; ++i)
        *ruleWords[i] = enable ? rules[i].enabled : rules[i].original;
    sys_icache_invalidate(ruleWords[first], (end - first) * 4);
    if (mach_vm_protect(mach_task_self(), page, vm_page_size, FALSE, info.protection) == KERN_SUCCESS)
        return true;
    // Do not leave the new calculation in a page we could not restore.
    for (unsigned i = first; i < end; ++i) *ruleWords[i] = rules[i].original;
    sys_icache_invalidate(ruleWords[first], (end - first) * 4);
    (void)mach_vm_protect(mach_task_self(), page, vm_page_size, FALSE, info.protection);
    return false;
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
