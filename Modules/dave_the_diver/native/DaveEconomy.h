// Gains, costs and breeding for Steam 27054572. These rules follow a switch, not
// a scene: rewards, sales, crafting and the fish farm's day all run between dives
// and while loading. Each hook changes one argument or result of a game method.
// Money Gain scales every amount paid into the wallet and leaves costs alone. The
// other rules act by call site, so item purchases, refunds, crafting, moving cargo
// and restoring a dive keep the original counts.
#include <limits.h>
#include <stdatomic.h>

static struct {
    _Atomic float moneyRate, itemRate;
    _Atomic bool noConsume, perfectService, ignoreDensity;
    DaveFlags hooked, shared;
} economy = {.moneyRate = 1, .itemRate = 1};

static void shareRules(DaveFlags mask, float moneyRate, float itemRate) {
    mask &= economy.hooked & (DAVE_MONEY_MULT | DAVE_ITEM_MULT | DAVE_NO_CONSUME | DAVE_DENSITY);
    atomic_store(&economy.moneyRate, (mask & DAVE_MONEY_MULT) ? moneyRate : 1);
    atomic_store(&economy.itemRate, (mask & DAVE_ITEM_MULT) ? itemRate : 1);
    atomic_store(&economy.noConsume, (mask & DAVE_NO_CONSUME) != 0);
    atomic_store(&economy.ignoreDensity, (mask & DAVE_DENSITY) != 0);
    economy.shared = mask;
}

static void readSharedRules(DaveFrame *f) {
    f->sharable = economy.hooked;
    f->shared = economy.shared;
    f->moneyRate = atomic_load(&economy.moneyRate);
    f->itemRate = atomic_load(&economy.itemRate);
}

static int32_t scaledGain(int32_t amount, float rate) {
    if (amount <= 0 || !(rate > 1)) return amount;
    double scaled = floor((double)amount * (double)rate + 0.5);
    return scaled >= INT32_MAX ? INT32_MAX : (int32_t)scaled;
}

static bool listed(uint32_t caller, const uint32_t *sites, size_t count) {
    for (size_t i = 0; i < count; ++i) if (sites[i] == caller) return true;
    return false;
}
#define LISTED(caller, sites) listed(caller, sites, sizeof(sites) / sizeof(*(sites)))

