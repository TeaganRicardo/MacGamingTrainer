"""The Dead Cells overlay's versioned wire contract, as the overlay generator emits it.

``build_live_boot.py`` builds the Direct overlay from these tables: receipt
field order, kinds and bounds, live operation numbers, the request header and
the APPLY_PREFERENCES packing. The Swift worker reads the same contract in
``worker/DeadCellsLiveFields.swift``, ``DeadCellsLiveCommands.swift`` and
``DeadCellsLiveReceipt.swift``; ``tests/test_deadcells_direct_receipt.py`` pins
the two together. Relocated unchanged from the retired Python backend's
``runtime/fields.py`` (#1728)."""

from __future__ import annotations

from dataclasses import dataclass
from struct import Struct


@dataclass(frozen=True)
class RuntimeField:
    category: str
    name: str
    kind: str
    minimum: int | float | None = None
    maximum: int | float | None = None


def integer(category, name, maximum, minimum=0):
    return RuntimeField(category, name, 'integer', minimum, maximum)


CELL_DROP_MULTIPLIER_MAX = 20
# APPLY_PREFERENCES payload: three 7-bit slots, encoded as 0 = stock, 1..101 = 0..100%.
LOOT_CHANCES = ('equipmentDropChance', 'extraFoodDropChance', 'extraGemDropChance')
DROP_CHANCES = (*LOOT_CHANCES, 'blueprintDropChance')
DROP_CHANCE_BITS = 7
DROP_CHANCE_MASK = (1 << DROP_CHANCE_BITS) - 1


SCROLL_ITEMS = {
    'brutalityTier': 'BrutalityUp',
    'tacticTier': 'TacticUp',
    'survivalTier': 'SurvivalUp',
}

PROGRESSION_FIELDS = (
    integer('progression', 'bossStemCells', 5),
    integer('progression', 'forgeInvestedPlus', 99_999),
    integer('progression', 'forgeInvestedPlusPlus', 99_999),
    integer('progression', 'forgeInvestedS', 99_999),
    integer('progression', 'recyclingLevel', 2),
    integer('progression', 'goldReservesLevel', 5),
)

# ItemMetaManager.permanentItems rows that User.br_numGot counts.
BOSS_RUNES = tuple(f"BossRune{index}" for index in range(1, 6))
# Collector upgrades counted by getRecycleCount and getMetaMoneyCount.
PROFILE_UPGRADES = {
    "recyclingLevel": ("Recycling1", "Recycling2"),
    "goldReservesLevel": ("Money1", "Money2", "Money3", "Money4", "Money5"),
}
# ForgeLegendary iterates native tier IDs 1 (+), 2 (++), and 3 (S).
FORGE_TIERS = {"forgeInvestedPlus": 1, "forgeInvestedPlusPlus": 2, "forgeInvestedS": 3}

PERMANENT_RUNES = ("LadderKey", "TeleportKey", "BreakableGroundKey", "WallJumpKey")
RUNE_STATUS_KEYS = ("available", "owned", "active")
RUNE_STATE = (
    integer('progression', 'runeProfileGeneration', 2_147_483_647),
    *(RuntimeField('progression', f'{rune}.{key}', 'boolean') for rune in PERMANENT_RUNES for key in RUNE_STATUS_KEYS),
)

JUMP_OVERRIDE = RuntimeField('world', 'extraJumpsOverridden', 'boolean')

