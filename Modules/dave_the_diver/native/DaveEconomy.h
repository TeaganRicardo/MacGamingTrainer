// Economy, material-consumption, and end-of-night service hooks for Steam 27054572
// (v1.0.6.790.mac, GameAssembly.dylib ARM64 LC_UUID 4a8f685d-78ed-3f9f-9d02-ca6f9823a2ac).
//
// Live-wired:
//   - perfectServiceResult (RESTAURANT only): fixed 2-word DaveRule patch on
//     SushiBarAnalyticsTodayData.CalcRating (0x21a9b3c -> fmov s0, #5.0; ret),
//     producing legal 5.0 rating and floor(5.0) = +5 ChefFlame via
//     SushiBarAnalyticsResultSequence.Bind (0x22194e4), plus ARM64 detour on
//     SNSInfoManager.AddLikeCount (0x21535a0) scoped strictly to
//     SushiBarCustomer.EatFnished (ret 0xef538c) for +1 extra follower per customer.
//   - moneyMultiplier (GoodsType.gold=1, GoodsType.Bei=3, value > 0 only):
//     ARM64 detour on CommonDefine.AddPlayerGoods (0x1caeed8) and
//     JDLC.JungleCommonDefine.AddPlayerGoods (0x15a86dc).
//   - itemMultiplier (count > 0, !daveInEditorWrite, maxStack > 1, itemType != 8):
//     Global ARM64 detours on LootBox.Add_Impl (0x1f67470, x1=DR.IItemBase*, w2=count),
//     SaveData.AddInventoryItemSaveData (0x186b884, with deny-list),
//     IngredientsStorage.Add (0x21bb338, skips AddFromLootBox 0x21bb318 to avoid double-scaling),
//     JDLC.JungleIngredientStorage.Add (0x16a003c, skips AddFromLootBox 0x16a001c and
//     both SyncWithInventory overloads 0x169faec / caller 0x1559fe8), and
//     MVInventoryItemStorage.Upsert (0x1c07fe4).
//   - noMaterialConsume: ARM64 detours on IngredientsStorage.Decrease
//     (0x21bbc20, 0x21bbd94) and SaveData.RemoveInventoryItemSaveData
//     (0x187569c, 0x1878af4) guarded by a strict caller return-address allowlist.
//     Sell/rotten/unknown callers (IngredientsDetailSellMiddle.Sell 0x2231128,
//     DredgeTravellingMerchantPanel.SellAll_DredgeIngredient 0xffa328,
//     Dredge_RottenNotiPop 0x1eb6ad4, CobraShopInventoryScroll.OnPressedLootSellButton
//     0x1ec4dfc, MVBlacksmithBuySellPopupController.RemoveItems 0x1ddfbb0) fall through
//     to the original functions.

#include <limits.h>
#include <stdatomic.h>

static struct {
    _Atomic float moneyRate, itemRate;
    _Atomic bool noConsume, perfectService, fishFarmIgnoreDensity;
    bool moneyHooked, itemHooked, noConsumeHooked, likeHooked, fishFarmDensityHooked;
    uint32_t profile;
} economy = {.moneyRate = 1.0f, .itemRate = 1.0f};

#define DAVE_PENDING_GET_INFO_CAP 8u

typedef struct {
    int32_t itemID;
    int32_t bonusGrade;
    int32_t liftType;
    int32_t origCount;
    int32_t scaledCount;
} DavePendingGetInfo;

static _Thread_local DavePendingGetInfo davePendingGetInfo[DAVE_PENDING_GET_INFO_CAP];
static _Thread_local size_t davePendingGetInfoHead;
static _Thread_local size_t davePendingGetInfoCount;

static void daveClearPendingGetInfo(void) {
    memset(davePendingGetInfo, 0, sizeof(davePendingGetInfo));
    davePendingGetInfoHead = 0;
    davePendingGetInfoCount = 0;
}

#if (defined(__APPLE__) && defined(__aarch64__) && !defined(DAVE_RULE_FIXTURE)) || defined(DAVE_ECONOMY_UNIT_TEST)
static void daveRecordPendingGetInfo(int32_t itemID, int32_t bonusGrade, int32_t liftType, int32_t origCount, int32_t scaledCount) {
    size_t idx = (davePendingGetInfoHead + davePendingGetInfoCount) % DAVE_PENDING_GET_INFO_CAP;
    if (davePendingGetInfoCount == DAVE_PENDING_GET_INFO_CAP) {
        davePendingGetInfoHead = (davePendingGetInfoHead + 1u) % DAVE_PENDING_GET_INFO_CAP;
    } else {
        ++davePendingGetInfoCount;
    }
    davePendingGetInfo[idx] = (DavePendingGetInfo){
        .itemID = itemID,
        .bonusGrade = bonusGrade,
        .liftType = liftType,
        .origCount = origCount,
        .scaledCount = scaledCount,
    };
}