// Return addresses in GameAssembly. A method that ends by calling a hooked one
// leaves no address of its own. RewardManager.Reward often does, so its callers
// stand for it. LootBox.Add and the pickup banner are listed by what to leave
// alone, because some of their gains end the same way.
static const uint32_t rewards[] = {
    0x18122d8, 0x1fb8e48, 0x207ce00, 0x207dd14, 0x2082384,
    0x208e750, 0x211f988, 0x212206c, 0x2122e20, 0x215d5a4,
};
static const uint32_t lootMoves[] = {
    0x1dc33f8, // CargoBoxScrollPanel.OnPressedCargoToLootButton
    0x1ddf764, // MVBlacksmithBuySellPopupController.Buy
    0x1f6e300, // LootBox.RestoreFromIngame
};
static const uint32_t plainBanners[] = {
    0x153255c, // The drone's fish card. Its drops have their own banners.
    0x1594ef8, // CombatResultPanel.OnOKButton: the one insect won in a battle
    0x1b9226c, // Crafted fertilizer
};
static const uint32_t forcedLootGains[] = {
    0x111fc8c, // ShootingCarving.OnCarvingEnd
    0x1526a90, // FishAISystem.AddDropItem_Impl
    0x1526cfc, // FishAISystem.AddDropPlusItem_Impl
    0x1616280, // Platyceramus.AddDropItem
    0x1d860c0, // CrabTrapObject.CollectCrab
    0x2120700, // RewardManager.Reward
    0x231501c, // CarvingLootBody.AddDropItem_Impl
    0x23151bc, // CarvingLootBody.AddDropPlusItem_Impl
};
static const uint32_t ingredientGains[] = {
    0xf623cc, 0xf686e8, // Fish farm: sending fish to the restaurant
    0xf9bf4c,           // FarmCore.Harvesting
    0xfa5788, 0xfa5ea8, 0xfa6088, 0xfa6274, 0xfa6484, // FarmCore: automatic harvests
    0x225fb8c,          // SushiBarOpenDispatch.AddCellData
};
static const uint32_t jungleIngredientGains[] = {0x1761dbc}; // JungleSushiBarDispatchRewardPanel.AddCellData
static const uint32_t inventoryGains[] = {
    0xff7ed8,  // DredgingPanel.Success_Impl
    0x211fe9c, // RewardManager.Reward
};
static const uint32_t jungleItemGains[] = {
    0x1559a7c, 0x1559be0, // JungleGardenDropItem.Interact
    0x156eeac,            // SaveDataJungle.AcceptGift
    0x162f704,            // JungleInsect.Interact_Impl
    0x163532c,            // JungleCreature.Interact_Impl
    0x164978c,            // JungleDropItem.Interact
    0x1651b1c,            // JungleGatherable.GetItem
    0x1656190,            // JungleLootable.GetItem
    0x1657830,            // JunglePresetPickupItem.Interact
    0x169ab34,            // JungleSpiritHarvest.ClaimHarvest
    0x176dc44,            // JungleSushiBarLongbottomDispatchRewardPanel.Init
    0x19cbdc0,            // RPGSpoils.Apply
    0x1b4b834,            // FishingContext.AddDropItem
    0x1b7b614, 0x1b7b74c, // GardenCore.Harvesting
    0x1b7f674, 0x1b7f748, // GardenFarmableZonePresenter.GrantSingleHarvestItem
    0x212094c,            // RewardManager.Reward
};
// Crafting, research, feeding and deliveries. Sales and spoilage still remove items.
static const uint32_t gradeCosts[] = {0x220e64c}; // Adding a dish to the menu
static const uint32_t ingredientCosts[] = {
    0xe48348,  // BuffPotionPanel.OnCraftComplete
    0xedbbc4,  // MomoFriendshipPanel.SuccessFeeding
    0x206624c, // MissionData.SettlementToCurrentTask
    0x206c2c8, // MissionHandlerAdaptee.DeliverMissionConditionTarget
    0x206c578, // MissionHandlerAdaptee.TakeConditionTargetNowCount
    0x206c8c8, // MissionHandlerAdaptee.TakeSavedConditionTarget
    0x222bef8, // CookingStudyStartPanel.OnStartStudy
};
static const uint32_t slotCosts[] = {0x1874154}; // SaveData.MakeGunAndSave
static const uint32_t inventoryCosts[] = {
    0x1939c38, // Equipment purchase paid in materials
    0x1be60f8, // SubHelperHandler.TryStartBatteryRecharge
    0x1eea2c0, // LobbyInventoryScrollPanel.UseBuffPotionItem
    0x206c31c, // MissionHandlerAdaptee.DeliverMissionConditionTarget
    0x206c5ac, // MissionHandlerAdaptee.TakeConditionTargetNowCount
    0x206c8fc, // MissionHandlerAdaptee.TakeSavedConditionTarget
};
// Breeding and roe collection. The gauge keeps showing the real density.
static const uint32_t densityChecks[] = {0x1872acc, 0x19ae734};

// Quest, key, recipe, equipment, insect and furniture items are unique progress,
// and jungle gold is paid out as money. Only scale ordinary supplies. The Items row
// keeps ItemType at 0x38 and MaxCount, how many a save may hold, at 0x70. The sea
// people farm has its own rows: seeds (17) and one plot expansion.
static bool ordinarySupply(const void *row, bool farm) {
    int32_t type, most;
    memcpy(&type, (const uint8_t *)row + 0x38, sizeof(type));
    if (farm) return type == 17;
    memcpy(&most, (const uint8_t *)row + 0x70, sizeof(most));
    switch (type) {
        case 0: case 2: case 3: case 4: case 5: case 6: case 9: case 11: case 17: case 23: case 24:
        case 42: case 43: case 61: case 62: case 80: case 81:
            return most > 1;
        default: return false;
    }
}

