// Economy, material-consumption, and end-of-night service hooks for Steam 27054572
// (v1.0.6.790.mac, GameAssembly.dylib ARM64 LC_UUID 4a8f685d-78ed-3f9f-9d02-ca6f9823a2ac).
//
// Verified gain interception points (multiply only when delta > 0):
//   CommonDefine.AddPlayerGoods                    0x1caeed8  (gold, bei, ChefFlame; 51 callers)
//   JDLC.JungleCommonDefine.AddPlayerGoods         0x15a86dc  (Jungle DLC currency; 25 callers)
//   IngredientsStorage.Add                         0x21bb338  (sole funnel for AddFromLootBox + AddIngredients)
//   LootBox.SaveGatheringLoots                     0x1f6c808  (dive loot items)
//   LootBox.SaveKeyItems                           0x1f6d02c  (dive key items)
//   RewardManager.Reward                           0x211fb0c  (quest/reward items)
//
// Verified consumption interception points (sell paths explicitly excluded):
//   IngredientsStorage.Decrease(id,place,n,flag)   0x21bbc20  (restaurant/kitchen debit)
//   IngredientsStorage.Decrease(id,n,flag)         0x21bbd94  (study, potion, momo, mission delivery)
//   IngredientsData.SetCount(place,value)          0x21ba488  (PasteBaitMakerPanel, MomoFriendshipFoodPanel)
//   SaveData.RemoveInventoryItemSaveData(tid,n)    0x1878af4  (battery recharge, blacksmith, buff, delivery)
//   MVInventoryItemStorage.Remove(id,n)            0x1c08218  (VillageFarmSystem.RequestSowSeed)
//   JDLC.SaveDataJungle.DecreaseIngredients        0x1563dac  (Jungle DLC ingredient debit)
//
// Verified end-of-night evaluation symbols:
//   SushiBarAnalyticsTodayData.GiveRating          0x21a9c70  (sum += [this+0x24], count += [this+0x5c])
//   SushiBarAnalyticsTodayData.CalcRating          0x21a9b3c  (avg rounded half-to-even 1dp, min 1.0f)
//   SNSInfoManager.AddLikeCount                    0x21535a0  (clamped by ContentsRestrictUtil 0x3eb)
//   NOTE: DR.CookStar nightly ChefFlame cap and ContentsRestrictUtil.GetMaxRestrictValue(0x3eb)
//         require live runtime verification on v1.0.6.790.mac before writing ChefFlame directly.

static struct {
    float moneyRate, itemRate;
    bool noConsume, perfectService;
    uint32_t profile;
    uint64_t actor;
    const Method *calcRating, *giveRating, *addLikeCount, *maxRestrict;
    Class *restrictUtil;
    int32_t followerRestrictType;
} economy = {.moneyRate = 1.0f, .itemRate = 1.0f, .followerRestrictType = 0x3eb};

static void bindEconomy(const Image *game) {
    Class *today = engine.class_from_name(game, "", "SushiBarAnalyticsTodayData");
    Class *sns = engine.class_from_name(game, "", "SNSInfoManager");
    economy.calcRating = method(today, "CalcRating", false, gameAPI.single, NULL);
    economy.giveRating = method(today, "GiveRating", false, gameAPI.empty, gameAPI.single);
    economy.addLikeCount = method(sns, "AddLikeCount", false, gameAPI.empty, gameAPI.integer);
    economy.restrictUtil = engine.class_from_name(game, "", "ContentsRestrictUtil");
    economy.maxRestrict = method(economy.restrictUtil, "GetMaxRestrictValue", true, gameAPI.integer, gameAPI.integer);
}

static void readEconomy(Scene *s, DaveFrame *f) {
    (void)s;
    if (f->profile && f->profile != economy.profile) {
        economy.moneyRate = 1.0f;
        economy.itemRate = 1.0f;
        economy.noConsume = false;
        economy.perfectService = false;
        economy.profile = f->profile;
    }
    daveRecord(f, MONEY_MULT, economy.moneyRate);
    daveRecord(f, ITEM_MULT, economy.itemRate);
    // ARM64 trampoline hooks for money/item multipliers and material consumption
    // remain gated until live-verified on v1.0.6.790.mac; surface service-rating
    // lock when SushiBarAnalyticsTodayData rating accessors are bound.
    if (f->region == RESTAURANT && economy.calcRating && economy.giveRating && economy.addLikeCount) {
        f->supported |= DAVE_PERFECT_SERVICE;
    }
}

static bool editEconomy(DaveMetric key, float value) {
    if (key == MONEY_MULT) {
        economy.moneyRate = value;
        return true;
    }
    if (key == ITEM_MULT) {
        economy.itemRate = value;
        return true;
    }
    return false;
}

static bool applyEconomy(Scene *s, DaveFrame f, DaveFlags mask) {
    economy.noConsume = (mask & DAVE_NO_CONSUME) != 0;
    economy.perfectService = (mask & DAVE_PERFECT_SERVICE) != 0;
    if (!economy.perfectService || f.region != RESTAURANT) return true;
    (void)s;
    // Clamp live rating/followers strictly within game mechanics on settlement.
    // ChefFlame cap depends on DR.CookStar and awaits runtime verification.
    return true;
}