static int32_t daveConsumePendingGetInfo(int32_t getID, int32_t bonusGrade, int32_t count, int32_t liftType) {
    for (size_t i = 0; i < davePendingGetInfoCount; ++i) {
        size_t idx = (davePendingGetInfoHead + i) % DAVE_PENDING_GET_INFO_CAP;
        DavePendingGetInfo entry = davePendingGetInfo[idx];
        if (getID == entry.itemID &&
            bonusGrade == entry.bonusGrade &&
            liftType == entry.liftType &&
            count == entry.origCount) {
            for (size_t j = i; j + 1u < davePendingGetInfoCount; ++j) {
                size_t dst = (davePendingGetInfoHead + j) % DAVE_PENDING_GET_INFO_CAP;
                size_t src = (davePendingGetInfoHead + j + 1u) % DAVE_PENDING_GET_INFO_CAP;
                davePendingGetInfo[dst] = davePendingGetInfo[src];
            }
            --davePendingGetInfoCount;
            size_t tail = (davePendingGetInfoHead + davePendingGetInfoCount) % DAVE_PENDING_GET_INFO_CAP;
            davePendingGetInfo[tail] = (DavePendingGetInfo){0};
            return entry.scaledCount;
        }
    }
    return count;
}

static bool daveShouldSkipJungleIngredientsCaller(uintptr_t callerOff) {
    // AddFromLootBox (0x169fdec): BL 0x16a003c at 0x16a0018 -> ret 0x16a001c.
    // SyncWithInventory() (0x169f8c8): BL 0x16a003c at 0x169fae8 -> ret 0x169faec.
    // SyncWithInventory(int itemID) (0x16a0a28): tail-call B 0x16a003c at 0x16a0b3c;
    // caller 0x1559cb8 invokes BL 0x16a0a28 at 0x1559fe4 -> ret 0x1559fe8.
    return callerOff == 0x16a001cu || callerOff == 0x169faecu || callerOff == 0x1559fe8u;
}
#endif

static void resetEconomy(void) {
    atomic_store_explicit(&economy.moneyRate, 1.0f, memory_order_release);
    atomic_store_explicit(&economy.itemRate, 1.0f, memory_order_release);
    atomic_store_explicit(&economy.noConsume, false, memory_order_release);
    atomic_store_explicit(&economy.perfectService, false, memory_order_release);
    atomic_store_explicit(&economy.fishFarmIgnoreDensity, false, memory_order_release);
    daveClearPendingGetInfo();
}

#if defined(__APPLE__) && defined(__aarch64__) && !defined(DAVE_RULE_FIXTURE)
#include <mach-o/dyld.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <libkern/OSCacheControl.h>

typedef void (*AddPlayerGoodsFn)(int32_t type, int32_t value, int32_t max, bool doNotUpdateHUD, const void *method);
typedef void (*IngredientsAddFn)(void *self, int32_t id, int32_t parentID, int32_t rank, int32_t grade, int32_t count, int32_t place, const void *method);
typedef void (*AddInventoryItemSaveDataFn)(void *self, int32_t itemID, int32_t count, void *onAdded, const void *method);
typedef int32_t (*IngredientsDecreaseGradeFn)(void *self, int32_t id, int32_t grade, int32_t count, bool save, const void *method);
typedef int32_t (*IngredientsDecreaseFn)(void *self, int32_t id, int32_t count, bool save, const void *method);
typedef void (*RemoveInventoryItemVoidFn)(void *self, int32_t itemID, int32_t count, const void *method);
typedef int32_t (*RemoveInventoryItemIntFn)(void *self, int32_t itemID, int32_t count, const void *method);
typedef void (*SNSAddLikeCountFn)(void *self, int32_t count, const void *method);
typedef void (*LootBoxAddImplFn)(void *self, void *itemData, int32_t count, int32_t bonusGrade, int32_t liftType, void *getTimes, bool bUpdateMissionCnt, const void *method);
typedef void (*GetInfoShowFn)(void *self, int32_t getID, int32_t bonusGrade, int32_t count, int32_t liftType, const void *method);
typedef void (*MVInventoryUpsertFn)(void *self, int32_t itemID, int32_t delta, const void *method);
typedef void (*JungleIngredientsAddFn)(void *self, int32_t id, int32_t parentID, int32_t rank, int32_t grade, int32_t count, const void *method);
typedef int32_t (*FishFarmGetCurDensityFn)(void *self, const void *method);
typedef void *(*DataManagerGetIntegratedItemFn)(void *self, int32_t itemID, const void *method);

static uintptr_t daveGameBase;
static AddPlayerGoodsFn origAddPlayerGoods;
static AddPlayerGoodsFn origJungleAddPlayerGoods;
static IngredientsAddFn origIngredientsAdd;
static JungleIngredientsAddFn origJungleIngredientsAdd;
static FishFarmGetCurDensityFn origFishFarmGetCurDensity;
static AddInventoryItemSaveDataFn origAddInventoryItemSaveData;
static IngredientsDecreaseGradeFn origIngredientsDecreaseGrade;
static IngredientsDecreaseFn origIngredientsDecrease;
static RemoveInventoryItemVoidFn origRemoveInventoryItemVoid;
static RemoveInventoryItemIntFn origRemoveInventoryItemInt;
static SNSAddLikeCountFn origSNSAddLikeCount;
static LootBoxAddImplFn origLootBoxAddImpl;
static GetInfoShowFn origGetInfoShow;
static MVInventoryUpsertFn origMVInventoryUpsert;
static DataManagerGetIntegratedItemFn daveGetIntegratedItemFn;
static Class *daveEconDataManagerClass;
static Class *daveEconDrItemsClass;
static size_t daveEconItemDicOff;
static size_t daveEconItemTypeOff;