#if defined(__APPLE__) && defined(__aarch64__) && !defined(DAVE_RULE_FIXTURE)
// Methods take their declared arguments followed by the MethodInfo pointer.
typedef void (*AddGoods)(Object *, int32_t type, int32_t value, int32_t limit, bool quiet, const void *);
typedef bool (*AddLoot)(Object *, int32_t id, int32_t count, int32_t grade, int32_t lift, Object *times, bool mission, const void *);
typedef void (*AddIngredient)(Object *, int32_t id, int32_t count, int32_t place, const void *);
typedef void (*AddPair)(Object *, int32_t id, int32_t count, const void *);
typedef Object *(*AddInventory)(Object *, int32_t id, int32_t count, Object *overflow, const void *);
typedef void (*AddJungleItem)(Object *, int32_t id, int32_t count, Object *time, bool mission, bool fresh, bool achievement, const void *);
typedef void (*ShowGain)(Object *, int32_t id, int32_t grade, int32_t count, int32_t lift, const void *);
typedef int32_t (*UseGrade)(Object *, int32_t id, int32_t place, int32_t count, bool quiet, const void *);
typedef int32_t (*UseIngredient)(Object *, int32_t id, int32_t count, bool quiet, const void *);
typedef void (*UseSlot)(Object *, Object *slot, int32_t count, const void *);
typedef int32_t (*UseInventory)(Object *, int32_t id, int32_t count, const void *);
typedef void (*AddLikes)(Object *, int32_t count, const void *);
typedef int32_t (*Density)(Object *, const void *);
typedef Object *(*FindItem)(Object *, int32_t id, const void *);

static uintptr_t gameBase;
static struct {
    AddGoods goods, jungleGoods;
    AddLoot loot, forcedLoot;
    AddIngredient ingredient;
    AddPair jungleIngredient, seaPeople;
    AddInventory inventory;
    AddJungleItem jungleItem;
    ShowGain banner;
    UseGrade useGrade;
    UseIngredient useIngredient;
    UseSlot useSlot;
    UseInventory useInventory;
    AddLikes likes;
    Density density;
} original;
static FindItem findItem;
static Class *itemData, *itemRow, *seedRow;

#define CALLER ((uint32_t)((uintptr_t)__builtin_return_address(0) - gameBase))

static bool scalableItem(int32_t id) {
    Object *data = existing(itemData), *item = data ? findItem(data, id, NULL) : NULL;
    Class *row = item ? engine.object_get_class(item) : NULL;
    return row && (row == itemRow || row == seedRow) && ordinarySupply(item, row == seedRow);
}

static int32_t itemGain(int32_t id, int32_t count, bool gain) {
    float rate = atomic_load(&economy.itemRate);
    return gain && rate > 1 && scalableItem(id) ? scaledGain(count, rate) : count;
}

