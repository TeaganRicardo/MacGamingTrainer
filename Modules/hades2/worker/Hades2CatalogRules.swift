/// The resident supplies routing identities and live values. These are the Trainer's
/// product terms and aliases, never an alternate source of installed descriptions.
enum Hades2CatalogRules {
    typealias Labels = (zh: String, en: String)

    static let hammer = "WeaponUpgradeChoiceMenu_Title"
    static let talent = "TalentScreenMenu_Title"
    static let echoPrevious = "EchoChoiceMenu_LastRun"
    static let managed: Set<String> = [
        "arcana", "biomeState", "familiar", "keepsake", "managedObserved",
        "standaloneEffect", "storeTrait", "weaponBase", "weaponAspect",
    ]

    static let systems: [String: String] = [
        "arcana": "CardPlural",
        "keepsake": "Keepsakes",
        "familiar": "FamiliarPlural",
        "weaponAspect": "Aspect",
        "biomeState": "Biome",
    ]

    static let facilities: [String: String] = [
        "well": "WellShop",
        "shrine": "SurfaceShop",
        "purging": "SellTraitShop",
        "trove": "ChallengeSwitch",
        "sigil": "PerfectClearChallengeSwitch",
        "monument": "EliteChallengeSwitch",
    ]

    static let categoryTitles: [String: String] = [
        "卡戎之井": "WellShop_Title",
    ]

    static let englishGroups: [String: String] = [
        "角色奖励": "Character Rewards",
        "奖励选择界面": "Reward Choice",
        "奥林匹斯诸神": "Olympians",
        "资源与常规掉落": "Resources & Standard Drops",
        "局外资源奖励": "Meta Resources",
        "元素奖励": "Element Rewards",
        "其他房间奖励": "Other Room Rewards",
        "商店商品": "Shop Items",
        "资源": "Resources",
        "无敌模式": "Invincibility",
    ]

    static let resourceSections: [String: Labels] = [
        "resources": ("资源", "Resources"),
        "plants": ("植物与种子", "Plants & Seeds"),
        "gifts": ("赠礼", "Gifts"),
        "fish": ("鱼类", "Fish"),
        "ores": ("矿物", "Minerals"),
        "boss": ("首领素材", "Boss Materials"),
    ]

    // These two direct ids label characters. Only their linked ids describe the reward.
    static let preferLinked: Set<String> = ["SpellDrop", "TrialUpgrade"]
    static let linked: [String: String] = [
        "GiftDrop": "GiftPoints",
        "MetaCurrencyDrop": "MetaCurrency",
        "MetaCardPointsCommonDrop": "MetaCardPointsCommon",
        "MemPointsCommonDrop": "MemPointsCommon",
        "SpellDrop": "SpellDrop_Store",
        "TrialUpgrade": "UpgradeChoiceMenu_Chaos",
        "ArmorBoost": "ArmorBoost_Store",
        "RoomRewardHealDrop": "RoomRewardHealDrop_Store",
        "HealBigDrop": "RoomRewardBigHealDrop_Store",
        "OreFSilverDrop": "OreFSilver",
        "PlantFMolyDrop": "PlantFMoly",
        "PlantFNightshadeDrop": "PlantFNightshade",
        "PlantGLotusDrop": "PlantGLotus",
        "MetaFabricDrop": "MetaFabric",
        "TrashPointsDrop": "TrashPoints",
        "MixerFBossDrop": "MixerFBoss",
        "MixerGBossDrop": "MixerGBoss",
        "MixerHBossDrop": "MixerHBoss",
        "MixerIBossDrop": "MixerIBoss",
        "MixerNBossDrop": "MixerNBoss",
        "MixerOBossDrop": "MixerOBoss",
        "MixerPBossDrop": "MixerPBoss",
        "MixerQBossDrop": "MixerQBoss",
        "Mixer5CommonDrop": "Mixer5Common",
        "Mixer6CommonDrop": "Mixer6Common",
        "WeaponPointsRareDrop": "WeaponPointsRare",
        "CardUpgradePointsDrop": "CardUpgradePoints",
        "FamiliarPointsDrop": "FamiliarPoints",
        "CharonPointsDrop": "CharonPoints",
        "GemPointsDrop": "GemPoints",
        "DreamPointsDrop": "DreamPoints",
        "SeedMysteryDrop": "SeedMystery",
        "MixerMythicDrop": "MixerMythic",
        "WeaponUpgradeDrop": "WeaponUpgrade",
        "ShopHermesUpgrade": "HermesUpgrade_Store",
        "RerollDrop": "ReRollAlt",
    ]