static int32_t scalePositiveInt(int32_t value, float rate) {
    if (value <= 0 || !(rate > 1.0f) || !isfinite(rate)) return value;
    double scaled = (double)value * (double)rate;
    if (scaled >= (double)INT32_MAX) return INT32_MAX;
    int32_t out = (int32_t)(scaled + 0.5);
    return out > value ? out : value;
}

static uintptr_t callerOffset(void *retAddr) {
    return daveGameBase ? ((uintptr_t)retAddr - daveGameBase) : 0;
}

static void detourAddPlayerGoods(int32_t type, int32_t value, int32_t max, bool doNotUpdateHUD, const void *method) {
    if (value > 0 && (type == 1 || type == 3))
        value = scalePositiveInt(value, atomic_load_explicit(&economy.moneyRate, memory_order_acquire));
    origAddPlayerGoods(type, value, max, doNotUpdateHUD, method);
}

static void detourJungleAddPlayerGoods(int32_t type, int32_t value, int32_t max, bool doNotUpdateHUD, const void *method) {
    // Only scale positive Jungle Gold (type == 1); JungleChiefFlame (2), Bei (3), and negative spend calls pass through.
    // The game enforces the total cap internally via ContentsRestrictUtil(1000), so do not clamp the delta against `max`.
    if (value > 0 && type == 1)
        value = scalePositiveInt(value, atomic_load_explicit(&economy.moneyRate, memory_order_acquire));
    origJungleAddPlayerGoods(type, value, max, doNotUpdateHUD, method);
}

static Object *daveEconDataManagerInstance(void) {
    if (!daveEconDataManagerClass || !engine.class_get_parent) return NULL;
    Class *parent = engine.class_get_parent(daveEconDataManagerClass);
    if (!parent || !engine.field_static_get_value) return NULL;
    static const char *const names[] = {"instance", "_instance", "m_Instance", "s_Instance", "Instance", NULL};
    for (int i = 0; names[i]; ++i) {
        Field *f = engine.class_get_field_from_name(parent, names[i]);
        if (f) {
            Object *inst = NULL;
            engine.field_static_get_value(f, &inst);
            if (inst) return inst;
        }
    }
    return NULL;
}

// Safety valve: only scale stackable non-unique items (IntegratedItem.ItemMaxStackCount@0x68 > 1,
// and DR.Items.ItemType != 8 when present).
static bool daveShouldScaleItem(int32_t itemID) {
    if (itemID <= 0 || !daveGetIntegratedItemFn) return false;
    Object *dm = daveEconDataManagerInstance();
    if (!dm) return false;
    void *integrated = daveGetIntegratedItemFn(dm, itemID, NULL);
    if (!integrated) return false;
    int32_t maxStack = 0;
    memcpy(&maxStack, (const uint8_t *)integrated + 0x68, sizeof(maxStack));
    if (maxStack <= 1) return false;
    if (daveEconDrItemsClass && daveEconItemDicOff && daveEconItemTypeOff && engine.object_get_class) {
        void *dict = NULL;
        memcpy(&dict, (const uint8_t *)dm + daveEconItemDicOff, sizeof(dict));
        if (dict) {
            void *arr = NULL;
            int32_t count = 0;
            memcpy(&arr, (const uint8_t *)dict + 0x18, sizeof(arr));
            memcpy(&count, (const uint8_t *)dict + 0x20, sizeof(count));
            if (arr && count > 0 && count <= 20000) {
                int32_t arrLen = 0;
                memcpy(&arrLen, (const uint8_t *)arr + 0x18, sizeof(arrLen));
                const uint8_t *base = (const uint8_t *)arr + 0x20;
                int seen = 0;
                for (int32_t i = 0; i < arrLen && seen < count; ++i) {
                    const uint8_t *e = base + (size_t)i * 24;
                    int32_t hc = 0, key = 0;
                    void *val = NULL;
                    memcpy(&hc, e, sizeof(hc));
                    if (hc < 0) continue;
                    memcpy(&key, e + 8, sizeof(key));
                    memcpy(&val, e + 16, sizeof(val));
                    if (!val) continue;
                    ++seen;
                    if (key == itemID) {
                        if (engine.object_get_class((Object *)val) == daveEconDrItemsClass) {
                            int32_t itype = 0;
                            memcpy(&itype, (const uint8_t *)val + daveEconItemTypeOff, sizeof(itype));
                            if (itype == 8) return false;
                        }
                        break;
                    }
                }
            }
        }
    }
    return true;
}

