"""Backend-free Hades I engine observations for the portable state journeys."""

from copy import deepcopy

HERO = "fixture-session:1:2:40000"
ROOM = "fixture-session:1:room:3"
OWNER = {"heroId": HERO}
PROCESS = {"kind": "process", "pid": 42}
ALIASES = {"infiniteHealth": "fullHealth", "infiniteMoney": "moneyNoDecrease",
           "infiniteRerolls": "rerollsNoDecrease", "forceEnableRerolls": "forceRerolls"}
TOGGLES = (
    "invincibility", "infiniteMoney", "infiniteRerolls", "fullGodGauge", "infiniteHealth", "infiniteAmmo",
    "forceEnableRerolls", "autoFishing", "freezeTightDeadline", "boonRarityEnabled", "moneyMultiplierEnabled",
    "resourceMultiplierEnabled", "infiniteCast",
)
MULTIPLIERS = (
    "damageMultiplier", "incomingDamageMultiplier", "moveSpeedMultiplier", "attackSpeedMultiplier",
    "dashIntervalMultiplier", "enemyProjectileSpeedMultiplier", "enemyHealthMultiplier", "attackHitboxMultiplier",
    "specialHitboxMultiplier", "castDurationMultiplier", "chargeSpeedMultiplier", "castHitboxMultiplier",
    "dashSpeedMultiplier",
)
METRIC_GATES = tuple(name + "Locked" for name in (*MULTIPLIERS, "dashBonus", "dodgeBonus", "criticalBonus"))


def defaults(**changes):
    return dict(
        dict.fromkeys((*TOGGLES, *METRIC_GATES), False) | dict.fromkeys(MULTIPLIERS, 1),
        dashBonus=0, dodgeBonus=0, criticalBonus=0, moneyMultiplier=2, resourceMultiplier=2,
        boonRarityTarget="Heroic", boonForceLegendary=False, boonForceDuo=False, fishingChance=None,
        chaosGateChance=None, gameSpeed=1, healthLock=None, moneyLock=None, rerollsLock=None, resourceLocks={},
    ) | changes


def resident_features(*, money=False):
    visible = defaults(infiniteMoney=money)
    names = (*TOGGLES, *METRIC_GATES, *MULTIPLIERS, "dashBonus", "dodgeBonus", "criticalBonus", "moneyMultiplier", "resourceMultiplier")
    return {ALIASES.get(key, key): visible[key] for key in names}


def observation(scene, *, max_gauge=0):
    state = dict(
        scene=scene, status="ready", heroReady=True, heroId=HERO, canOpenSellTraits=False,
        health=50, maxHealth=50, money=100, rerolls=3, godGauge=0, maxGodGauge=max_gauge, invincible=False,
        healthLocked=False, moneyLocked=False, rerollsLocked=False, resourceLocks={}, resourcesReady=True,
        resources={key: 5 if key == "MetaPoints" else 0 for key in (
            "MetaPoints", "Gems", "SuperGems", "LockKeys", "SuperLockKeys", "GiftPoints", "SuperGiftPoints"
        )},
        boonRarityTarget="Heroic", boonForceLegendary=False, boonForceDuo=False, traits=[],
        features=resident_features(), activeFeatures=dict.fromkeys(resident_features(), False),
        dormantFeatures=dict.fromkeys(resident_features(), False),
    )
    state["roomName"] = "DeathArea" if scene == "house" else "RoomOpening"
    if scene == "run":
        state["world"] = dict(
            roomId=ROOM, canChaos=False, canFish=False, chaosReason="native", fishingReason="native",
            doors=[], objects=[], objectReasons=dict.fromkeys(("purge", "trove", "well"), "hades.error.chamberObjectData"),
            occurrenceTargets=[
                {"id": f"npc:{name}", "kind": "character", "sourceId": name}
                for name in ("Sisyphus", "Eurydice", "Patroclus", "Thanatos")
            ] + [{"id": "shop:Charon", "kind": "shop", "sourceId": "Charon"}],
        )
    return state


def receipt(method, state):
    return {"__mgtReceipt": {"id": "fixture", "method": method}, "result": deepcopy(state)}


def host_state(state):
    inverse = {alias: name for name, alias in ALIASES.items()}
    projected = dict(state, connected=True, pid=42, target={"heroId": state["heroId"]})
    projected.pop("gained", None)
    for key in ("healthLock", "moneyLock", "rerollsLock", "fishingChance", "chaosGateChance"):
        projected.setdefault(key, None)
    for k in ("features", "activeFeatures", "dormantFeatures"):
        projected[k] = {inverse.get(name, name): value for name, value in state[k].items()}
    return projected
