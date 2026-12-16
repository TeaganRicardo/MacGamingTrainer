import math
import sys

from core.adapter import AdapterError

from .cheats import HADES_CHEAT_CATALOG

DEFAULT_FEATURES = {
    'invincibility': False,
    'infiniteMoney': False,
    'infiniteRerolls': False,
    'fullGodGauge': False,
    'infiniteHealth': False,
    'infiniteAmmo': False,
    'forceEnableRerolls': False,
    'autoFishing': False,
    'freezeTightDeadline': False,
    'boonRarityEnabled': False,
    'moneyMultiplierEnabled': False,
    'resourceMultiplierEnabled': False,
    'damageMultiplier': 1,
    'incomingDamageMultiplier': 1,
    'moveSpeedMultiplier': 1,
    'attackSpeedMultiplier': 1,
    'dashBonus': 0,
    'dodgeBonus': 0,
    'dashIntervalMultiplier': 1,
    'criticalBonus': 0,
    'enemyProjectileSpeedMultiplier': 1,
    'enemyHealthMultiplier': 1,
    'attackHitboxMultiplier': 1,
    'specialHitboxMultiplier': 1,
    'castDurationMultiplier': 1,
    'moneyMultiplier': 2,
    'resourceMultiplier': 2,
}
# Game-native simulation speed is a durable module preference, but it must
# never enter the Lua resident feature document. Hades owns it directly on
# sgg::App::TimeScale at the native debugger boundary.
DEFAULT_PREFERENCES = {
    **DEFAULT_FEATURES,
    'boonRarityTarget': 'Heroic',
    'boonForceLegendary': False,
    'boonForceDuo': False,
    'fishingChance': None,
    'chaosGateChance': None,
    'gameSpeed': 1.0,
    'healthLock': None,
    'moneyLock': None,
    'rerollsLock': None,
    'resourceLocks': {},
}
# Persisted feature-set format of HadesPreferenceStore and HadesProfileStore.
PREFERENCE_SCHEMA_VERSION = 10
RESOURCE_IDS = frozenset(
    ('MetaPoints', 'Gems', 'SuperGems', 'LockKeys', 'SuperLockKeys', 'GiftPoints', 'SuperGiftPoints')
)
# Resident status flag and value key for each fixed-value lock.
LOCK_FIELDS = (('healthLocked', 'healthLock'), ('moneyLocked', 'moneyLock'), ('rerollsLocked', 'rerollsLock'))
WORLD_COMMANDS = frozenset(
    (
        'gain_resource',
        'spawn_reward',
        'generate_fishing',
        'generate_chaos_gate',
        'generate_chamber_object',
        'apply_world_exit',
        'cancel_world_exit',
        'apply_world_occurrence',
        'cancel_world_occurrence',
    )
)
DEFERRED_WORLD_COMMANDS = frozenset(
    (
        'gain_resource',
        'spawn_reward',
        'generate_fishing',
        'generate_chaos_gate',
        'generate_chamber_object',
        'apply_world_exit',
        'cancel_world_exit',
    )
)
DEFERRED_TRAIT_COMMANDS = frozenset(
    ('add_trait', 'update_trait', 'remove_trait', 'set_trait_uses', 'expire_trait', 'refresh_trait', 'add_chaos_pair')
)
ONE_SHOT_COMMANDS = (
    WORLD_COMMANDS | DEFERRED_TRAIT_COMMANDS | frozenset(('set_value', 'set_resource', 'open_sell_traits'))
)


def hero_targeted(command, params):
    """Whether a command needs the observed Hero identity.

    Permanent resources belong to GameState, so editing or locking them carries
    no Hero token. Money and every other one-shot or lock stays Hero-owned.
    """
    if command == 'set_resource':
        return False
    if command == 'lock_resource':
        return isinstance(params, dict) and params.get('resource') == 'Money'
    return command in ONE_SHOT_COMMANDS or command in ('lock_vital', 'lock_rerolls')


MUTATING_COMMANDS = ONE_SHOT_COMMANDS | {
    'set_feature',
    'set_boon_rarity',
    'set_fishing_chance',
    'set_chaos_gate_chance',
    'configure',
    'configure_locks',
    'lock_vital',
    'lock_resource',
    'lock_rerolls',
    'disable_all',
}


def invalid_value():
    return AdapterError('invalid_value', 'hades.error.invalidValue')


def number(value, minimum=0, maximum=1_000_000_000, *, integer=False):
    if (
        type(value) not in (int, float)
        or not minimum <= value <= maximum
        or not math.isfinite(value)
        or (integer and value != int(value))
    ):
        raise invalid_value()
    return int(value) if integer else value