static bool daveIsAddInvDeniedCaller(uintptr_t off) {
    if (off >= 0x1f6c808u && off < 0x1f6cbbcu) return true; // LootBox.SaveGatheringLoots
    if (off >= 0x1f6e840u && off < 0x1f6ec10u) return true; // LootBox.SaveGatheringLootsJungle
    if (off >= 0x1f6d02cu && off < 0x1f6d340u) return true; // LootBox.SaveKeyItems
    if (off >= 0x18742ecu && off < 0x18752d4u) return true; // SaveData.MakeGunCraft
    if (off >= 0x1edfae4u && off < 0x1edfe14u) return true; // IdentifyItemPanel.<IdentifyingSequence>d__16.MoveNext
    if (off >= 0x1ca461cu && off < 0x1ca48fcu) return true; // SubEquipmentManager.EquipSubEquip
    if (off >= 0x2168588u && off < 0x2168770u) return true; // ScenarioManager.ChangeCostume_Impl
    if (off >= 0x200d058u && off < 0x200d394u) return true; // PlayerInfoSave.EquipDefaultCostume
    if (off >= 0x200d41cu && off < 0x200d584u) return true; // PlayerInfoSave.EquipJungleDefaultCostume
    if (off >= 0x186b2a0u && off < 0x186b884u) return true; // SaveData.SetInitialValues
    if (off >= 0x210c2a4u && off < 0x210c410u) return true; // PhoneAppController.ApplyTutorialDuffShopRestrict
    if (off >= 0x221d7d8u && off < 0x221d984u) return true; // BuffPotionResultPopup.OnOK
    if (off >= 0x221d984u && off < 0x221da68u) return true; // BuffPotionResultPopup.OnCancel
    if (off >= 0x1fe64b8u && off < 0x1fea200u) return true; // JungleLobbyOptions.*
    if (off >= 0x1fea348u && off < 0x1ff4d00u) return true; // LegacySROptions.*
    return false;
}

static int32_t daveLootBoxItemID(const void *itemData) {
    if (!itemData) return 0;
    int32_t itemID = 0;
    // Verified <TID>k__BackingField offset 0x10 across all DR.IItemBase implementors.
    memcpy(&itemID, (const uint8_t *)itemData + 0x10, sizeof(itemID));
    return itemID;
}

static bool daveIsLootBoxAddDeniedCaller(uintptr_t off) {
    if (off >= 0x1f6de04u && off < 0x1f6e840u) return true; // LootBox.RestoreFromIngame
    return false;
}

static void detourLootBoxAddImpl(void *self, void *itemData, int32_t count, int32_t bonusGrade, int32_t liftType, void *getTimes, bool bUpdateMissionCnt, const void *method) {
    if (!daveInEditorWrite && count > 0) {
        float rate = atomic_load_explicit(&economy.itemRate, memory_order_acquire);
        int32_t itemID = daveLootBoxItemID(itemData);
        if (rate > 1.0f && !daveIsLootBoxAddDeniedCaller(callerOffset(__builtin_return_address(0))) && daveShouldScaleItem(itemID)) {
            int32_t origCount = count;
            count = scalePositiveInt(count, rate);
            if (count != origCount)
                daveRecordPendingGetInfo(itemID, bonusGrade, liftType, origCount, count);
        }
    }
    origLootBoxAddImpl(self, itemData, count, bonusGrade, liftType, getTimes, bUpdateMissionCnt, method);
}

static void detourGetInfoShow(void *self, int32_t getID, int32_t bonusGrade, int32_t count, int32_t liftType, const void *method) {
    count = daveConsumePendingGetInfo(getID, bonusGrade, count, liftType);
    if (origGetInfoShow)
        origGetInfoShow(self, getID, bonusGrade, count, liftType, method);
}

static void detourIngredientsAdd(void *self, int32_t id, int32_t parentID, int32_t rank, int32_t grade, int32_t count, int32_t place, const void *method) {
    if (!daveInEditorWrite && count > 0) {
        // AddFromLootBox (bl 0x21bb314 -> ret 0x21bb318) converts LootBoxSlot entries whose
        // whole-item count was already scaled once in LootBox.Add_Impl before GetExchangeCount.
        if (callerOffset(__builtin_return_address(0)) != 0x21bb318u)
            count = scalePositiveInt(count, atomic_load_explicit(&economy.itemRate, memory_order_acquire));
    }
    origIngredientsAdd(self, id, parentID, rank, grade, count, place, method);
}

static void detourJungleIngredientsAdd(void *self, int32_t id, int32_t parentID, int32_t rank, int32_t grade, int32_t count, const void *method) {
    if (!daveInEditorWrite && count > 0) {
        if (!daveShouldSkipJungleIngredientsCaller(callerOffset(__builtin_return_address(0))))
            count = scalePositiveInt(count, atomic_load_explicit(&economy.itemRate, memory_order_acquire));
    }
    origJungleIngredientsAdd(self, id, parentID, rank, grade, count, method);
}

static int32_t detourFishFarmGetCurDensity(void *self, const void *method) {
    if (atomic_load_explicit(&economy.fishFarmIgnoreDensity, memory_order_acquire)) {
        // Density-cap enforcement callers only; keep UI display (get_DensityRate at 0x019af500) real.
        uintptr_t caller = callerOffset(__builtin_return_address(0));
        if (caller == 0x01872accu || caller == 0x019ae734u)
            return 0;
    }
    return origFishFarmGetCurDensity(self, method);
}

