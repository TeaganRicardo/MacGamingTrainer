import math

from .error_presentation import Hades2ValueError

TOGGLES = (
    'invincibility',
    'infiniteHealth',
    'infiniteMana',
    'infiniteMoney',
    'infiniteRerolls',
    'instantCastCooldown',
    'hexAlwaysReady',
    'infiniteAmmo',
    'autoMiniGames',
    'boonRarityEnabled',
    'forceEnableRerolls',
    'moneyMultiplierEnabled',
    'resourceMultiplierEnabled',
)

MULTIPLIER_RULES = {
    'damageMultiplier': {'default': 1.0, 'min': 1.0, 'max': 100.0, 'runtime': 'resident'},
    'moneyMultiplier': {'default': 2.0, 'min': 1.0, 'max': 100.0, 'runtime': 'resident'},
    'resourceMultiplier': {'default': 2.0, 'min': 1.0, 'max': 100.0, 'runtime': 'resident'},
    'gameSpeed': {'default': 1.0, 'min': 0.0, 'max': 10.0, 'runtime': 'core'},
}
MULTIPLIERS = tuple(MULTIPLIER_RULES)


def desired_feature_defaults():
    values = {key: False for key in TOGGLES}
    values.update({key: rule['default'] for key, rule in MULTIPLIER_RULES.items()})
    return values


def normalize_desired_feature_value(feature, value):
    if not isinstance(feature, str):
        return None
    if feature in TOGGLES:
        return value if type(value) is bool else None
    rule = MULTIPLIER_RULES.get(feature)
    if rule is None:
        return None
    if type(value) not in (int, float) or isinstance(value, bool) or not math.isfinite(value):
        return None
    if not rule['min'] <= value <= rule['max']:
        return None
    return float(value)


def validate_desired_feature_value(feature, value):
    if not isinstance(feature, str):
        raise Hades2ValueError('hades2.error.unknownFeature', '未知功能。')
    if feature not in TOGGLES and feature not in MULTIPLIER_RULES:
        raise Hades2ValueError('hades2.error.unknownFeature', '未知功能。')
    if feature in TOGGLES:
        if type(value) is not bool:
            raise Hades2ValueError('hades2.error.featureToggleBoolean', '开关值必须为布尔值。')
        return value
    if type(value) not in (int, float) or isinstance(value, bool) or not math.isfinite(value):
        raise Hades2ValueError('hades2.error.multiplierFinite', '倍率必须为有限数值。')
    rule = MULTIPLIER_RULES[feature]
    if not rule['min'] <= value <= rule['max']:
        if feature == 'gameSpeed':
            raise Hades2ValueError('hades2.error.gameSpeedRange', '游戏速度范围为 0–10。')
        raise Hades2ValueError('hades2.error.multiplierRange', '倍率范围为 1–100。')
    return value


VITALS = ('health', 'mana', 'armor')
ELEMENT_IDS = frozenset(('Fire', 'Water', 'Earth', 'Air', 'Aether'))


def is_known_element(value):
    return isinstance(value, str) and value in ELEMENT_IDS


MAX_AMOUNT = 999999
# Resident trait-level bound shared by level edits and exact acquisition.
MAX_TRAIT_LEVEL = 999999
BOON_RARITY_TARGETS = ('Common', 'Rare', 'Epic', 'Heroic')
NEXT_ROOM_REWARD_MAX_LENGTH = 128
NEXT_OCCURRENCE_MAX_LENGTH = 128

# Wire identities only. Native generation/collection strategy is Lua-owned.
GATHERING_FAMILIES = frozenset(('flora', 'mining', 'digging', 'shades', 'fishing'))


def normalize_gathering_probabilities(raw):
    if not isinstance(raw, dict):
        return {}
    return {
        family: float(value)
        for family, value in raw.items()
        if family in GATHERING_FAMILIES and type(value) in (int, float) and 0 <= value <= 100 and math.isfinite(value)
    }


def validate_gathering_desired(family, probability):
    if not isinstance(family, str) or family not in GATHERING_FAMILIES:
        raise Hades2ValueError('hades2.error.selectGatheringFamily', '请选择采集类型。')
    if probability is not None and (
        type(probability) not in (int, float) or not 0 <= probability <= 100 or not math.isfinite(probability)
    ):
        raise Hades2ValueError('hades2.error.percentRange', '概率必须为 0–100。')
    return probability


def normalize_chaos_gate_probability(value):
    if type(value) in (int, float) and 0 <= value <= 100 and math.isfinite(value):
        return float(value)
    return None


def validate_chaos_gate_probability(value):
    if value is not None and normalize_chaos_gate_probability(value) is None:
        raise Hades2ValueError('hades2.error.percentRange', '概率必须为 0–100。')
    return value


def is_valid_next_room_reward(value):
    return value is None or (isinstance(value, str) and len(value) <= NEXT_ROOM_REWARD_MAX_LENGTH)


def is_valid_next_occurrence_target(value):
    return value is None or (isinstance(value, str) and 0 < len(value) <= NEXT_OCCURRENCE_MAX_LENGTH)


def default_boon_rarity():
    return {
        'target': 'Heroic',
        'multiplier': 100.0,
        'forceLegendary': False,
        'forceDuo': False,
    }