def feature_value(name, value):
    if not isinstance(name, str) or name not in DEFAULT_FEATURES:
        raise invalid_value()
    if type(DEFAULT_FEATURES[name]) is bool:
        if type(value) is not bool:
            raise invalid_value()
        return value
    if name == 'dashBonus':
        return number(value, 0, 20, integer=True)
    if name in ('dodgeBonus', 'criticalBonus'):
        return number(value, 0, 100)
    if name in ('moneyMultiplier', 'resourceMultiplier'):
        return number(value, 1, 100)
    return number(value, 0.1, 100)


def feature_document(values):
    if not isinstance(values, dict) or set(values) != set(DEFAULT_FEATURES):
        raise invalid_value()
    return {name: feature_value(name, value) for name, value in values.items()}


def boon_rarity_target(value):
    if value not in ('Common', 'Rare', 'Epic', 'Heroic'):
        raise invalid_value()
    return value


def spawn_chance(value):
    if value is None:
        return None
    return float(number(value, 0, 100))


def preference_value(name, value):
    if name == 'boonRarityTarget':
        return boon_rarity_target(value)
    if name in ('boonForceLegendary', 'boonForceDuo'):
        if type(value) is not bool:
            raise invalid_value()
        return value
    if name in ('fishingChance', 'chaosGateChance'):
        return spawn_chance(value)
    if name == 'gameSpeed':
        return number(value, 0, 10)
    if name == 'healthLock':
        if value is None:
            return None
        if not isinstance(value, dict) or set(value) != {'current', 'max'}:
            raise invalid_value()
        current = number(value.get('current'), 1, sys.float_info.max)
        maximum = number(value.get('max'), 1, sys.float_info.max)
        if current > maximum:
            raise invalid_value()
        return {'current': current, 'max': maximum}
    if name in ('moneyLock', 'rerollsLock'):
        if value is None:
            return None
        return number(value, 0, 1_000_000_000, integer=True)
    if name == 'resourceLocks':
        if not isinstance(value, dict):
            raise invalid_value()
        normalized_locks = {}
        for resource_id, target in value.items():
            if not isinstance(resource_id, str) or resource_id not in RESOURCE_IDS:
                raise invalid_value()
            normalized_locks[resource_id] = number(target, 0, 1_000_000_000, integer=True)
        return normalized_locks
    return feature_value(name, value)


def default_preferences():
    return {**DEFAULT_PREFERENCES, 'resourceLocks': {}}


def preference_document(values):
    if not isinstance(values, dict) or set(values) != set(DEFAULT_PREFERENCES):
        raise invalid_value()
    normalized = {name: preference_value(name, value) for name, value in values.items()}
    if normalized['infiniteMoney'] and normalized['moneyLock'] is not None:
        raise invalid_value()
    if normalized['infiniteRerolls'] and normalized['rerollsLock'] is not None:
        raise invalid_value()
    return normalized


_LEGACY_V2_FEATURE_OVERRIDES = {
    'infiniteHealth': 'fullHealth',
    'infiniteMoney': 'moneyNoDecrease',
    'infiniteRerolls': 'rerollsNoDecrease',
    'forceEnableRerolls': 'forceRerolls',
}
_SCHEMA_V9_KEYS = frozenset(DEFAULT_PREFERENCES) - {
    'attackHitboxMultiplier',
    'specialHitboxMultiplier',
    'castDurationMultiplier',
}
_SCHEMA_V8_KEYS = _SCHEMA_V9_KEYS - {
    'criticalBonus',
    'enemyProjectileSpeedMultiplier',
    'enemyHealthMultiplier',
}
_SCHEMA_V7_KEYS = _SCHEMA_V8_KEYS - {'dodgeBonus', 'dashIntervalMultiplier'}
_SCHEMA_V6_KEYS = _SCHEMA_V7_KEYS - {'autoFishing', 'freezeTightDeadline'}
_SCHEMA_V5_KEYS = _SCHEMA_V6_KEYS - {
    'moneyMultiplierEnabled',
    'resourceMultiplierEnabled',
    'moneyMultiplier',
    'resourceMultiplier',
    'resourceLocks',
}
_SCHEMA_V4_KEYS = _SCHEMA_V5_KEYS - {'fishingChance', 'chaosGateChance'}
_SCHEMA_V3_KEYS = _SCHEMA_V4_KEYS - {'boonForceLegendary', 'boonForceDuo'}
_SCHEMA_V2_KEYS = frozenset(_LEGACY_V2_FEATURE_OVERRIDES.get(key, key) for key in _SCHEMA_V3_KEYS)