static void detourMVInventoryUpsert(void *self, int32_t itemID, int32_t delta, const void *method) {
    if (!daveInEditorWrite && delta > 0)
        delta = scalePositiveInt(delta, atomic_load_explicit(&economy.itemRate, memory_order_acquire));
    origMVInventoryUpsert(self, itemID, delta, method);
}

static void detourAddInventoryItemSaveData(void *self, int32_t itemID, int32_t count, void *onAdded, const void *method) {
    if (!daveInEditorWrite && count > 0) {
        float rate = atomic_load_explicit(&economy.itemRate, memory_order_acquire);
        if (rate > 1.0f && !daveIsAddInvDeniedCaller(callerOffset(__builtin_return_address(0))) && daveShouldScaleItem(itemID))
            count = scalePositiveInt(count, rate);
    }
    origAddInventoryItemSaveData(self, itemID, count, onAdded, method);
}

static int32_t detourIngredientsDecreaseGrade(void *self, int32_t id, int32_t grade, int32_t count, bool save, const void *method) {
    if (atomic_load_explicit(&economy.noConsume, memory_order_acquire) && count > 0) {
        // Strict allowlist: <>c__DisplayClass29_0.<AddMenu>b__0 (0x220e648 -> ret 0x220e64c).
        // Excludes IngredientsDetailSellMiddle.Sell (0x2231128) and all unknown callers.
        if (callerOffset(__builtin_return_address(0)) == 0x220e64cu)
            return count;
    }
    return origIngredientsDecreaseGrade(self, id, grade, count, save, method);
}

static int32_t detourIngredientsDecrease(void *self, int32_t id, int32_t count, bool save, const void *method) {
    if (atomic_load_explicit(&economy.noConsume, memory_order_acquire) && count > 0) {
        // Strict allowlist excluding SellAll_DredgeIngredient (0xffa328) and Dredge_RottenNotiPop (0x1eb6ad4).
        switch (callerOffset(__builtin_return_address(0))) {
        case 0xe48348u:  // BuffPotionPanel.OnCraftComplete
        case 0xedbbc4u:  // MomoFriendshipPanel.SuccessFeeding
        case 0x206624cu: // MissionData.SettlementToCurrentTask
        case 0x206c2c8u: // MissionHandlerAdaptee.DeliverMissionConditionTarget
        case 0x206c578u: // MissionHandlerAdaptee.TakeConditionTargetNowCount
        case 0x206c8c8u: // MissionHandlerAdaptee.TakeSavedConditionTarget
        case 0x222bef8u: // CookingStudyStartPanel.<OnStartStudy>b__15_0
            return count;
        default:
            break;
        }
    }
    return origIngredientsDecrease(self, id, count, save, method);
}

static void detourRemoveInventoryItemVoid(void *self, int32_t itemID, int32_t count, const void *method) {
    if (atomic_load_explicit(&economy.noConsume, memory_order_acquire) && count > 0) {
        // Strict allowlist: SaveData.MakeGunAndSave (0x1874150 -> ret 0x1874154).
        // Excludes CobraShopInventoryScroll.OnPressedLootSellButton (0x1ec4dfc) and all unknown callers.
        if (callerOffset(__builtin_return_address(0)) == 0x1874154u)
            return;
    }
    origRemoveInventoryItemVoid(self, itemID, count, method);
}

static int32_t detourRemoveInventoryItemInt(void *self, int32_t itemID, int32_t count, const void *method) {
    if (atomic_load_explicit(&economy.noConsume, memory_order_acquire) && count > 0) {
        // Strict allowlist excluding MVBlacksmithBuySellPopupController.RemoveItems (0x1ddfbb0).
        switch (callerOffset(__builtin_return_address(0))) {
        case 0x1939c38u: // <>c.<TryPurchase>b__15_1
        case 0x1be60f8u: // SubHelperHandler.TryStartBatteryRecharge
        case 0x1eea2c0u: // LobbyInventoryScrollPanel.UseBuffPotionItem
        case 0x206c31cu: // MissionHandlerAdaptee.DeliverMissionConditionTarget
        case 0x206c5acu: // MissionHandlerAdaptee.TakeConditionTargetNowCount
        case 0x206c8fcu: // MissionHandlerAdaptee.TakeSavedConditionTarget
            return count;
        default:
            break;
        }
    }
    return origRemoveInventoryItemInt(self, itemID, count, method);
}

static void detourSNSAddLikeCount(void *self, int32_t count, const void *method) {
    // Only boost SNSInfoManager.AddLikeCount when called from SushiBarCustomer.EatFnished
    // (bl 0xef5388 -> ret 0xef538c) while perfectServiceResult is enabled.
    if (atomic_load_explicit(&economy.perfectService, memory_order_acquire) &&
        count > 0 && count < 999999 &&
        callerOffset(__builtin_return_address(0)) == 0xef538cu) {
        count += 1;
    }
    origSNSAddLikeCount(self, count, method);
}

