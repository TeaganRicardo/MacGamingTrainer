from . import localization
from .config import DISPLAY_NAME
from .terminology import TermClass, load_hades2_terminology

_SPECIAL_SOURCE_LOCALIZATION_IDS = {
    'Artemis': 'NPC_Artemis_Field_01',
    'Athena': 'NPC_Athena_01',
    'Dionysus': 'NPC_Dionysus_01',
    'Hades': 'NPC_Hades_01',
    'Arachne': 'NPC_Arachne_01',
    'Narcissus': 'NPC_Narcissus_01',
    'Echo': 'NPC_Echo_01',
    'Medea': 'NPC_Medea_01',
    'Circe': 'NPC_Circe_01',
    'Icarus': 'NPC_Icarus_01',
    'Nemesis': 'NPC_Nemesis_01',
    'Heracles': 'NPC_Heracles_01',
    'Charon': 'NPC_Charon_01',
    'Chaos': 'NPC_Chaos_01',
    'Selene': 'NPC_Selene_01',
}

_SELENE_TALENT_TITLE_ID = 'TalentScreenMenu_Title'
_HAMMER_TITLE_ID = 'WeaponUpgradeChoiceMenu_Title'
_ECHO_LAST_RUN_TITLE_ID = 'EchoChoiceMenu_LastRun'

_NATIVE_SYSTEM_SOURCE_TITLE_IDS = {
    'arcana': 'CardPlural',
    'keepsake': 'Keepsakes',
    'familiar': 'FamiliarPlural',
    'weaponAspect': 'Aspect',
    'biomeState': 'Biome',
}

_NATIVE_CHOICE_TITLE_IDS = {
    'Artemis': 'UpgradeChoiceMenu_Artemis',
    'Athena': 'UpgradeChoiceMenu_Athena',
    'Dionysus': 'UpgradeChoiceMenu_Dionysus',
    'Hades': 'UpgradeChoiceMenu_Hades',
    'Arachne': 'ArachneCostumeMenu_Title',
    'Narcissus': 'NarcissusGiftsMenu_Title',
    'Echo': 'EchoChoiceMenu_Title',
    'Medea': 'MedeaCurseMenu_Title',
    'Circe': 'CirceChoiceMenu_Title',
    'Icarus': 'IcarusChoiceMenu_Title',
    'Chaos': 'UpgradeChoiceMenu_Chaos',
    'Selene': 'SpellScreenMenu_Title',
}

_OLYMPIAN_BOON_TITLE_ID = 'Boon'
_CHARACTER_REWARD_CATEGORY = '角色奖励'
_CHARACTER_REWARD_CATEGORY_EN = 'Character Rewards'
_OLYMPIAN_GROUP_TITLE = '奥林匹斯诸神'
_OLYMPIAN_GROUP_TITLE_EN = 'Olympians'
_OFFICIAL_CATEGORY_TITLE_IDS = {
    '卡戎之井': 'WellShop_Title',
}
_PRODUCT_LABEL_EN_BY_ZH = {
    '角色奖励': _CHARACTER_REWARD_CATEGORY_EN,
    '奖励选择界面': 'Reward Choice',
    '奥林匹斯诸神': _OLYMPIAN_GROUP_TITLE_EN,
    '资源与常规掉落': 'Resources & Standard Drops',
    '局外资源奖励': 'Meta Resources',
    '元素奖励': 'Element Rewards',
    '其他房间奖励': 'Other Room Rewards',
    '商店商品': 'Shop Items',
    '资源': 'Resources',
    '无敌模式': 'Invincibility',
}

# Resource grouping identity originates in the live game/runtime. These pairs are
# Trainer-owned presentation fallbacks only when the current installed game does
# not provide a localized title for the native section identity.
_RESOURCE_SECTION_PRODUCT_LABELS = {
    'resources': ('资源', 'Resources'),
    'plants': ('植物与种子', 'Plants & Seeds'),
    'gifts': ('赠礼', 'Gifts'),
    'fish': ('鱼类', 'Fish'),
    'ores': ('矿物', 'Minerals'),
    'boss': ('首领素材', 'Boss Materials'),
}