def persisted_preference_document(schema_version, values):
    """Interpret a preference or Profile feature document of a supported schema.

    Callers refuse a newer schema before normalizing it.
    """
    if type(schema_version) is not int:
        raise invalid_value()
    if schema_version == 1:
        return _migrate_v1_preference_document(values)
    if schema_version == 2:
        return _migrate_v2_preference_document(values)
    if schema_version == 3:
        return _migrate_v3_preference_document(values)
    if schema_version == 4:
        return _migrate_v4_preference_document(values)
    if schema_version == 5:
        return _migrate_v5_preference_document(values)
    if schema_version == 6:
        if not isinstance(values, dict) or set(values) != _SCHEMA_V6_KEYS:
            raise invalid_value()
        return preference_document({**default_preferences(), **values})
    if schema_version == 7:
        if not isinstance(values, dict) or set(values) != _SCHEMA_V7_KEYS:
            raise invalid_value()
        return preference_document({**default_preferences(), **values})
    if schema_version == 8:
        if not isinstance(values, dict) or set(values) != _SCHEMA_V8_KEYS:
            raise invalid_value()
        return preference_document({**default_preferences(), **values})
    if schema_version == 9:
        if not isinstance(values, dict) or set(values) != _SCHEMA_V9_KEYS:
            raise invalid_value()
        return preference_document({**default_preferences(), **values})
    if schema_version == PREFERENCE_SCHEMA_VERSION:
        return preference_document(values)
    raise invalid_value()


def newer_preference_schema(document):
    """Whether a parsed document was written by a newer Trainer feature-set format."""
    version = document.get('schemaVersion') if isinstance(document, dict) else None
    return type(version) is int and version > PREFERENCE_SCHEMA_VERSION


def _migrate_v1_preference_document(values):
    """Schema 1 named every shipped feature set below; fill new neutral defaults."""
    if not isinstance(values, dict):
        raise invalid_value()
    original = {
        'invincibility',
        'moneyNoDecrease',
        'rerollsNoDecrease',
        'fullGodGauge',
        'damageMultiplier',
        'moveSpeedMultiplier',
        'attackSpeedMultiplier',
        'dashBonus',
    }
    v2_before_locks = set(_SCHEMA_V2_KEYS) - {'healthLock', 'moneyLock', 'rerollsLock'}
    previous_before_rarity_target = v2_before_locks - {'boonRarityTarget'}
    shipped = (
        original,
        original | {'boonRarityEnabled'},
        original | {'boonRarityEnabled', 'gameSpeed'},
        previous_before_rarity_target,
        v2_before_locks,
    )
    if set(values) not in shipped and set(values) != _SCHEMA_V2_KEYS:
        raise invalid_value()
    return _finalize_migrated_preference_document(values)


def _migrate_v2_preference_document(values):
    """Migrate schema 2 legacy cheat names onto canonical cheat definitions."""
    if not isinstance(values, dict) or set(values) != _SCHEMA_V2_KEYS:
        raise invalid_value()
    return _finalize_migrated_preference_document(values)


def _migrate_v3_preference_document(values):
    """Migrate schema 3 preferences by filling neutral defaults for forced rarity toggles, occurrence chances, and economy modifiers."""
    if not isinstance(values, dict) or set(values) != _SCHEMA_V3_KEYS:
        raise invalid_value()
    migrated = default_preferences()
    migrated.update(values)
    return preference_document(migrated)


def _migrate_v4_preference_document(values):
    """Migrate schema 4 preferences by filling neutral defaults for occurrence chances and economy modifiers."""
    if not isinstance(values, dict) or set(values) != _SCHEMA_V4_KEYS:
        raise invalid_value()
    migrated = default_preferences()
    migrated.update(values)
    return preference_document(migrated)


def _migrate_v5_preference_document(values):
    """Migrate schema 5 preferences by filling neutral defaults for economy multipliers and resource locks."""
    if not isinstance(values, dict) or set(values) != _SCHEMA_V5_KEYS:
        raise invalid_value()
    migrated = default_preferences()
    migrated.update(values)
    return preference_document(migrated)


def _finalize_migrated_preference_document(values):
    migrated = default_preferences()
    migrated.update(HADES_CHEAT_CATALOG.migrate_identity_map(values))
    if 'boonRarityTarget' in values:
        migrated['boonRarityTarget'] = values['boonRarityTarget']
    return preference_document(migrated)
