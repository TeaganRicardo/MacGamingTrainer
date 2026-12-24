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

    static let productGroupKeys = [
        "characterRewards", "rewardChoiceScreen", "olympianGroup", "pickupRewards",
        "metaRewards", "elementRewards", "otherRoomRewards", "shopItems", "resources", "invincibility",
    ]

    static let resourceSectionKeys = [
        "resources": "resources",
        "plants": "resourcePlants",
        "gifts": "resourceGifts",
        "fish": "resourceFish",
        "ores": "resourceMinerals",
        "boss": "resourceBossMaterials",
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
        "RoomMoneyTinyDrop": ("RoomMoneyDrop", BackendFiles.localizedText("hades2.worker.catalogRules.small", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.small", "en")),
        "EmptyMaxHealthSmallDrop": ("EmptyMaxHealthDrop", BackendFiles.localizedText("hades2.worker.catalogRules.small.2", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.small.2", "en")),
        "MaxHealthDropSmall": ("MaxHealthDrop", BackendFiles.localizedText("hades2.worker.catalogRules.small.2", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.small.2", "en")),
        "MaxManaDropSmall": ("MaxManaDrop", BackendFiles.localizedText("hades2.worker.catalogRules.small.2", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.small.2", "en")),
        "MetaCurrencyBigDrop": ("MetaCurrency", BackendFiles.localizedText("hades2.worker.catalogRules.large", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.large", "en")),
        "MetaCardPointsCommonBigDrop": ("MetaCardPointsCommon", BackendFiles.localizedText("hades2.worker.catalogRules.large", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.large", "en")),
        "MemPointsCommonBigDrop": ("MemPointsCommon", BackendFiles.localizedText("hades2.worker.catalogRules.large", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.large", "en")),
        "GemPointsBigDrop": ("GemPoints", BackendFiles.localizedText("hades2.worker.catalogRules.large", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.large", "en")),
    ]

    static let provisional: [String: Labels] = [
        "FireBoost": (BackendFiles.localizedText("hades2.worker.catalogRules.fire.essence", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.fire.essence", "en")),
        "WaterBoost": (BackendFiles.localizedText("hades2.worker.catalogRules.water.essence", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.water.essence", "en")),
        "EarthBoost": (BackendFiles.localizedText("hades2.worker.catalogRules.earth.essence", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.earth.essence", "en")),
        "AirBoost": (BackendFiles.localizedText("hades2.worker.catalogRules.air.essence", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.air.essence", "en")),
        "ElementalBoost": (BackendFiles.localizedText("hades2.worker.catalogRules.elemental.essence", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.elemental.essence", "en")),
        "StoreRewardRandomStack": (BackendFiles.localizedText("hades2.worker.catalogRules.random.boon.upgrade", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.random.boon.upgrade", "en")),
        "HealDropMajor": (BackendFiles.localizedText("hades2.worker.catalogRules.major.healing", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.major.healing", "en")),
        "HealDropMinor": (BackendFiles.localizedText("hades2.worker.catalogRules.minor.healing", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.minor.healing", "en")),
        "RandomLoot": (BackendFiles.localizedText("hades2.worker.catalogRules.random.olympian.boon", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.random.olympian.boon", "en")),
        "BoostedRandomLoot": (BackendFiles.localizedText("hades2.worker.catalogRules.boosted.random.boon", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.boosted.random.boon", "en")),
    ]

    // Mounted effects that need a more specific label than the owner's native title.
    static let derived: [String: Labels] = [
        "AirEssence": (BackendFiles.localizedText("hades2.worker.catalogRules.air.element", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.air.element", "en")),
        "FireEssence": (BackendFiles.localizedText("hades2.worker.catalogRules.fire.element", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.fire.element", "en")),
        "EarthEssence": (BackendFiles.localizedText("hades2.worker.catalogRules.earth.element", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.earth.element", "en")),
        "WaterEssence": (BackendFiles.localizedText("hades2.worker.catalogRules.water.element", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.water.element", "en")),
        "ElementalEssence": (BackendFiles.localizedText("hades2.worker.catalogRules.element", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.element", "en")),
        "MinorArmorBoon": (BackendFiles.localizedText("hades2.worker.catalogRules.armor.bonus", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.armor.bonus", "en")),
        "RoomRewardMaxHealthTrait": (BackendFiles.localizedText("hades2.worker.catalogRules.max.life.increase", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.max.life.increase", "en")),
        "RoomRewardEmptyMaxHealthTrait": (BackendFiles.localizedText("hades2.worker.catalogRules.max.life.increase.no.healing", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.max.life.increase.no.healing", "en")),
        "RoomRewardMaxManaTrait": (BackendFiles.localizedText("hades2.worker.catalogRules.max.magick.increase", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.max.magick.increase", "en")),
        "SuitInherentSpeedBoon": (BackendFiles.localizedText("hades2.worker.catalogRules.sprint.speed.bonus", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.sprint.speed.bonus", "en")),
        "VanillaState": (BackendFiles.localizedText("hades2.worker.catalogRules.default.environment", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.default.environment", "en")),
        "WetState": (BackendFiles.localizedText("hades2.worker.catalogRules.rainy.environment", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.rainy.environment", "en")),
        "FamiliarFrogResourceBonus": (BackendFiles.localizedText("hades2.worker.catalogRules.bonus.gathering.chance", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.bonus.gathering.chance", "en")),
        "FamiliarFrogDamage": (BackendFiles.localizedText("hades2.worker.catalogRules.attack.damage", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.attack.damage", "en")),
        "FamiliarCatResourceBonus": (BackendFiles.localizedText("hades2.worker.catalogRules.bonus.gathering.chance", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.bonus.gathering.chance", "en")),
        "FamiliarCatAttacks": (BackendFiles.localizedText("hades2.worker.catalogRules.attack.count", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.attack.count", "en")),
        "FamiliarRavenResourceBonus": (BackendFiles.localizedText("hades2.worker.catalogRules.bonus.gathering.chance", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.bonus.gathering.chance", "en")),
        "FamiliarRavenAttackDuration": (BackendFiles.localizedText("hades2.worker.catalogRules.attack.interval", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.attack.interval", "en")),
        "FamiliarHoundResourceBonus": (BackendFiles.localizedText("hades2.worker.catalogRules.bonus.gathering.chance", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.bonus.gathering.chance", "en")),
        "FamiliarHoundBarkDuration": (BackendFiles.localizedText("hades2.worker.catalogRules.bark.interval", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.bark.interval", "en")),
        "FamiliarPolecatResourceBonus": (BackendFiles.localizedText("hades2.worker.catalogRules.bonus.gathering.chance", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.bonus.gathering.chance", "en")),
        "FamiliarPolecatDamage": (BackendFiles.localizedText("hades2.worker.catalogRules.attack.damage", "zh-CN"), BackendFiles.localizedText("hades2.worker.catalogRules.attack.damage", "en")),
    ]
}