# Supported-build snapshot mounted TraitData rows that do not
# have a sufficiently specific standalone native title. Values are Trainer
# Product Terms derived from the target build's effect data/descriptions. Arcana
# and Familiar entries are descriptors only; their native owner title is composed
# dynamically at presentation time.
_CURRENT_RUN_DERIVED_NAMES = {
    # Element essence traits are installed by the matching *Boost consumables.
    'AirEssence': ('风元素', 'Air Element'),
    'FireEssence': ('火元素', 'Fire Element'),
    'EarthEssence': ('土元素', 'Earth Element'),
    'WaterEssence': ('水元素', 'Water Element'),
    'ElementalEssence': ('元素', 'Element'),
    # Direct current-run state/effect traits.
    'MinorArmorBoon': ('护甲加成', 'Armor Bonus'),
    'RoomRewardMaxHealthTrait': ('最大生命值增加', 'Max Life Increase'),
    'RoomRewardEmptyMaxHealthTrait': ('最大生命值增加（不恢复生命）', 'Max Life Increase (No Healing)'),
    'RoomRewardMaxManaTrait': ('最大魔力值增加', 'Max Magick Increase'),
    'SuitInherentSpeedBoon': ('冲刺速度加成', 'Sprint Speed Bonus'),
    'VanillaState': ('默认环境', 'Default Environment'),
    'WetState': ('雨天环境', 'Rainy Environment'),
    # Hidden Familiar upgrade traits; descriptors follow target FamiliarData fields.
    # The native Familiar owner name is resolved dynamically and composed at
    # presentation time.
    'FamiliarFrogResourceBonus': ('额外采集概率', 'Bonus Gathering Chance'),
    'FamiliarFrogDamage': ('攻击伤害', 'Attack Damage'),
    'FamiliarCatResourceBonus': ('额外采集概率', 'Bonus Gathering Chance'),
    'FamiliarCatAttacks': ('攻击次数', 'Attack Count'),
    'FamiliarRavenResourceBonus': ('额外采集概率', 'Bonus Gathering Chance'),
    'FamiliarRavenAttackDuration': ('攻击间隔', 'Attack Interval'),
    'FamiliarHoundResourceBonus': ('额外采集概率', 'Bonus Gathering Chance'),
    'FamiliarHoundBarkDuration': ('吠叫间隔', 'Bark Interval'),
    'FamiliarPolecatResourceBonus': ('额外采集概率', 'Bonus Gathering Chance'),
    'FamiliarPolecatDamage': ('攻击伤害', 'Attack Damage'),
}


_LINKED_OFFICIAL_NAME_IDS = {
    # These runtime reward identifiers may resolve through another official
    # presentation identity. Some direct ids duplicate the same player-facing
    # text; SpellDrop and TrialUpgrade are deliberate collisions whose direct
    # names identify the source character while the linked identity names the
    # reward presentation.
    'GiftDrop': 'GiftPoints',
    'MetaCurrencyDrop': 'MetaCurrency',
    'MetaCardPointsCommonDrop': 'MetaCardPointsCommon',
    'MemPointsCommonDrop': 'MemPointsCommon',
    'SpellDrop': 'SpellDrop_Store',
    'TrialUpgrade': 'UpgradeChoiceMenu_Chaos',
    'ArmorBoost': 'ArmorBoost_Store',
    'RoomRewardHealDrop': 'RoomRewardHealDrop_Store',
    'HealBigDrop': 'RoomRewardBigHealDrop_Store',
    'OreFSilverDrop': 'OreFSilver',
    'PlantFMolyDrop': 'PlantFMoly',
    'PlantFNightshadeDrop': 'PlantFNightshade',
    'PlantGLotusDrop': 'PlantGLotus',
    'MetaFabricDrop': 'MetaFabric',
    'TrashPointsDrop': 'TrashPoints',
    'MixerFBossDrop': 'MixerFBoss',
    'MixerGBossDrop': 'MixerGBoss',
    'MixerHBossDrop': 'MixerHBoss',
    'MixerIBossDrop': 'MixerIBoss',
    'MixerNBossDrop': 'MixerNBoss',
    'MixerOBossDrop': 'MixerOBoss',
    'MixerPBossDrop': 'MixerPBoss',
    'MixerQBossDrop': 'MixerQBoss',
    'Mixer5CommonDrop': 'Mixer5Common',
    'Mixer6CommonDrop': 'Mixer6Common',
    'WeaponPointsRareDrop': 'WeaponPointsRare',
    'CardUpgradePointsDrop': 'CardUpgradePoints',
    'FamiliarPointsDrop': 'FamiliarPoints',
    'CharonPointsDrop': 'CharonPoints',
    'GemPointsDrop': 'GemPoints',
    'DreamPointsDrop': 'DreamPoints',
    'SeedMysteryDrop': 'SeedMystery',
    'MixerMythicDrop': 'MixerMythic',
    'WeaponUpgradeDrop': 'WeaponUpgrade',
    'ShopHermesUpgrade': 'HermesUpgrade_Store',
    'RerollDrop': 'ReRollAlt',
}

_PREFERRED_LINKED_OFFICIAL_NAME_IDS = {
    # The direct LootData DisplayName is the source character, not the reward
    # label shown by the Trainer. Keep sourceName/sectionTitle on the character
    # identity and resolve the item label through the official linked title.
    'SpellDrop',
    'TrialUpgrade',
}