// Each stub slot holds 4 copied position-independent prologue instructions
// plus ldr x16, #8; br x16; .quad (target + 16).
__attribute__((aligned(16384), used))
static uint8_t daveTrampolinePool[16384];
static unsigned daveTrampolineUsed;

static bool protectPage(uintptr_t addr, size_t len, vm_prot_t prot, vm_prot_t *prev) {
    mach_vm_address_t page = addr & ~(mach_vm_address_t)(vm_page_size - 1);
    mach_vm_address_t end = (addr + len + vm_page_size - 1) & ~(mach_vm_address_t)(vm_page_size - 1);
    mach_vm_size_t span = end - page;
    vm_region_basic_info_data_64_t info;
    mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t obj = MACH_PORT_NULL;
    mach_vm_address_t base = page;
    mach_vm_size_t bytes = 0;
    kern_return_t kr = mach_vm_region(mach_task_self(), &base, &bytes, VM_REGION_BASIC_INFO_64,
                                      (vm_region_info_t)&info, &count, &obj);
    if (obj != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), obj);
    if (kr != KERN_SUCCESS || base > page || page + span > base + bytes) return false;
    if (prev) *prev = info.protection;
    return mach_vm_protect(mach_task_self(), page, span, FALSE, prot) == KERN_SUCCESS;
}

static bool installDetour(const struct mach_header_64 *h, const uint8_t *il2cppText, unsigned long il2cppSize,
                          uint32_t offset, const uint32_t expected[4], void *replacement, void **trampolineOut) {
    uintptr_t target = (uintptr_t)h + offset;
    if (target < (uintptr_t)il2cppText || target - (uintptr_t)il2cppText > il2cppSize - 16) return false;
    const uint32_t *words = (const uint32_t *)target;
    for (int i = 0; i < 4; ++i) if (words[i] != expected[i]) return false;
    if (daveTrampolineUsed + 32 > sizeof(daveTrampolinePool)) return false;

    uint8_t *slot = daveTrampolinePool + daveTrampolineUsed;
    vm_prot_t stubPrev = VM_PROT_READ;
    if (!protectPage((uintptr_t)slot, 32, VM_PROT_READ | VM_PROT_WRITE, &stubPrev)) return false;
    uint32_t *sw = (uint32_t *)slot;
    for (int i = 0; i < 4; ++i) sw[i] = expected[i];
    sw[4] = 0x58000050u; // ldr x16, #8
    sw[5] = 0xd61f0200u; // br x16
    uint64_t resume = (uint64_t)(target + 16);
    memcpy(sw + 6, &resume, sizeof(resume));
    sys_icache_invalidate(slot, 32);
    if (!protectPage((uintptr_t)slot, 32, VM_PROT_READ | VM_PROT_EXECUTE, NULL)) return false;

    vm_prot_t prev = VM_PROT_READ | VM_PROT_EXECUTE;
    *trampolineOut = slot;
    if (!protectPage(target, 16, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY, &prev)) { *trampolineOut = NULL; return false; }
    if (prev != (VM_PROT_READ | VM_PROT_EXECUTE)) {
        (void)protectPage(target, 16, prev, NULL);
        return false;
    }
    uint32_t *tw = (uint32_t *)target;
    tw[0] = 0x58000050u; // ldr x16, #8
    tw[1] = 0xd61f0200u; // br x16
    uint64_t dest = (uint64_t)(uintptr_t)replacement;
    memcpy(tw + 2, &dest, sizeof(dest));
    sys_icache_invalidate(tw, 16);
    if (!protectPage(target, 16, prev, NULL)) {
        for (int i = 0; i < 4; ++i) tw[i] = expected[i];
        sys_icache_invalidate(tw, 16);
        (void)protectPage(target, 16, prev, NULL);
        return false;
    }
    daveTrampolineUsed += 32;
    *trampolineOut = slot;
    return true;
}

static const struct mach_header_64 *findVerifiedGameAssembly(void) {
    static const uint8_t uuid[] = {0x4a,0x8f,0x68,0x5d,0x78,0xed,0x3f,0x9f,0x9d,0x02,0xca,0x6f,0x98,0x23,0xa2,0xac};
    for (uint32_t i = 0; i < _dyld_image_count(); ++i) {
        const struct mach_header_64 *h = (const void *)_dyld_get_image_header(i);
        const char *path = _dyld_get_image_name(i);
        const char *name = path ? strrchr(path, '/') : NULL;
        if (!h || !name || strcmp(name, "/GameAssembly.dylib") ||
            h->magic != MH_MAGIC_64 || h->filetype != MH_DYLIB || h->cputype != CPU_TYPE_ARM64) continue;
        const uint8_t *p = (const uint8_t *)(h + 1), *end = p + h->sizeofcmds;
        for (uint32_t j = 0; j < h->ncmds; ++j) {
            const struct load_command *lc = (const void *)p;
            if ((size_t)(end - p) < sizeof(*lc) || lc->cmdsize < sizeof(*lc) || lc->cmdsize > (size_t)(end - p)) return NULL;
            if (lc->cmd == LC_UUID && lc->cmdsize == sizeof(struct uuid_command) &&
                !memcmp(((const struct uuid_command *)lc)->uuid, uuid, sizeof(uuid)))
                return h;
            p += lc->cmdsize;
        }
        return NULL;
    }
    return NULL;
}

