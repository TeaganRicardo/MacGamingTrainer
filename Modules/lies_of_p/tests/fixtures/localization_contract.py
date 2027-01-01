"""Validate the two pack locale catalogs without compiling or launching a game."""
from collections import Counter
import json
from pathlib import Path
import re
import sys

MODULE = Path(__file__).resolve().parents[2]
DIRECT_KEY = re.compile(r'"(liesOfP(?:\.[A-Za-z][A-Za-z0-9_]*)+)"')
NAMESPACES = {"section", "vital", "metric", "stat", "feature", "shortcut", "status", "manage",
              "profile", "diagnostics", "saveEditor", "workbench", "error", "warning"}
PLACEHOLDER = re.compile(r"\{[^{}]+\}")
# Literal references are checked individually; these old prefix constructors
# must also disappear even when their suffix is assembled at runtime.
RETIRED_PREFIXES = tuple("liesOfP." + name + "." for name in
                         ("boost", "search", "profiles", "detail", "issue", "preparation", "save"))


def unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise AssertionError(f"Duplicate JSON key: {key}")
        result[key] = value
    return result


def load_catalog(path):
    catalog = json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=unique_object)
    assert catalog["schemaVersion"] == 1, f"Unsupported locale schema: {path.name}"
    entries = catalog["entries"]
    assert isinstance(entries, dict) and entries, f"Empty locale: {path.name}"
    assert all(isinstance(value, str) and value.strip() for value in entries.values()), path.name
    return entries


def known_dynamic_keys():
    # Keep these suffix sets aligned with the current literal constructors in
    # LiesOfPWorkbench, LiesOfPWorker and LiesOfPSaveCodec. Update this witness
    # with the associated implementation when adding/migrating a domain.
    states = {"unchecked", "notInstalled", "notRunning", "launching", "signatureRequired",
              "incompatible", "restartRequired", "available", "connected", "transportUnavailable", "awaitingObservation"}
    status = (states - {"connected", "restartRequired"}) | {"waiting"}
    detail = states | {"waiting"}
    preparation = {"missing", "stock", "prepared", "repair", "conflict", "newer"}
    diagnostics = {"profiles", "saves", "profiles.count", "saves.count"}
    save = {"progression", "inventory", "level", "nextLevel", "vitality", "vigor",
            "capacity", "motivity", "technique", "advance", "progressionReadOnly",
            "progressionWarning", "levelFollowsInvestment", "invalidProgression",
            "humanityWarning", "invalidHumanity", "upgradeWarning", "invalidUpgrade",
            "countWarning", "itemReadOnly", "unsupported", "unreadable", "wrongMember",
            "chooseMember", "invalidCount", "unknownItem", "weapons", "weaponUpgrade",
            "handleUpgrade", "upgradeReadOnly", "humanity", "humanityLevel"}
    return {f"liesOfP.{prefix}.{suffix}" for prefix, values in (
        ("status", status), ("status.detail", detail), ("manage.signing", preparation),
        ("diagnostics", diagnostics), ("saveEditor", save)
    ) for suffix in values} | {f"liesOfP.feature.selectedItem.rule{i}" for i in range(1,30)}


def direct_keys(module):
    # Production declarations and source strings, not docs, translation
    # dictionaries or negative fixture assertions. Dynamic keys are covered
    # separately above rather than claimed discoverable by this literal scan.
    paths = [module / name for name in ("workbench.json", "commands.json", "module.json")]
    for directory in ("worker", "native"):
        paths.extend(path for path in (module / directory).rglob("*")
                     if path.is_file() and path.suffix in {".swift", ".c", ".h", ".m", ".json"})
    keys = set()
    for path in paths:
        text = path.read_text(encoding="utf-8")
        assert not any(prefix in text for prefix in RETIRED_PREFIXES), f"Retired localization prefix in {path.relative_to(module)}"
        keys.update(DIRECT_KEY.findall(text))
    return keys


def verify_item_names(module):
    catalog = json.loads((module / "data/item_names.json").read_text(encoding="utf-8"),
                         object_pairs_hook=unique_object)
    assert set(catalog) == {"schemaVersion", "items", "weapons"} and catalog["schemaVersion"] == 1
    items, weapons = catalog["items"], catalog["weapons"]

    def label(pair):
        assert set(pair) == {"en", "zh-CN"}
        assert all(isinstance(text, str) and text.strip() and text == text.strip()
                   and "\n" not in text and "\r" not in text for text in pair.values()), pair

    # The hash-pinned stock data has 846 common item rows: 767 names that
    # match the same localization identity/source hash in both languages,
    # and 79 absent in both cultures. No manufactured name or opaque code.
    assert len(items) == 767
    for code, pair in items.items():
        label(pair)
        assert all(text != code for text in pair.values()), code
    assert "Collection_Record_1" not in items
    assert sum(len(pairs) for pairs in weapons.values()) == 16
    for handle, pairs in weapons.items():
        for blade, pair in pairs.items():
            label(pair)
            assert items[handle] == items[blade] == pair
    assert items["Consume_Throw_Gear"] == {"en": "Sawtoothed Wheel", "zh-CN": "锯齿形车轮"}
    assert items["Consume_Rechargeable_1"] == {"en": "Pulse Cell", "zh-CN": "脉冲电池"}
    assert items["Consume_Monard_Lamp"] == {"en": "Monad's Lamp", "zh-CN": "摩纳德之灯"}
    assert weapons["WP_PC_HND_DragonGlaive"]["WP_PC_BLD_DragonGlaive"] == {
        "en": "Azure Dragon Crescent Glaive", "zh-CN": "青龙偃月刀"}
    return len(items), sum(len(pairs) for pairs in weapons.values())