_LINKED_PROVISIONAL_RULES = {
    # Variant ids reuse an officially localized base/resource name but do not
    # have an exact display string of their own. The modifier is therefore a
    # trainer-side composition and must remain distinguishable from official
    # localization provenance.
    'RoomMoneyTinyDrop': ('RoomMoneyDrop', '少量', 'Small '),
    'EmptyMaxHealthSmallDrop': ('EmptyMaxHealthDrop', '小型', 'Small '),
    'MaxHealthDropSmall': ('MaxHealthDrop', '小型', 'Small '),
    'MaxManaDropSmall': ('MaxManaDrop', '小型', 'Small '),
    'MetaCurrencyBigDrop': ('MetaCurrency', '大量', 'Large '),
    'MetaCardPointsCommonBigDrop': ('MetaCardPointsCommon', '大量', 'Large '),
    'MemPointsCommonBigDrop': ('MemPointsCommon', '大量', 'Large '),
    'GemPointsBigDrop': ('GemPoints', '大量', 'Large '),
}

_PROVISIONAL_NAMES = {
    # No standalone DisplayName exists for these runtime reward ids. These
    # labels are deliberate trainer-side names built from terminology used by
    # the installed game's own descriptions and data.
    'FireBoost': ('火元素精华', 'Fire Essence'),
    'WaterBoost': ('水元素精华', 'Water Essence'),
    'EarthBoost': ('土元素精华', 'Earth Essence'),
    'AirBoost': ('风元素精华', 'Air Essence'),
    'ElementalBoost': ('元素精华', 'Elemental Essence'),
    'StoreRewardRandomStack': ('随机祝福强化', 'Random Boon Upgrade'),
    'HealDropMajor': ('大型生命恢复', 'Major Healing'),
    'HealDropMinor': ('少量治疗', 'Minor Healing'),
    'RandomLoot': ('随机奥林匹斯祝福', 'Random Olympian Boon'),
    'BoostedRandomLoot': ('强化随机祝福', 'Boosted Random Boon'),
}


def _clean(value):
    return localization._clean_display_name(value) if isinstance(value, str) else value


def _fallback_names(item, identifier, english_name, linked_zh, linked_en):
    linked_id = _LINKED_OFFICIAL_NAME_IDS.get(identifier)
    if linked_id:
        linked_zh_name = _clean(linked_zh.get(linked_id))
        linked_en_name = _clean(linked_en.get(linked_id))
        if isinstance(linked_zh_name, str) and linked_zh_name:
            return (
                linked_zh_name,
                'official_linked_zh',
                linked_en_name or identifier,
                ('official_linked_en' if linked_en_name else 'identifier'),
            )
    rule = _LINKED_PROVISIONAL_RULES.get(identifier)
    if rule:
        base_id, zh_prefix, en_prefix = rule
        base_zh = _clean(linked_zh.get(base_id))
        base_en = _clean(linked_en.get(base_id))
        if isinstance(base_zh, str) and base_zh:
            return (
                zh_prefix + base_zh,
                'provisional_zh',
                (en_prefix + base_en) if base_en else identifier,
                ('provisional_en' if base_en else 'identifier'),
            )
    provisional = _PROVISIONAL_NAMES.get(identifier)
    if provisional:
        return provisional[0], 'provisional_zh', provisional[1], 'provisional_en'
    if isinstance(english_name, str) and english_name:
        return english_name, 'official_en', english_name, 'official_en'
    runtime_name = _clean(item.get('name')) if isinstance(item, dict) else None
    if isinstance(runtime_name, str) and runtime_name and runtime_name != identifier:
        return runtime_name, 'runtime_fallback', identifier, 'identifier'
    if isinstance(item, dict) and item.get('kind') == 'trait':
        return '未命名效果', 'trainer_generic_zh', 'Unnamed Effect', 'trainer_generic_en'
    return identifier, 'identifier', identifier, 'identifier'


def _english_group_label(value, english_names):
    if not isinstance(value, str) or not value:
        return ''
    official_id = _OFFICIAL_CATEGORY_TITLE_IDS.get(value)
    if official_id:
        official = _clean(english_names.get(official_id))
        if isinstance(official, str) and official:
            return official
    return _PRODUCT_LABEL_EN_BY_ZH.get(value, '')