# Ordering and numerical bounds are part of the existing versioned overlay.
FIELDS = (
    integer('resources', 'money', 99_999_999),
    integer('resources', 'cells', 99_999),
    integer('resources', 'debt', 99_999_999),
    integer('combat', 'life', 99_999_999, 1),
    integer('combat', 'maxLife', 99_999_999, 1),
    integer('combat', 'healings', 99),
    integer('combat', 'tacticTier', 75, 1),
    integer('combat', 'brutalityTier', 75, 1),
    integer('combat', 'survivalTier', 75, 1),
    integer('world', 'curseCounter', 99_999),
    RuntimeField('world', 'heroInfection', 'number', 0, 500),
    RuntimeField('world', 'gameTimeS', 'number', 0, 604_800),
    RuntimeField('world', 'stopGameTime', 'boolean'),
    RuntimeField('combat', 'lifeLock', 'boolean'),
    RuntimeField('world', 'gameSpeed', 'number', 0.25, 3),
    RuntimeField('world', 'noMalaise', 'boolean'),
    RuntimeField('world', 'unlimitedJumps', 'boolean'),
    RuntimeField('combat', 'invincible', 'boolean'),
    RuntimeField('combat', 'noSkillCooldowns', 'boolean'),
    RuntimeField('combat', 'noKnockback', 'boolean'),
    RuntimeField('combat', 'unlimitedFlasks', 'boolean'),
    RuntimeField('combat', 'oneHitKills', 'boolean'),
    RuntimeField('combat', 'invisible', 'boolean'),
    RuntimeField('combat', 'rapidFire', 'boolean'),
    RuntimeField('resources', 'infiniteGold', 'boolean'),
    RuntimeField('resources', 'infiniteCells', 'boolean'),
    RuntimeField('combat', 'infiniteAmmo', 'boolean'),
    *PROGRESSION_FIELDS,
    *RUNE_STATE,
    integer('world', 'blueprintDropChance', 100, -1),
    integer('world', 'scrollFragments', 3),
    integer('world', 'activeBossCells', 5),
    RuntimeField('world', 'freeMovement', 'boolean'),
    RuntimeField('world', 'movementSpeed', 'number', 0.25, 3),
    RuntimeField('combat', 'damageMultiplier', 'number', 0.25, 3),
    integer('resources', 'cellsMultiplier', CELL_DROP_MULTIPLIER_MAX, 1),
    *(integer('world', name, 100, -1) for name in LOOT_CHANCES),
    RuntimeField('world', 'ignoreDoorConditions', 'boolean'),
    integer('world', 'extraJumps', 99),
    RuntimeField('world', 'revealHidden', 'boolean'),
    JUMP_OVERRIDE,
)

_EFFECT_OPERATIONS = {
    'unlimitedJumps': 121,
    'invincible': 125,
    'unlimitedFlasks': 126,
    'noSkillCooldowns': 127,
    'noKnockback': 128,
    'rapidFire': 129,
    'oneHitKills': 130,
    'invisible': 131,
    'infiniteAmmo': 134,
    'infiniteGold': 136,
    'infiniteCells': 137,
    'blueprintDropChance': 143,
    'freeMovement': 144,
    'movementSpeed': 153,
    'damageMultiplier': 154,
    'cellsMultiplier': 155,
    'equipmentDropChance': 156,
    'extraFoodDropChance': 157,
    'extraGemDropChance': 158,
    'ignoreDoorConditions': 159,
    'extraJumps': 169,
    'revealHidden': 170,
}
EDITABLE = {
    field.name: (_EFFECT_OPERATIONS.get(field.name, index), field)
    for index, field in enumerate(FIELDS, 1)
    if field not in (*RUNE_STATE, JUMP_OVERRIDE) and field.name != 'noMalaise'
}
SESSION_PLACEHOLDER = "/private/tmp/mgt-dc-00000000"
REQUEST_HEADER = Struct("<iiiii")
SPAWN_EQUIPMENT = 100
DISABLE_EFFECTS = 101
ADD_MUTATION = 102
REMOVE_MUTATION = 103
ADD_AFFIX = 104
REMOVE_AFFIX = 105
REVEAL_MAP = 106
ACTIVATE_TELEPORTERS = 160
SPAWN_ENEMY = 107
# The area's shown kills are its total minus its remaining counter; the overlay
# writes that counter in the scene given as the request target.
SET_AREA_KILLS = 174
TAKE_EXIT = 108
CLEAR_ROOM = 110
ADD_SCROLL = 111
REFILL_FLASKS = 112
REFRESH_SHOP = 113
RESTOCK_SHOP = 140
IMMUNE_MALAISE = 122
SET_AMMO = {"weapon1": 171, "weapon2": 172}
# Lock target word = existing field operation. Value 0 releases. A positive
# value encodes target + 1, including zero curse/fragments and native factors.
SET_METRIC_LOCK = 173
RUN_LOCKS = (*SCROLL_ITEMS, "curseCounter", "scrollFragments")
# Ordinary values with one current run/actor/inventory owner. The static edit
# uses expected_target; a RUN_LOCKS command carries the same token as four bytes.
# The owner token also covers the profile, so the saved values below use it too.
PROFILE_EDITS = ("activeBossCells", *(field.name for field in PROGRESSION_FIELDS))
METRIC_OWNER_FIELDS = ("life", "maxLife", "cells", "money", "healings", *RUN_LOCKS, "gameTimeS", "extraJumps",
                       "heroInfection", *PROFILE_EDITS)