def verify(module=MODULE):
    directory = module / "presentation" / "Localization"
    en = load_catalog(directory / "lies_of_p.en.json")
    zh = load_catalog(directory / "lies_of_p.zh-CN.json")
    root = module.parents[1]
    sys.path.insert(0, str(root / "tests"))
    from module_contract_helpers import load_strings_table
    host_en = load_strings_table(root / "Resources/Localization/en.lproj/Host.strings")
    host_zh = load_strings_table(root / "Resources/Localization/zh-CN.lproj/Host.strings")
    workbench = (module / "workbench.json").read_text()
    assert en.keys() == zh.keys(), f"Locale keys differ: EN-only {en.keys() - zh.keys()}, zh-only {zh.keys() - en.keys()}"
    for key in en:
        parts = key.split(".")
        assert len(parts) >= 3 and parts[0] == "liesOfP" and parts[1] in NAMESPACES, (
            f"Nonstandard localization namespace: {key}"
        )
        assert Counter(PLACEHOLDER.findall(en[key])) == Counter(PLACEHOLDER.findall(zh[key])), (
            f"Placeholder multiset differs: {key}"
        )
    # The finite native rule number, never an arbitrary item identifier, is
    # the localized editor identity. Prove every rule, cap and official name
    # against the pinned native whitelist and existing bilingual catalog.
    table = (module / "native/LiesOfPItemEventPolicy.h").read_text().split("lop_ordinary_items[] = {", 1)[1].split("};", 1)[0]
    rules = re.findall(r'\{"([^"]+)",\s*\d+,\s*(\d+)\}', table)
    assert len(rules) == 29 and len({code for code, _ in rules}) == 29
    swift = (module / "worker/LiesOfPSession.swift").read_text()
    caps = re.search(r"static let stockCaps = \[([\d,]+)\]", swift)
    assert caps and [int(n) for n in caps.group(1).split(",")] == [int(cap) for _, cap in rules]
    names = json.loads((module / "data/item_names.json").read_text())["items"]
    humanity = json.loads((module / "data/save_rules.json").read_text())
    bands = re.search(r"static let thresholds = \[([\d,]+)\]", swift)
    assert bands and [int(n) for n in bands.group(1).split(",")] == [row["minimum"] for row in humanity["humanity"]]
    assert humanity["humanityMax"] == 1800 and "static let maximum = 1800" in swift
    # Wheels are ordinary item rule 18. Never expose a duplicate editor.
    assert rules[17][0] == "Consume_Throw_Gear"
    assert not any("wheel" in key.lower() or "refill" in key.lower() for key in en)
    assert zh["liesOfP.feature.acquisition.increaseHumanity"] == "增加人性"
    for i, (code, _) in enumerate(rules, 1):
        key = f"liesOfP.feature.selectedItem.rule{i}"
        assert en[key] == names[code]["en"] + " · {0}/{1} · Storage {2}"
        assert zh[key] == names[code]["zh-CN"] + " · {0}/{1} · 仓库 {2}"
    required = direct_keys(module) | known_dynamic_keys()
    assert required <= en.keys(), f"Missing localized keys: {sorted(required - en.keys())}"
    retired = {f"liesOfP.error.{suffix}" for suffix in
               ("refillFailed", "settingsFailed", "disconnectFailed", "ergoFailed", "launchFailed")}
    assert not retired & en.keys(), f"Reintroduced retired errors: {sorted(retired & en.keys())}"
    assert zh["liesOfP.stat.vigor"] == zh["liesOfP.saveEditor.vigor"] == "持久力"
    assert zh["liesOfP.stat.capacity"] == zh["liesOfP.saveEditor.capacity"] == "负重"
    assert zh["liesOfP.vital.stamina"] == "精力"
    assert zh["liesOfP.vital.fable"] == "虚构" and zh["liesOfP.vital.legion"] == "军团"
    assert zh["liesOfP.metric.ergo"] == "自我素" and zh["liesOfP.metric.humanity"] == "人性"
    assert host_zh["host.control.prepareDebugSignature"] == "准备调试签名"
    assert '"host.control.prepareDebugSignature"' in workbench
    assert zh["liesOfP.status.signatureRequired"] == "需要连接签名"
    assert host_en["host.control.prepareDebugSignature"] == "Prepare Debug Signature"
    assert en["liesOfP.status.signatureRequired"] == "Connection Signature Required"
    labels = {
        "gameSpeed": ("游戏速度", "Game Speed"),
        "preventDamage": ("无敌模式", "Invincibility"),
        "keepHealth": ("无限生命", "Infinite Health"),
        "keepStamina": ("无限精力", "Infinite Stamina"),
        "keepFable": ("无限虚构", "Infinite Fable"),
        "keepLegion": ("无限军团", "Infinite Legion"),
        "keepDurability": ("无限武器耐久", "Infinite Weapon Durability"),
        "keepConsumables": ("无限消耗品", "Infinite Consumables"),
        "keepPulseCells": ("无限脉冲电池", "Infinite Pulse Cells"),
        "ergoGain": ("自我素获取倍率", "Ergo Gain Multiplier"),
        "damageMultiplier": ("伤害倍率", "Damage Multiplier"),
        "defenseMultiplier": ("防御倍率", "Defense Multiplier"),
        "movementSpeedMultiplier": ("移动速度", "Movement Speed"),
        "attackSpeedMultiplier": ("攻击速度", "Attack Speed"),
        "perfectGuardMultiplier": ("完美防御窗口", "Perfect Guard Window"),
        "removeWeightPenalty": ("无负重惩罚", "No Weight Penalty"),
        "visualConcealment": ("隐身模式", "Stealth Mode"),
        "retainDeathErgo": ("死亡保留自我素", "Keep Ergo on Death"),
        "oneHitOrdinary": ("一击必杀", "One-Hit Kill"),
        "lightDash": ("轻量闪避", "Light Dodge"),
        "preventEnvironmentalBuildup": ("免疫环境异常", "Environmental Immunity"),
        "holdConsumableBuffs": ("无限增益时长", "Infinite Buff Duration"),
        "ordinaryStagger": ("快速失衡", "Instant Stagger"),
        "keepReinforcementMaterials": ("无限强化材料", "Infinite Upgrade Materials"),
        "keepSpecialGrindstone": ("无限特殊研磨石", "Infinite Special Grindstone"),
        "enemyAnimationMultiplier": ("敌人动画速度", "Enemy Animation Speed"),
        "criticalRate": ("暴击率", "Critical Chance"),
        "flight": ("自由飞行", "Free Flight"),
        "dropRate100": ("100% 掉落率", "100% Drop Rate"),
    }
    shared = {
        "gameSpeed": "gameSpeed", "preventDamage": "invincibility", "keepHealth": "infiniteHealth",
        "damageMultiplier": "damageMultiplier", "movementSpeedMultiplier": "movementSpeed",
        "attackSpeedMultiplier": "attackSpeed", "visualConcealment": "stealthMode",
        "oneHitOrdinary": "oneHitKill",
    }
    for feature, expected in labels.items():
        key = f"liesOfP.feature.{feature}"
        if feature in shared:
            token = "host.control." + shared[feature]
            assert json.dumps(token) in workbench and key not in zh and key not in en, key
            assert (host_zh[token], host_en[token]) == expected, token
        else:
            assert (zh[key], en[key]) == expected, key
    assert "一击破防" in zh["liesOfP.feature.ordinaryStagger.search"]
    for feature in ("damageMultiplier", "defenseMultiplier", "oneHitOrdinary", "ordinaryStagger", "enemyAnimationMultiplier"):
        key = f"liesOfP.feature.{feature}.help"
        assert not any(term in zh[key] for term in ("普通敌人", "可重生", "首领除外")), key
        assert not any(term in en[key].lower() for term in ("ordinary enemies", "respawning", "except bosses")), key
    assert "尚未确认" in zh["liesOfP.error.weightCleanupPending"] and "not yet confirmed" in en["liesOfP.error.weightCleanupPending"]
    assert not any(key.startswith("liesOfP.stat.boost.") for key in en), "Retired temporary-stat messaging"
    assert zh["liesOfP.section.combat"] == "战斗与探索" and en["liesOfP.section.combat"] == "Combat & Exploration"
    assert zh["liesOfP.section.selectedInventory"] == "物品与成长" and en["liesOfP.section.selectedInventory"] == "Items & Progression"
    assert zh["liesOfP.metric.selectedItemCount"] == "携带数量" and en["liesOfP.metric.selectedItemCount"] == "Amount Held"
    assert zh["liesOfP.metric.humanityIncreaseAmount"] == "人性增加量" and en["liesOfP.metric.humanityIncreaseAmount"] == "Humanity Increase"
    assert zh["liesOfP.metric.durability"] == "武器耐久度"
    assert en["liesOfP.metric.durability"] == "Weapon Durability"
    assert en.keys() == required, f"Unreferenced localization keys: {sorted(en.keys() - required)}"
    items, pairs = verify_item_names(module)
    print(f"lies_of_p_localization_ok: {len(en)} matching keys, {len(required)} required references, "
          f"{items} stock item names and {pairs} verified weapon pairs")


if __name__ == "__main__":
    verify()