def _source_group(item, zh, en, reference_terms):
    """Project a display group without changing catalog routing or eligibility."""
    mode = item.get('acquisitionMode')
    family = item.get('family') or 'other'
    source = item.get('sourceId')
    # The resident's temporary family is backed by ShopTrait inheritance
    # (temporaryModel.isManaged == isWellOwner), not a duration counter.
    # Consequently mounted-only snapshots retain the same native group.

    def native(text_id):
        if not text_id:
            return None
        term = reference_terms.get(text_id)
        title = _clean(zh.get(text_id)) or (term.zh_cn if term else None)
        english = _clean(en.get(text_id)) or (term.english if term else None)
        if not title or not english:
            return None
        return {'id': 'native:' + text_id, 'title': title, 'englishTitle': english, 'nativeTitleId': text_id}

    # Acquisition strategy is evidence of ownership, never part of a display
    # key. Both the native Well consumables and its standalone traits belong
    # under the same original screen title.
    if mode == 'storeTrait' or source in ('WellShop', 'RoomShop') or family == 'temporary':
        group = native('WellShop_Title')
        if group:
            return group

    # Keep the genuinely distinct native reward screens distinct.
    if mode == 'echoLastRunExact':
        text_id = _ECHO_LAST_RUN_TITLE_ID
    elif mode == 'seleneTalent' or family == 'hexTalent':
        text_id = _SELENE_TALENT_TITLE_ID
    elif mode == 'seleneSpell' or family == 'hex':
        text_id = _NATIVE_CHOICE_TITLE_IDS['Selene']
    elif mode in ('chaosBlessing', 'chaosCurse') or family == 'chaos':
        text_id = _NATIVE_CHOICE_TITLE_IDS['Chaos']
    elif mode == 'hammerNative' or family == 'hammer':
        text_id = _HAMMER_TITLE_ID
    elif source == 'Echo':
        text_id = _NATIVE_CHOICE_TITLE_IDS['Echo']
    elif family in _NATIVE_SYSTEM_SOURCE_TITLE_IDS:
        # These are native system names, not owner names or acquisition modes.
        text_id = _NATIVE_SYSTEM_SOURCE_TITLE_IDS[family]
    else:
        text_id = _SPECIAL_SOURCE_LOCALIZATION_IDS.get(source, source)
    group = native(text_id)
    if group:
        return group

    # Unknown ownership falls back to the item's own native title. If the game
    # has no bilingual title for either the source or the item, omit the group
    # projection; the UI keeps the item visible as its own row.
    identifier = item.get('displayId') or item.get('trait') or item.get('name') or item.get('id')
    item_group = native(identifier)
    if item_group:
        return {
            'id': 'item:' + str(identifier),
            'title': item_group['title'],
            'englishTitle': item_group['englishTitle'],
            'nativeTitleId': identifier,
        }
    return None


# HelpText identities of the exact native placement strategies in
# runtimeState.roomGeneration.facilityDefinitions, never a source-name guess.
_FACILITY_DESCRIPTION_IDS = {
    'well': 'WellShop',
    'shrine': 'SurfaceShop',
    'purging': 'SellTraitShop',
    'trove': 'ChallengeSwitch',
    'sigil': 'PerfectClearChallengeSwitch',
    'monument': 'EliteChallengeSwitch',
}


def _official_description_ids(item, identifier):
    # Arcana card ownership, native alternate display IDs and the established
    # reward aliases are authoritative joins. A generic menu or character
    # source ID is never a description of an individual choice.
    source = item.get('sourceId') if item.get('family') == 'arcana' else None
    linked = _LINKED_OFFICIAL_NAME_IDS.get(identifier)
    direct = (item.get('displayId'), identifier)
    candidates = (linked,) if identifier in _PREFERRED_LINKED_OFFICIAL_NAME_IDS else (*direct, linked)
    return tuple(dict.fromkeys(value for value in (source, *candidates) if isinstance(value, str) and value))


def _project_official_description(item, identifier, descriptions):
    # Pick one stable source ID for both languages. If a locale is missing,
    # report it explicitly at the view boundary rather than mixing two IDs.
    candidates = _official_description_ids(item, identifier)
    item.pop('officialDescription', None)
    for candidate in candidates:
        translations = {
            language: mapping[candidate] for language, mapping in descriptions.items() if candidate in mapping
        }
        if translations:
            item['officialDescription'] = translations
            break