STAT_RULES = {
    'grasp': {
        'min': 0,
        'max': 999,
        'integer': True,
        'error': '悟性上限必须是 0–999 的整数。',
        'error_key': 'hades2.error.graspRange',
    },
    'dodge': {'min': 0, 'max': 100, 'error': '概率必须为 0–100。', 'error_key': 'hades2.error.percentRange'},
    'crit': {'min': 0, 'max': 100, 'error': '概率必须为 0–100。', 'error_key': 'hades2.error.percentRange'},
    'chargeSpeed': {
        'min': 10,
        'max': 1000,
        'error': '速度倍率必须为 10–1000%。',
        'error_key': 'hades2.error.speedMultiplierRange',
    },
    'moveSpeed': {
        'min': 10,
        'max': 1000,
        'error': '速度倍率必须为 10–1000%。',
        'error_key': 'hades2.error.speedMultiplierRange',
    },
    'sprintSpeed': {
        'min': 10,
        'max': 1000,
        'error': '速度倍率必须为 10–1000%。',
        'error_key': 'hades2.error.speedMultiplierRange',
    },
    'dashSpeed': {
        'min': 10,
        'max': 1000,
        'error': '速度倍率必须为 10–1000%。',
        'error_key': 'hades2.error.speedMultiplierRange',
    },
    'attackSpeed': {
        'min': 10,
        'max': 1000,
        'error': '速度倍率必须为 10–1000%。',
        'error_key': 'hades2.error.speedMultiplierRange',
    },
    'castRadius': {
        'min': 10,
        'max': 1000,
        'error': '法阵半径必须为 10–1000%。',
        'error_key': 'hades2.error.castRadiusRange',
    },
    'castDuration': {
        'min': 0.3,
        'max': 30,
        'error': '法阵持续时间必须为 0.3–30 秒。',
        'error_key': 'hades2.error.castDurationRange',
    },
    'attackRange': {
        'min': 10,
        'max': 1000,
        'error': '武器范围倍率必须为 10–1000%。',
        'error_key': 'hades2.error.weaponAreaRange',
    },
    'specialRange': {
        'min': 10,
        'max': 1000,
        'error': '武器范围倍率必须为 10–1000%。',
        'error_key': 'hades2.error.weaponAreaRange',
    },
    'dashInterval': {
        'min': 0.05,
        'max': 5,
        'error': '冲刺间隔必须为 0.05–5 秒。',
        'error_key': 'hades2.error.dashIntervalRange',
    },
    'manaCost': {
        'min': 0,
        'max': 1000,
        'error': 'Ω 魔力消耗倍率必须为 0–1000%。',
        'error_key': 'hades2.error.manaCostRange',
    },
    'enemyProjectileSpeed': {
        'min': 10,
        'max': 1000,
        'error': '敌方投射物速度必须为 10–1000%。',
        'error_key': 'hades2.error.enemyProjectileSpeedRange',
    },
    'manaRegen': {
        'min': 0,
        'max': 1000,
        'error': '额外魔力恢复必须为 0–1000/秒。',
        'error_key': 'hades2.error.manaRegenRange',
    },
    'enemyDamage': {
        'min': 0,
        'max': 1000,
        'error': '敌人伤害倍率必须为 0–1000%。',
        'error_key': 'hades2.error.enemyDamageRange',
    },
    'enemyHealth': {
        'min': 10,
        'max': 1000,
        'error': '敌人生命倍率必须为 10–1000%。',
        'error_key': 'hades2.error.enemyHealthRange',
    },
}


def disconnected_capabilities():
    return {
        'setFeature': False,
        'setHealth': False,
        'setMana': False,
        'setArmor': False,
        'setRerolls': False,
        'setSpellCharge': False,
        'setBiomeTime': False,
        'setResource': False,
        'setStats': False,
        'setElements': False,
        'matureGarden': False,
        'traitInventory': False,
        'traitMutation': False,
        'roomContext': False,
        'sellTraits': False,
        'specialChoice': False,
        'acquireExactReward': False,
        'acquireChaosPair': False,
        'spawnReward': False,
        'hotBackup': True,
        'hotRestore': False,
        'diagnostics': True,
    }


# Current-run trait/buff management capabilities. These values describe
# operations the Hades-owned runtime can prove for one observed live target;
# they are not acquisition eligibility and never authorize a raw generic edit.
TRAIT_LEVEL_INCREASE_ONE = 'increaseOne'
TRAIT_LEVEL_NONE = 'none'
TRAIT_LEVEL_CAPABILITIES = (TRAIT_LEVEL_INCREASE_ONE, TRAIT_LEVEL_NONE)

TRAIT_RARITY_SET_EXACT = 'setExact'
TRAIT_RARITY_NONE = 'none'
TRAIT_RARITY_CAPABILITIES = (TRAIT_RARITY_SET_EXACT, TRAIT_RARITY_NONE)

# The selected live instance is the ordinary removal target. Lifecycle-specific
# cancellation and owner teardown remain Hades-owned; no name-level capability
# may widen the selected-boon action to every matching instance.
TRAIT_REMOVAL_SINGLE_INSTANCE_FORCE = 'singleInstanceForce'
TRAIT_REMOVAL_NONE = 'none'
TRAIT_REMOVAL_CAPABILITIES = (
    TRAIT_REMOVAL_SINGLE_INSTANCE_FORCE,
    TRAIT_REMOVAL_NONE,
)

# The identity scope is current-run only. D00 proved `trait.Id` is assigned by
# GetTraitUniqueId and is NOT stable across run reload, restart or save
# round-trip, so it must never be persisted or presented as durable.
TRAIT_IDENTITY_SCOPE = 'currentRunInstance'