static void addGoods(Object *self, int32_t type, int32_t value, int32_t limit, bool quiet, const void *method) {
    // GoodsType: gold 1, bei 3.
    if (type == 1 || type == 3) value = scaledGain(value, atomic_load(&economy.moneyRate));
    original.goods(self, type, value, limit, quiet, method);
}
static void addJungleGoods(Object *self, int32_t type, int32_t value, int32_t limit, bool quiet, const void *method) {
    if (type == 1) value = scaledGain(value, atomic_load(&economy.moneyRate));
    original.jungleGoods(self, type, value, limit, quiet, method);
}
static bool addLoot(Object *self, int32_t id, int32_t count, int32_t grade, int32_t lift, Object *times, bool mission, const void *method) {
    count = itemGain(id, count, !LISTED(CALLER, lootMoves));
    return original.loot(self, id, count, grade, lift, times, mission, method);
}
static bool addForcedLoot(Object *self, int32_t id, int32_t count, int32_t grade, int32_t lift, Object *times, bool mission, const void *method) {
    count = itemGain(id, count, LISTED(CALLER, forcedLootGains) || LISTED(CALLER, rewards));
    return original.forcedLoot(self, id, count, grade, lift, times, mission, method);
}
static void addIngredient(Object *self, int32_t id, int32_t count, int32_t place, const void *method) {
    if (LISTED(CALLER, ingredientGains) || LISTED(CALLER, rewards))
        count = scaledGain(count, atomic_load(&economy.itemRate));
    original.ingredient(self, id, count, place, method);
}
static void addJungleIngredient(Object *self, int32_t id, int32_t count, const void *method) {
    if (LISTED(CALLER, jungleIngredientGains) || LISTED(CALLER, rewards))
        count = scaledGain(count, atomic_load(&economy.itemRate));
    original.jungleIngredient(self, id, count, method);
}
static void addSeaPeople(Object *self, int32_t id, int32_t count, const void *method) {
    count = itemGain(id, count, LISTED(CALLER, rewards));
    original.seaPeople(self, id, count, method);
}
static Object *addInventory(Object *self, int32_t id, int32_t count, Object *overflow, const void *method) {
    count = itemGain(id, count, LISTED(CALLER, inventoryGains) || LISTED(CALLER, rewards));
    return original.inventory(self, id, count, overflow, method);
}
static void addJungleItem(Object *self, int32_t id, int32_t count, Object *time, bool mission, bool fresh, bool achievement, const void *method) {
    count = itemGain(id, count, LISTED(CALLER, jungleItemGains));
    original.jungleItem(self, id, count, time, mission, fresh, achievement, method);
}
static void showGain(Object *self, int32_t id, int32_t grade, int32_t count, int32_t lift, const void *method) {
    count = itemGain(id, count, !LISTED(CALLER, plainBanners));
    original.banner(self, id, grade, count, lift, method);
}
static int32_t useGrade(Object *self, int32_t id, int32_t place, int32_t count, bool quiet, const void *method) {
    if (count > 0 && atomic_load(&economy.noConsume) && LISTED(CALLER, gradeCosts)) return count;
    return original.useGrade(self, id, place, count, quiet, method);
}
static int32_t useIngredient(Object *self, int32_t id, int32_t count, bool quiet, const void *method) {
    if (count > 0 && atomic_load(&economy.noConsume) && LISTED(CALLER, ingredientCosts)) return count;
    return original.useIngredient(self, id, count, quiet, method);
}
static void useSlot(Object *self, Object *slot, int32_t count, const void *method) {
    if (count > 0 && atomic_load(&economy.noConsume) && LISTED(CALLER, slotCosts)) return;
    original.useSlot(self, slot, count, method);
}
static int32_t useInventory(Object *self, int32_t id, int32_t count, const void *method) {
    if (count > 0 && atomic_load(&economy.noConsume) && LISTED(CALLER, inventoryCosts)) return count;
    return original.useInventory(self, id, count, method);
}
static void addLikes(Object *self, int32_t count, const void *method) {
    // SushiBarCustomer.EatFnished
    if (count > 0 && count < 999999 && atomic_load(&economy.perfectService) && CALLER == 0xef538c) ++count;
    original.likes(self, count, method);
}
static int32_t fishDensity(Object *self, const void *method) {
    if (atomic_load(&economy.ignoreDensity) && LISTED(CALLER, densityChecks)) return 0;
    return original.density(self, method);
}

// One slot per method: its first four instructions, which must not depend on
// their address, followed by a jump to the rest.
__attribute__((aligned(16384), used)) static uint8_t trampolines[16384];
static unsigned trampolinesUsed;