def localize_catalog(decoded, game_path=None):
    entries = decoded.get('rewards')
    if not isinstance(entries, list):
        entries = decoded.get('boons')
    if not isinstance(entries, list):
        entries = []
    resources = decoded.get('resources') if isinstance(decoded.get('resources'), list) else []
    current_run_traits = decoded.get('currentRunTraits') if isinstance(decoded.get('currentRunTraits'), list) else []
    lookup = []
    for item in entries:
        if not isinstance(item, dict):
            continue
        identifier = item.get('trait') if item.get('kind') == 'trait' else item.get('id')
        if isinstance(identifier, str) and identifier:
            lookup.append(identifier)
        display_id = item.get('displayId')
        if isinstance(display_id, str) and display_id:
            lookup.append(display_id)
        source_id = item.get('sourceId')
        if isinstance(source_id, str) and source_id:
            lookup.append(_SPECIAL_SOURCE_LOCALIZATION_IDS.get(source_id, source_id))
    for item in resources:
        if not isinstance(item, dict):
            continue
        identifier = item.get('id')
        display_id = item.get('displayId')
        section_id = item.get('sectionId')
        if isinstance(identifier, str) and identifier:
            lookup.append(identifier)
        if isinstance(display_id, str) and display_id:
            lookup.append(display_id)
        if isinstance(section_id, str) and section_id:
            lookup.append(section_id)
    for item in current_run_traits:
        if not isinstance(item, dict):
            continue
        trait_id = item.get('name')
        display_id = item.get('displayId')
        linked_trait = item.get('linkedTrait')
        source_id = item.get('sourceId')
        if isinstance(trait_id, str) and trait_id:
            lookup.append(trait_id)
        if isinstance(display_id, str) and display_id:
            lookup.append(display_id)
        if isinstance(linked_trait, str) and linked_trait:
            lookup.append(linked_trait)
        if isinstance(source_id, str) and source_id:
            lookup.append(_SPECIAL_SOURCE_LOCALIZATION_IDS.get(source_id, source_id))
    facilities = [
        row
        for key in ('facilityChoices', 'facilityOptions')
        for row in (decoded.get(key) if isinstance(decoded.get(key), list) else [])
        if isinstance(row, dict) and isinstance(row.get('id'), str) and row['id'] in _FACILITY_DESCRIPTION_IDS
    ]
    if not lookup and not facilities:
        return decoded
    with localization.signature_scope():
        zh = {}
        en = {}
        description_ids = {_FACILITY_DESCRIPTION_IDS[row['id']] for row in facilities}
        if entries or resources or current_run_traits:
            unique = set(lookup)
            linked_ids = set(_LINKED_OFFICIAL_NAME_IDS.values())
            linked_ids.update(base_id for base_id, _, _ in _LINKED_PROVISIONAL_RULES.values())
            localization_ids = (
                unique
                | linked_ids
                | set(_SPECIAL_SOURCE_LOCALIZATION_IDS.values())
                | set(_NATIVE_CHOICE_TITLE_IDS.values())
                | set(_NATIVE_SYSTEM_SOURCE_TITLE_IDS.values())
                | set(_OFFICIAL_CATEGORY_TITLE_IDS.values())
                | {_OLYMPIAN_BOON_TITLE_ID, _SELENE_TALENT_TITLE_ID, _HAMMER_TITLE_ID, _ECHO_LAST_RUN_TITLE_ID}
            )
            zh = localization.official_display_names(localization_ids, 'zh-CN', game_path=game_path)
            en = localization.official_display_names(localization_ids, 'en', game_path=game_path)
            # ResourceData rows are real picker leaves too. Their displayId is the
            # installed resource's native HelpText identity (or the stable resource ID).
            for item in resources:
                if not isinstance(item, dict):
                    continue
                identifier = item.get('id')
                if isinstance(identifier, str) and identifier:
                    description_ids.update(_official_description_ids(item, identifier))
            for rows, mounted in ((entries, False), (current_run_traits, True)):
                for item in rows:
                    if not isinstance(item, dict):
                        continue
                    identifier = (
                        item.get('name')
                        if mounted
                        else item.get('trait')
                        if item.get('kind') == 'trait'
                        else item.get('id')
                    )
                    if isinstance(identifier, str) and identifier:
                        description_ids.update(_official_description_ids(item, identifier))
        descriptions = (
            {
                language: localization.official_descriptions(description_ids, language, game_path=game_path)
                for language in ('zh-CN', 'en')
            }
            if description_ids
            else {}
        )
        for item in facilities:
            _project_official_description(item, _FACILITY_DESCRIPTION_IDS[item['id']], descriptions)
        if not entries and not resources and not current_run_traits:
            return decoded
        for item in resources:
            if not isinstance(item, dict):
                continue
            identifier = item.get('id')
            if isinstance(identifier, str) and identifier:
                _project_official_description(item, identifier, descriptions)
        reference_terms = {
            term.localization_id: term
            for term in load_hades2_terminology().by_class(TermClass.NATIVE_GAME)
            if term.localization_id
        }
    fallback_special = []
    for item in entries:
        if not isinstance(item, dict):
            continue
        identifier = item.get('trait') if item.get('kind') == 'trait' else item.get('id')
        if not isinstance(identifier, str):
            continue
        _project_official_description(item, identifier, descriptions)
        for key in (
            'name',
            'englishName',
            'sourceName',
            'sourceEnglishName',
            'sectionTitle',
            'englishSectionTitle',
            'category',
            'englishCategory',
            'nativeChoiceTitle',
            'nativeChoiceEnglishTitle',
        ):
            if isinstance(item.get(key), str):
                item[key] = _clean(item[key])
        section_title = item.get('sectionTitle')
        display_id = item.get('displayId')
        if not isinstance(display_id, str) or not display_id:
            display_id = identifier
        official_zh = _clean(zh.get(display_id))
        official_en = _clean(en.get(display_id))
        if identifier in _PREFERRED_LINKED_OFFICIAL_NAME_IDS:
            official_zh = None
            official_en = None
        variant_rule = _LINKED_PROVISIONAL_RULES.get(identifier)
        if variant_rule and isinstance(official_zh, str) and official_zh:
            base_zh = _clean(zh.get(variant_rule[0]))
            if isinstance(base_zh, str) and base_zh and official_zh == base_zh:
                official_zh = None
        managed_mode = item.get('acquisitionMode') in (
            'arcana',
            'biomeState',
            'familiar',
            'keepsake',
            'managedObserved',
            'standaloneEffect',
            'storeTrait',
            'weaponBase',
            'weaponAspect',
        )
        is_arcana = item.get('family') == 'arcana'
        if is_arcana:
            # Arcana rows select a card, not the card's mounted effect. Keep
            # the native card title alone; the effect text belongs on hover.
            card_id = item.get('sourceId')
            official_zh = _clean(zh.get(card_id)) or official_zh
            official_en = _clean(en.get(card_id)) or official_en
        derived_name = _CURRENT_RUN_DERIVED_NAMES.get(identifier) if managed_mode and not is_arcana else None
        if isinstance(official_en, str) and official_en:
            item['englishName'] = official_en
            item['englishNameSource'] = 'official_en'
        if derived_name:
            item['name'], item['englishName'] = derived_name
            item['nameSource'] = 'trainer_product_zh'
            item['englishNameSource'] = 'trainer_product_en'
            item['officialName'] = False
        elif isinstance(official_zh, str) and official_zh:
            # Keep the item label exactly equal to the game's official Chinese
            # DisplayName. Source/person grouping belongs in sectionTitle.
            item['name'] = official_zh
            item['officialName'] = True
            item['nameSource'] = 'official_zh'
            if not item.get('englishName'):
                item['englishName'] = identifier
                item['englishNameSource'] = 'identifier'
        else:
            item['officialName'] = False
            item['name'], item['nameSource'], item['englishName'], item['englishNameSource'] = _fallback_names(
                item, identifier, official_en, zh, en
            )
            if item.get('kind') == 'trait':
                fallback_special.append(identifier)
        category = item.get('category')
        section_title = item.get('sectionTitle')
        item['englishCategory'] = _english_group_label(category, en)
        item['englishSectionTitle'] = _english_group_label(section_title, en)
        group = item.get('group')
        source_id = item.get('sourceId')
        if group == 'olympian':
            item['category'] = _clean(zh.get(_OLYMPIAN_BOON_TITLE_ID)) or '奥林匹斯的祝福'
            item['englishCategory'] = _clean(en.get(_OLYMPIAN_BOON_TITLE_ID)) or 'Boon of Olympus'
            item['sectionTitle'] = _OLYMPIAN_GROUP_TITLE
            item['englishSectionTitle'] = _OLYMPIAN_GROUP_TITLE_EN
        elif group in ('special', 'exact'):
            if group == 'special':
                item['category'] = _CHARACTER_REWARD_CATEGORY
                item['englishCategory'] = _CHARACTER_REWARD_CATEGORY_EN
            source_text_id = (
                _HAMMER_TITLE_ID
                if item.get('acquisitionMode') == 'hammerNative'
                else _SPECIAL_SOURCE_LOCALIZATION_IDS.get(source_id, source_id)
            )
            official_source = _clean(zh.get(source_text_id)) if source_text_id else None
            official_source_en = _clean(en.get(source_text_id)) if source_text_id else None
            preserve_exact_section = managed_mode or (
                group == 'exact'
                and item.get('acquisitionMode')
                in ('chaosBlessing', 'chaosCurse', 'seleneSpell', 'seleneTalent', 'hammerNative', 'echoLastRunExact')
            )
            if isinstance(official_source, str) and official_source:
                item['sourceName'] = official_source
                if not preserve_exact_section:
                    item['sectionTitle'] = official_source
            if isinstance(official_source_en, str) and official_source_en:
                item['sourceEnglishName'] = official_source_en
                if not preserve_exact_section:
                    item['englishSectionTitle'] = official_source_en
            if preserve_exact_section:
                title_text_id = (
                    _SELENE_TALENT_TITLE_ID
                    if item.get('acquisitionMode') == 'seleneTalent'
                    else _HAMMER_TITLE_ID
                    if item.get('acquisitionMode') == 'hammerNative'
                    else _ECHO_LAST_RUN_TITLE_ID
                    if item.get('acquisitionMode') == 'echoLastRunExact'
                    else _NATIVE_CHOICE_TITLE_IDS.get(source_id)
                )
                item['sectionTitle'] = _clean(zh.get(title_text_id)) or item.get('sectionTitle', '')
                item['englishSectionTitle'] = _clean(en.get(title_text_id)) or item.get('englishSectionTitle', '')
            if derived_name and item.get('family') == 'familiar':
                if official_source:
                    item['name'] = f'{official_source} · {derived_name[0]}'
                if official_source_en:
                    item['englishName'] = f'{official_source_en} · {derived_name[1]}'
            if group == 'special' or item.get('nativeChoice'):
                title_text_id = _NATIVE_CHOICE_TITLE_IDS.get(source_id)
                official_title = _clean(zh.get(title_text_id)) if title_text_id else None
                official_title_en = _clean(en.get(title_text_id)) if title_text_id else None
                if isinstance(official_title, str) and official_title:
                    item['nativeChoiceTitle'] = official_title
                if isinstance(official_title_en, str) and official_title_en:
                    item['nativeChoiceEnglishTitle'] = official_title_en
                # Echo's ordinary exact targets are presented under the native
                # reward-page identity rather than the character name. The
                # previous-run Echo owner is intentionally a separate concern.
                if group == 'exact' and source_id == 'Echo' and item.get('acquisitionMode') == 'direct':
                    if isinstance(official_title, str) and official_title:
                        item['sectionTitle'] = official_title
                    if isinstance(official_title_en, str) and official_title_en:
                        item['englishSectionTitle'] = official_title_en
        if group == 'exact':
            source_group = _source_group(item, zh, en, reference_terms)
            item['sourceGroup'] = source_group
            if source_group:
                item['sectionTitle'] = source_group['title']
                item['englishSectionTitle'] = source_group['englishTitle']
            else:
                item['sectionTitle'] = ''
                item['englishSectionTitle'] = ''
    for item in resources:
        if not isinstance(item, dict) or not isinstance(item.get('id'), str):
            continue
        identifier = item['id']
        display_id = item.get('displayId')
        if not isinstance(display_id, str) or not display_id:
            display_id = identifier
        item['displayId'] = display_id

        # A resource has one current-build native presentation identity. Resolve
        # both languages from that same identity. If one language is absent, the
        # other installed official language is a more truthful fallback than a
        # historical Trainer-authored name. If neither exists, keep the stable
        # runtime id visible inside an explicit Trainer-owned bilingual fallback.
        official_zh = _clean(zh.get(display_id)) if display_id in zh else None
        official_en = _clean(en.get(display_id)) if display_id in en else None
        if isinstance(official_zh, str) and official_zh:
            item['name'] = official_zh
            item['nameSource'] = 'official_zh'
        elif isinstance(official_en, str) and official_en:
            item['name'] = official_en
            item['nameSource'] = 'official_en_fallback'
        else:
            item['name'] = f'未知资源 · {identifier}'
            item['nameSource'] = 'trainer_generic_zh'

        if isinstance(official_en, str) and official_en:
            item['englishName'] = official_en
            item['englishNameSource'] = 'official_en'
        elif isinstance(official_zh, str) and official_zh:
            item['englishName'] = official_zh
            item['englishNameSource'] = 'official_zh_fallback'
        else:
            item['englishName'] = f'Unknown Resource · {identifier}'
            item['englishNameSource'] = 'trainer_generic_en'
        item['officialName'] = bool(official_zh or official_en)

        section_id = item.get('sectionId')
        if not isinstance(section_id, str):
            section_id = ''
        section_kind = item.get('sectionKind')
        if not isinstance(section_kind, str) or section_kind not in _RESOURCE_SECTION_PRODUCT_LABELS:
            section_kind = 'resources'
        item['sectionId'] = section_id
        item['sectionKind'] = section_kind
        section_zh = _clean(zh.get(section_id)) if section_id and section_id in zh else None
        section_en = _clean(en.get(section_id)) if section_id and section_id in en else None
        fallback_zh, fallback_en = _RESOURCE_SECTION_PRODUCT_LABELS[section_kind]
        if isinstance(section_zh, str) and section_zh:
            item['sectionTitle'] = section_zh
            item['sectionTitleSource'] = 'official_zh'
        else:
            item['sectionTitle'] = fallback_zh
            item['sectionTitleSource'] = 'trainer_product_zh'
        if isinstance(section_en, str) and section_en:
            item['englishSectionTitle'] = section_en
            item['englishSectionTitleSource'] = 'official_en'
        else:
            item['englishSectionTitle'] = fallback_en
            item['englishSectionTitleSource'] = 'trainer_product_en'

    # Live trait rows keep runtime routing identity in `name`, but every row
    # presented to Boon Management needs a player-recognizable label. Resolve
    # the owner/source first so owner-backed systems can recover when the
    # concrete mounted implementation trait has no standalone DisplayName.
    for item in current_run_traits:
        if not isinstance(item, dict):
            continue
        identifier = item.get('name')
        if not isinstance(identifier, str) or not identifier:
            continue
        _project_official_description(item, identifier, descriptions)
        family = item.get('family') if isinstance(item.get('family'), str) else 'other'
        source_id = item.get('sourceId')
        if isinstance(source_id, str) and source_id:
            source_text_id = (
                _HAMMER_TITLE_ID if family == 'hammer' else _SPECIAL_SOURCE_LOCALIZATION_IDS.get(source_id, source_id)
            )
            official_source_zh = _clean(zh.get(source_text_id)) if source_text_id else None
            official_source_en = _clean(en.get(source_text_id)) if source_text_id else None
            # sourceId remains the routing identity. Raw internal owner ids are
            # never promoted to user-facing copy merely because localization is
            # missing.
            item['sourceName'] = official_source_zh or ''
            item['sourceEnglishName'] = official_source_en or ''
        else:
            item['sourceName'] = ''
            item['sourceEnglishName'] = ''

        presentation_id = item.get('displayId')
        if not isinstance(presentation_id, str) or not presentation_id:
            presentation_id = identifier
        official_zh = _clean(zh.get(presentation_id)) if presentation_id in zh else None
        official_en = _clean(en.get(presentation_id)) if presentation_id in en else None
        derived_name = _CURRENT_RUN_DERIVED_NAMES.get(identifier) if family != 'arcana' else None
        if derived_name:
            # The registry is intentionally more specific than either a missing
            # native title or (for Arcana) an inherited card title. Card/source
            # identity is retained separately and composed below.
            display_zh, display_en = derived_name
        elif isinstance(official_zh, str) and official_zh:
            display_zh = official_zh
            display_en = official_en or ''
        elif isinstance(official_en, str) and official_en:
            display_zh = official_en
            display_en = official_en
        else:
            display_zh, _, display_en, _ = _fallback_names(
                {'kind': 'trait', 'name': identifier}, identifier, None, zh, en
            )

        source_zh = item['sourceName']
        source_en = item['sourceEnglishName']
        # Arcana uses only its native card title. Familiar derived rows still
        # distinguish multiple effects owned by the same familiar.
        if family == 'arcana' and source_zh:
            display_zh = source_zh
        elif family == 'familiar' and derived_name and source_zh:
            display_zh = f'{source_zh} · {display_zh}'
        elif display_zh == '未命名效果' or not display_zh:
            display_zh = identifier

        if family == 'arcana' and source_en:
            display_en = source_en
        elif family == 'familiar' and derived_name and source_en:
            display_en = f'{source_en} · {display_en}'
        elif display_en == 'Unnamed Effect' or not display_en:
            display_en = identifier

        item['displayName'] = display_zh
        item['englishName'] = display_en
        item['sourceGroup'] = _source_group(item, zh, en, reference_terms)

        linked_trait = item.get('linkedTrait')
        if isinstance(linked_trait, str) and linked_trait:
            linked_zh = _clean(zh.get(linked_trait)) if linked_trait in zh else None
            linked_en = _clean(en.get(linked_trait)) if linked_trait in en else None
            if isinstance(linked_zh, str) and linked_zh:
                item['linkedDisplayName'] = linked_zh
                item['linkedEnglishName'] = linked_en or linked_zh
            elif isinstance(linked_en, str) and linked_en:
                item['linkedDisplayName'] = linked_en
                item['linkedEnglishName'] = linked_en
            else:
                fallback_zh, _, fallback_en, _ = _fallback_names(
                    {'kind': 'trait', 'name': linked_trait}, linked_trait, None, zh, en
                )
                item['linkedDisplayName'] = fallback_zh
                item['linkedEnglishName'] = fallback_en
        else:
            item['linkedDisplayName'] = ''
            item['linkedEnglishName'] = ''
    if fallback_special:
        warnings = decoded.get('warnings') if isinstance(decoded.get('warnings'), list) else []
        arguments = decoded.get('warningArguments')
        if not isinstance(arguments, dict):
            arguments = {}
        key = 'hades2.error.missingOfficialNames'
        if key not in warnings:
            warnings.append(key)
        arguments[key] = [DISPLAY_NAME, str(len(set(fallback_special)))]
        decoded['warnings'] = warnings
        decoded['warningArguments'] = arguments
    return decoded