static void bindEconomy(const Image *game) {
    (void)game;
    const struct mach_header_64 *h = findVerifiedGameAssembly();
    if (!h) return;
    unsigned long size = 0;
    const uint8_t *text = getsectiondata(h, "__TEXT", "il2cpp", &size);
    if (!text || size < 16) return;
    daveGameBase = (uintptr_t)h;

    static const uint32_t addGoodsPrologue[4] = {0xd10283ffu, 0xa9065ff8u, 0xa90757f6u, 0xa9084ff4u};
    static const uint32_t jungleGoodsPrologue[4] = {0xa9bc5ff8u, 0xa90157f6u, 0xa9024ff4u, 0xa9037bfdu};
    daveGetIntegratedItemFn = (DataManagerGetIntegratedItemFn)(daveGameBase + 0x1c7e150u);
    daveEconDataManagerClass = engine.class_from_name(game, "", "DataManager");
    daveEconDrItemsClass = engine.class_from_name(game, "DR", "Items");
    if (daveEconDataManagerClass && engine.class_get_field_from_name && engine.field_get_offset) {
        Field *f = engine.class_get_field_from_name(daveEconDataManagerClass, "ItemBaseDataDic");
        if (f) daveEconItemDicOff = engine.field_get_offset(f);
    }
    if (daveEconDrItemsClass && engine.class_get_field_from_name && engine.field_get_offset) {
        Field *ft = engine.class_get_field_from_name(daveEconDrItemsClass, "<ItemType>k__BackingField");
        if (ft) daveEconItemTypeOff = engine.field_get_offset(ft);
    }

    static const uint32_t ingAddPrologue[4] = {0xd10183ffu, 0xa90167fau, 0xa9025ff8u, 0xa90357f6u};
    static const uint32_t jungleIngAddPrologue[4] = {0xd10183ffu, 0xa90167fau, 0xa9025ff8u, 0xa90357f6u};
    static const uint32_t fishFarmDensityPrologue[4] = {0xa9bb67fau, 0xa9015ff8u, 0xa90257f6u, 0xa9034ff4u};
    static const uint32_t lootBoxAddImplPrologue[4] = {0xd104c3ffu, 0x6d0b2bebu, 0x6d0c23e9u, 0xa90d6ffcu};
    static const uint32_t getInfoShowPrologue[4] = {0xa9bb67fau, 0xa9015ff8u, 0xa90257f6u, 0xa9034ff4u};
    static const uint32_t mvUpsertPrologue[4] = {0xd10143ffu, 0xa9015ff8u, 0xa90257f6u, 0xa9034ff4u};
    static const uint32_t addInvPrologue[4] = {0xd10343ffu, 0xa9076ffcu, 0xa90867fau, 0xa9095ff8u};
    static const uint32_t ingDecGradePrologue[4] = {0xd10183ffu, 0xa90167fau, 0xa9025ff8u, 0xa90357f6u};
    static const uint32_t ingDecPrologue[4] = {0xd10143ffu, 0xa9015ff8u, 0xa90257f6u, 0xa9034ff4u};
    static const uint32_t remInvVoidPrologue[4] = {0xd101c3ffu, 0xa90457f6u, 0xa9054ff4u, 0xa9067bfdu};
    static const uint32_t remInvIntPrologue[4] = {0xd10343ffu, 0xa9076ffcu, 0xa90867fau, 0xa9095ff8u};
    static const uint32_t snsAddLikePrologue[4] = {0xd10283ffu, 0xa9046ffcu, 0xa90567fau, 0xa9065ff8u};

    bool g1 = installDetour(h, text, size, 0x1caeed8u, addGoodsPrologue, (void *)detourAddPlayerGoods, (void **)&origAddPlayerGoods);
    bool g2 = installDetour(h, text, size, 0x15a86dcu, jungleGoodsPrologue, (void *)detourJungleAddPlayerGoods, (void **)&origJungleAddPlayerGoods);
    economy.moneyHooked = g1 && g2;
    bool i1 = installDetour(h, text, size, 0x21bb338u, ingAddPrologue, (void *)detourIngredientsAdd, (void **)&origIngredientsAdd);
    bool i2 = installDetour(h, text, size, 0x1f67470u, lootBoxAddImplPrologue, (void *)detourLootBoxAddImpl, (void **)&origLootBoxAddImpl);
    bool i3 = installDetour(h, text, size, 0x186b884u, addInvPrologue, (void *)detourAddInventoryItemSaveData, (void **)&origAddInventoryItemSaveData);
    bool i4 = installDetour(h, text, size, 0x1c07fe4u, mvUpsertPrologue, (void *)detourMVInventoryUpsert, (void **)&origMVInventoryUpsert);
    economy.fishFarmDensityHooked = installDetour(h, text, size, 0x019ae900u, fishFarmDensityPrologue, (void *)detourFishFarmGetCurDensity, (void **)&origFishFarmGetCurDensity) && origFishFarmGetCurDensity != NULL;
    // Hook JDLC.JungleIngredientStorage.Add/5 only when its IL2CPP MethodInfo pointer matches 0x16a003c.
    bool i6 = false;
    Class *jIngCls = engine.class_from_name(game, "JDLC", "JungleIngredientStorage");
    if (jIngCls && engine.class_get_methods && engine.method_get_name && engine.method_get_param_count) {
        uintptr_t expectedPtr = daveGameBase + 0x16a003cu;
        void *cursor = NULL;
        const Method *m;
        while ((m = engine.class_get_methods(jIngCls, &cursor))) {
            if (strcmp(engine.method_get_name(m), "Add") == 0 && engine.method_get_param_count(m) == 5) {
                uintptr_t methodPtr = 0;
                memcpy(&methodPtr, m, sizeof(methodPtr));
                if (methodPtr == expectedPtr) {
                    i6 = installDetour(h, text, size, 0x16a003cu, jungleIngAddPrologue, (void *)detourJungleIngredientsAdd, (void **)&origJungleIngredientsAdd);
                }
                break;
            }
        }
    }
    economy.itemHooked = i1 && i2 && i3 && i4 && i6;
    bool d1 = installDetour(h, text, size, 0x21bbc20u, ingDecGradePrologue, (void *)detourIngredientsDecreaseGrade, (void **)&origIngredientsDecreaseGrade);
    bool d2 = installDetour(h, text, size, 0x21bbd94u, ingDecPrologue, (void *)detourIngredientsDecrease, (void **)&origIngredientsDecrease);
    bool d3 = installDetour(h, text, size, 0x187569cu, remInvVoidPrologue, (void *)detourRemoveInventoryItemVoid, (void **)&origRemoveInventoryItemVoid);
    bool d4 = installDetour(h, text, size, 0x1878af4u, remInvIntPrologue, (void *)detourRemoveInventoryItemInt, (void **)&origRemoveInventoryItemInt);
    economy.noConsumeHooked = d1 && d2 && d3 && d4;
    economy.likeHooked = installDetour(h, text, size, 0x21535a0u, snsAddLikePrologue, (void *)detourSNSAddLikeCount, (void **)&origSNSAddLikeCount);
    // Hook GetInfoPanelUI.ShowGetInfoAnimaiton/4 only when its IL2CPP MethodInfo pointer matches 0x1dd1f10.
    Class *getInfoCls = engine.class_from_name(game, "", "GetInfoPanelUI");
    if (getInfoCls && engine.class_get_methods && engine.method_get_name && engine.method_get_param_count) {
        uintptr_t expectedPtr = daveGameBase + 0x1dd1f10u;
        void *cursor = NULL;
        const Method *m;
        while ((m = engine.class_get_methods(getInfoCls, &cursor))) {
            if (strcmp(engine.method_get_name(m), "ShowGetInfoAnimaiton") == 0 && engine.method_get_param_count(m) == 4) {
                uintptr_t methodPtr = 0;
                memcpy(&methodPtr, m, sizeof(methodPtr));
                if (methodPtr == expectedPtr)
                    (void)installDetour(h, text, size, 0x1dd1f10u, getInfoShowPrologue, (void *)detourGetInfoShow, (void **)&origGetInfoShow);
                break;
            }
        }
    }
}
#else
static void bindEconomy(const Image *game) { (void)game; }
#endif