static bool protectCode(uintptr_t address, size_t size, vm_prot_t protection, vm_prot_t *previous) {
    mach_vm_address_t page = address & ~(mach_vm_address_t)(vm_page_size - 1);
    mach_vm_address_t end = (address + size + vm_page_size - 1) & ~(mach_vm_address_t)(vm_page_size - 1);
    vm_region_basic_info_data_64_t info;
    mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t object = MACH_PORT_NULL;
    mach_vm_address_t base = page;
    mach_vm_size_t bytes = 0;
    kern_return_t kr = mach_vm_region(mach_task_self(), &base, &bytes, VM_REGION_BASIC_INFO_64,
                                      (vm_region_info_t)&info, &count, &object);
    if (object != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), object);
    if (kr != KERN_SUCCESS || base > page || end > base + bytes) return false;
    if (previous) *previous = info.protection;
    return mach_vm_protect(mach_task_self(), page, end - page, FALSE, protection) == KERN_SUCCESS;
}

static void writeJump(uint32_t *code, uintptr_t target) {
    uint64_t address = target;
    code[0] = 0x58000050; // ldr x16, #8
    code[1] = 0xd61f0200; // br x16
    memcpy(code + 2, &address, sizeof(address));
}

typedef struct {
    DaveFlags feature;
    uint32_t offset, words[4];
    void *replacement, **original;
} DaveHook;

static bool installHook(const uint8_t *text, unsigned long size, const DaveHook *hook) {
    uintptr_t target = gameBase + hook->offset;
    if (target < (uintptr_t)text || target - (uintptr_t)text > size - sizeof(hook->words) ||
        memcmp((const void *)target, hook->words, sizeof(hook->words)) ||
        trampolinesUsed + 32 > sizeof(trampolines)) return false;
    uint32_t *slot = (uint32_t *)(void *)(trampolines + trampolinesUsed);
    if (!protectCode((uintptr_t)slot, 32, VM_PROT_READ | VM_PROT_WRITE, NULL)) return false;
    memcpy(slot, hook->words, sizeof(hook->words));
    writeJump(slot + 4, target + sizeof(hook->words));
    sys_icache_invalidate(slot, 32);
    if (!protectCode((uintptr_t)slot, 32, VM_PROT_READ | VM_PROT_EXECUTE, NULL)) return false;
    trampolinesUsed += 32;
    *hook->original = slot;
    vm_prot_t previous;
    uint32_t *code = (uint32_t *)target;
    if (!protectCode(target, 16, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY, &previous)) return false;
    bool installed = previous == (VM_PROT_READ | VM_PROT_EXECUTE);
    if (installed) writeJump(code, (uintptr_t)hook->replacement);
    sys_icache_invalidate(code, 16);
    if (protectCode(target, 16, previous, NULL)) return installed;
    memcpy(code, hook->words, sizeof(hook->words));
    sys_icache_invalidate(code, 16);
    (void)protectCode(target, 16, previous, NULL);
    return false;
}