    static let variants: [String: (base: String, zh: String, en: String)] = [
        "RoomMoneyTinyDrop": ("RoomMoneyDrop", "少量", "Small "),
        "EmptyMaxHealthSmallDrop": ("EmptyMaxHealthDrop", "小型", "Small "),
        "MaxHealthDropSmall": ("MaxHealthDrop", "小型", "Small "),
        "MaxManaDropSmall": ("MaxManaDrop", "小型", "Small "),
        "MetaCurrencyBigDrop": ("MetaCurrency", "大量", "Large "),
        "MetaCardPointsCommonBigDrop": ("MetaCardPointsCommon", "大量", "Large "),
        "MemPointsCommonBigDrop": ("MemPointsCommon", "大量", "Large "),
        "GemPointsBigDrop": ("GemPoints", "大量", "Large "),
    ]

    static let provisional: [String: Labels] = [
        "FireBoost": ("火元素精华", "Fire Essence"),
        "WaterBoost": ("水元素精华", "Water Essence"),
        "EarthBoost": ("土元素精华", "Earth Essence"),
        "AirBoost": ("风元素精华", "Air Essence"),
        "ElementalBoost": ("元素精华", "Elemental Essence"),
        "StoreRewardRandomStack": ("随机祝福强化", "Random Boon Upgrade"),
        "HealDropMajor": ("大型生命恢复", "Major Healing"),
        "HealDropMinor": ("少量治疗", "Minor Healing"),
        "RandomLoot": ("随机奥林匹斯祝福", "Random Olympian Boon"),
        "BoostedRandomLoot": ("强化随机祝福", "Boosted Random Boon"),
    ]

    // Mounted effects that need a more specific label than the owner's native title.
    static let derived: [String: Labels] = [
        "AirEssence": ("风元素", "Air Element"),
        "FireEssence": ("火元素", "Fire Element"),
        "EarthEssence": ("土元素", "Earth Element"),
        "WaterEssence": ("水元素", "Water Element"),
        "ElementalEssence": ("元素", "Element"),
        "MinorArmorBoon": ("护甲加成", "Armor Bonus"),
        "RoomRewardMaxHealthTrait": ("最大生命值增加", "Max Life Increase"),
        "RoomRewardEmptyMaxHealthTrait": ("最大生命值增加（不恢复生命）", "Max Life Increase (No Healing)"),
        "RoomRewardMaxManaTrait": ("最大魔力值增加", "Max Magick Increase"),
        "SuitInherentSpeedBoon": ("冲刺速度加成", "Sprint Speed Bonus"),
        "VanillaState": ("默认环境", "Default Environment"),
        "WetState": ("雨天环境", "Rainy Environment"),
        "FamiliarFrogResourceBonus": ("额外采集概率", "Bonus Gathering Chance"),
        "FamiliarFrogDamage": ("攻击伤害", "Attack Damage"),
        "FamiliarCatResourceBonus": ("额外采集概率", "Bonus Gathering Chance"),
        "FamiliarCatAttacks": ("攻击次数", "Attack Count"),
        "FamiliarRavenResourceBonus": ("额外采集概率", "Bonus Gathering Chance"),
        "FamiliarRavenAttackDuration": ("攻击间隔", "Attack Interval"),
        "FamiliarHoundResourceBonus": ("额外采集概率", "Bonus Gathering Chance"),
        "FamiliarHoundBarkDuration": ("吠叫间隔", "Bark Interval"),
        "FamiliarPolecatResourceBonus": ("额外采集概率", "Bonus Gathering Chance"),
        "FamiliarPolecatDamage": ("攻击伤害", "Attack Damage"),
    ]
}