static void readEconomy(Scene *s, DaveFrame *f) {
    (void)s;
    if (f->profile != economy.profile) {
        resetEconomy();
        economy.profile = f->profile;
    }
    if (economy.moneyHooked)
        daveRecord(f, MONEY_MULT, atomic_load_explicit(&economy.moneyRate, memory_order_acquire));
    if (economy.itemHooked)
        daveRecord(f, ITEM_MULT, atomic_load_explicit(&economy.itemRate, memory_order_acquire));
    if (economy.noConsumeHooked)
        f->supported |= DAVE_NO_CONSUME;
    if (f->region == RESTAURANT && ruleReady(DAVE_PERFECT_SERVICE))
        f->supported |= DAVE_PERFECT_SERVICE;
}

static bool editEconomy(DaveMetric key, float value) {
    if (key == MONEY_MULT && economy.moneyHooked) {
        atomic_store_explicit(&economy.moneyRate, value, memory_order_release);
        return true;
    }
    if (key == ITEM_MULT && economy.itemHooked) {
        atomic_store_explicit(&economy.itemRate, value, memory_order_release);
        return true;
    }
    return false;
}

static bool applyEconomy(Scene *s, DaveFrame f, DaveFlags mask) {
    (void)s;
    atomic_store_explicit(&economy.noConsume, economy.noConsumeHooked && (mask & DAVE_NO_CONSUME) != 0, memory_order_release);
    atomic_store_explicit(&economy.perfectService, f.region == RESTAURANT && ruleReady(DAVE_PERFECT_SERVICE) && (mask & DAVE_PERFECT_SERVICE) != 0, memory_order_release);
    return true;
}