static void bindEconomy(const Image *game) {
    const struct mach_header_64 *h = gameAssembly();
    unsigned long size = 0;
    const uint8_t *text = h ? getsectiondata(h, "__TEXT", "il2cpp", &size) : NULL;
    if (!text || size < 16 || gameBase) return;
    gameBase = (uintptr_t)h;
    itemData = engine.class_from_name(game, "", "DataManager");
    itemRow = engine.class_from_name(game, "DR", "Items");
    seedRow = engine.class_from_name(game, "DR", "MermanFarmItem");
    findItem = (FindItem)(gameBase + 0x1c840e0); // DataManager.GetItemV2
#define HOOK(feature, offset, a, b, c, d, name, slot) {feature, offset, {a, b, c, d}, (void *)name, (void **)&original.slot}
    const DaveHook hooks[] = {
        HOOK(DAVE_MONEY_MULT, 0x1caeed8, 0xd10283ff, 0xa9065ff8, 0xa90757f6, 0xa9084ff4, addGoods, goods),
        HOOK(DAVE_MONEY_MULT, 0x15a86dc, 0xa9bc5ff8, 0xa90157f6, 0xa9024ff4, 0xa9037bfd, addJungleGoods, jungleGoods),
        HOOK(DAVE_ITEM_MULT, 0x1f68ee8, 0xa9ba6ffc, 0xa90167fa, 0xa9025ff8, 0xa90357f6, addLoot, loot),
        HOOK(DAVE_ITEM_MULT, 0x1f673a8, 0xa9ba6ffc, 0xa90167fa, 0xa9025ff8, 0xa90357f6, addForcedLoot, forcedLoot),
        HOOK(DAVE_ITEM_MULT, 0x21bb6dc, 0xa9bc5ff8, 0xa90157f6, 0xa9024ff4, 0xa9037bfd, addIngredient, ingredient),
        HOOK(DAVE_ITEM_MULT, 0x16a0268, 0xa9bc5ff8, 0xa90157f6, 0xa9024ff4, 0xa9037bfd, addJungleIngredient, jungleIngredient),
        HOOK(DAVE_ITEM_MULT, 0x1c07fe4, 0xd10143ff, 0xa9015ff8, 0xa90257f6, 0xa9034ff4, addSeaPeople, seaPeople),
        HOOK(DAVE_ITEM_MULT, 0x186b884, 0xd10343ff, 0xa9076ffc, 0xa90867fa, 0xa9095ff8, addInventory, inventory),
        HOOK(DAVE_ITEM_MULT, 0x1559cb8, 0xd101c3ff, 0xa9016ffc, 0xa90267fa, 0xa9035ff8, addJungleItem, jungleItem),
        HOOK(DAVE_ITEM_MULT, 0x1dd1f10, 0xa9bb67fa, 0xa9015ff8, 0xa90257f6, 0xa9034ff4, showGain, banner),
        HOOK(DAVE_NO_CONSUME, 0x21bbc20, 0xd10183ff, 0xa90167fa, 0xa9025ff8, 0xa90357f6, useGrade, useGrade),
        HOOK(DAVE_NO_CONSUME, 0x21bbd94, 0xd10143ff, 0xa9015ff8, 0xa90257f6, 0xa9034ff4, useIngredient, useIngredient),
        HOOK(DAVE_NO_CONSUME, 0x187569c, 0xd101c3ff, 0xa90457f6, 0xa9054ff4, 0xa9067bfd, useSlot, useSlot),
        HOOK(DAVE_NO_CONSUME, 0x1878af4, 0xd10343ff, 0xa9076ffc, 0xa90867fa, 0xa9095ff8, useInventory, useInventory),
        HOOK(DAVE_PERFECT_SERVICE, 0x21535a0, 0xd10283ff, 0xa9046ffc, 0xa90567fa, 0xa9065ff8, addLikes, likes),
        HOOK(DAVE_DENSITY, 0x19ae900, 0xa9bb67fa, 0xa9015ff8, 0xa90257f6, 0xa9034ff4, fishDensity, density),
    };
#undef HOOK
    // A feature is offered only when every one of its hooks is in place.
    DaveFlags failed = 0;
    for (size_t i = 0; i < sizeof(hooks) / sizeof(*hooks); ++i) {
        if (installHook(text, size, &hooks[i])) economy.hooked |= hooks[i].feature;
        else failed |= hooks[i].feature;
    }
    economy.hooked &= ~failed;
}
#else
static void bindEconomy(const Image *game) { (void)game; }
#endif

static void readPerfectService(DaveFrame *f) {
    if (f->region == RESTAURANT && (economy.hooked & DAVE_PERFECT_SERVICE) && ruleReady(DAVE_PERFECT_SERVICE))
        f->supported |= DAVE_PERFECT_SERVICE;
}

static bool setPerfectService(bool enable) {
    if (!enable) atomic_store(&economy.perfectService, false);
    if (!setRule(DAVE_PERFECT_SERVICE, enable)) return false;
    atomic_store(&economy.perfectService, enable);
    return true;
}