FACTOR_LOCKS = ("movementSpeed", "damageMultiplier", "cellsMultiplier")
# APPLY_PREFERENCES uses three more bits after the three loot percentages
# to distinguish explicitly pinned neutral factors from released controls.
FACTOR_LOCK_SHIFT = len(LOOT_CHANCES) * DROP_CHANCE_BITS
SET_GEAR_LEVEL = 123
GEAR_LEVEL_MIN = 1
GEAR_LEVEL_MAX = 50
REFORGE_AFFIXES = 132
SET_GEAR_QUALITY = 139
EQUIPMENT_SLOTS = ("weapon1", "weapon2", "skill1", "skill2", "amulet", "backpack")
RESET_MUTATIONS = 133
DLC_IDS = ("RiseOfTheGiant", "TheBadSeed", "FatalFalls", "TheQueenAndTheSea", "Purple")
DECIMAL_SCALE = 100
# APPLY_PREFERENCES target word: three unsigned 9-bit percentages (25–300).
# Slot order is a wire contract, independent of the observation FIELDS order.
PREFERENCE_MULTIPLIERS = ('gameSpeed', 'movementSpeed', 'damageMultiplier')
PREFERENCE_MULTIPLIER_BITS = 9
PREFERENCE_MULTIPLIER_MASK = (1 << PREFERENCE_MULTIPLIER_BITS) - 1

GRANT_RUNE = 135
OUTFIT = 141
HEAD = 145
MAKE_LEGENDARY = 146
APPLY_PREFERENCES = 142
COLLECTOR_COMPLETE = 147
DISCOVER_BLUEPRINT = 152
# Base-game, ordinary optional enemy drops at 0 Boss Cells on build 23762174.
# The Swift live catalog checks source witnesses against the actual installed data.
DISCOVERABLE_GEAR_BLUEPRINTS = (
    "Anathema",
    "BarrelLauncher",
    "CupidityDagger",
    "HeavyAxe",
    "IceShield",
    "Misericord",
    "MoneyShooter",
    "OilSword",
    "SpikedBoots",
    "Tombstone",
    "Whip",
)
DISCOVERABLE_OUTFIT_BLUEPRINTS = (
    "GuillainThief",
    "PrisonerCrossbowMan",
    "PrisonerKamikaze",
    "PrisonerSkeleton",
)
DISCOVERABLE_BLUEPRINTS = DISCOVERABLE_GEAR_BLUEPRINTS + DISCOVERABLE_OUTFIT_BLUEPRINTS
PREFERENCE_FLAGS = tuple(
    field.name for field in FIELDS if field.kind == 'boolean' and field not in (*RUNE_STATE, JUMP_OVERRIDE)
)
# APPLY_PREFERENCES argument: low toggle bits, 7-bit Blueprint chance, 5-bit cell bonus.
BLUEPRINT_CHANCE_SHIFT = len(PREFERENCE_FLAGS)
CELL_DROP_BONUS_SHIFT = BLUEPRINT_CHANCE_SHIFT + DROP_CHANCE_BITS
