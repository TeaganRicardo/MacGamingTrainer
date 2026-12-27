"""Validate the two pack locale catalogs without compiling or launching a game."""
from collections import Counter
import json
from pathlib import Path
import re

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
              "incompatible", "restartRequired", "available", "connected"}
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
    assert en["liesOfP.feature.acquisition.grantWheel"] == "Increase " + names["Consume_Throw_Gear"]["en"] + " Count"
    assert zh["liesOfP.feature.acquisition.grantWheel"] == "增加" + names["Consume_Throw_Gear"]["zh-CN"] + "数量"
    assert zh["liesOfP.feature.acquisition.increaseHumanity"] == "增加人性"
    for i, (code, _) in enumerate(rules, 1):
        key = f"liesOfP.feature.selectedItem.rule{i}"
        assert en[key] == names[code]["en"] + " · Limit at last read {0} · Storage {1}"
        assert zh[key] == names[code]["zh-CN"] + " · 读取时上限 {0} · 仓库 {1}"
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
    assert zh["liesOfP.manage.prepareSigning"] == "准备连接签名"
    assert zh["liesOfP.status.signatureRequired"] == "需要连接签名"
    assert en["liesOfP.manage.prepareSigning"] == "Prepare Connection Signature"
    assert en["liesOfP.status.signatureRequired"] == "Connection Signature Required"
    assert zh["liesOfP.feature.gameSpeed"] == "游戏速度" and en["liesOfP.feature.gameSpeed"] == "Game Speed"
    assert zh["liesOfP.feature.preventDamage"] == "无敌模式" and en["liesOfP.feature.preventDamage"] == "Invincibility"
    assert zh["liesOfP.feature.keepHealth"] == "生命不减" and en["liesOfP.feature.keepHealth"] == "Keep Health"
    assert zh["liesOfP.feature.refill"] == "立即恢复全部" and en["liesOfP.feature.refill"] == "Restore All Now"
    assert zh["liesOfP.feature.keepStamina"] == "无限精力"
    assert zh["liesOfP.feature.keepFable"] == "无限虚构"
    assert zh["liesOfP.feature.keepLegion"] == "无限军团"
    assert zh["liesOfP.feature.keepDurability"] == "武器耐久保护"
    assert en["liesOfP.feature.keepDurability"] == "Weapon Durability Protection"
    assert zh["liesOfP.feature.keepConsumables"] == "消耗品不减"
    assert zh["liesOfP.feature.keepPulseCells"] == "脉冲电池不减"
    assert en["liesOfP.feature.keepPulseCells"] == "Keep Pulse Cells"
    assert zh["liesOfP.feature.ergoGain"] == "自我素获取倍率" and en["liesOfP.feature.ergoGain"] == "Ergo Gain Multiplier"
    assert zh["liesOfP.feature.damageMultiplier"] == "伤害倍率" and en["liesOfP.feature.damageMultiplier"] == "Damage Multiplier"
    assert zh["liesOfP.feature.defenseMultiplier"] == "防御倍率" and en["liesOfP.feature.defenseMultiplier"] == "Defense Multiplier"
    assert zh["liesOfP.feature.movementSpeedMultiplier"] == "移动速度倍率" and en["liesOfP.feature.movementSpeedMultiplier"] == "Move Speed Multiplier"
    assert zh["liesOfP.feature.attackSpeedMultiplier"] == "攻击速度倍率" and en["liesOfP.feature.attackSpeedMultiplier"] == "Attack Speed Multiplier"
    assert zh["liesOfP.feature.perfectGuardMultiplier"] == "完美格挡判定窗口倍率" and en["liesOfP.feature.perfectGuardMultiplier"] == "Perfect Guard Window Multiplier"
    assert zh["liesOfP.feature.removeWeightPenalty"] == "消除负重惩罚" and en["liesOfP.feature.removeWeightPenalty"] == "Remove Weight Penalty"
    assert "尚未确认" in zh["liesOfP.error.weightCleanupPending"] and "not yet confirmed" in en["liesOfP.error.weightCleanupPending"]
    assert zh["liesOfP.feature.visualConcealment"] == "视觉隐蔽（未警觉敌人）" and en["liesOfP.feature.visualConcealment"] == "Visual Concealment (Unalerted Enemies)"
    assert zh["liesOfP.feature.retainDeathErgo"] == "死亡保留自我素" and en["liesOfP.feature.retainDeathErgo"] == "Retain Ergo on Death"
    assert zh["liesOfP.feature.oneHitOrdinary"] == "普通敌人一击击败" and en["liesOfP.feature.oneHitOrdinary"] == "One-Hit Defeat (Ordinary Enemies)"
    assert zh["liesOfP.feature.lightDash"] == "轻负重闪避" and en["liesOfP.feature.lightDash"] == "Light Dodge"
    assert zh["liesOfP.feature.preventEnvironmentalBuildup"] == "环境异常防护" and en["liesOfP.feature.preventEnvironmentalBuildup"] == "Environmental Buildup Protection"
    assert zh["liesOfP.feature.holdConsumableBuffs"] == "冻结特定消耗品增益时长" and en["liesOfP.feature.holdConsumableBuffs"] == "Freeze Certain Consumable Buff Timers"
    assert zh["liesOfP.feature.ordinaryStagger"] == "增强普通敌人失衡累积" and en["liesOfP.feature.ordinaryStagger"] == "Increase Stagger Buildup (Ordinary Enemies)"
    assert zh["liesOfP.feature.keepReinforcementMaterials"] == "刀刃强化材料不减" and en["liesOfP.feature.keepReinforcementMaterials"] == "Keep Blade Reinforcement Materials"
    assert zh["liesOfP.feature.keepSpecialGrindstone"] == "特殊研磨石使用次数不减" and en["liesOfP.feature.keepSpecialGrindstone"] == "Keep Special Grindstone Charges"
    assert zh["liesOfP.feature.enemyAnimationMultiplier"] == "普通敌人动画速度" and en["liesOfP.feature.enemyAnimationMultiplier"] == "Ordinary Enemy Animation Speed"
    assert not any(key.startswith("liesOfP.stat.boost.") for key in en), "Retired temporary-stat messaging"
    assert zh["liesOfP.section.combat"] == "战斗与探索" and en["liesOfP.section.combat"] == "Combat & Exploration"
    assert zh["liesOfP.section.selectedInventory"] == "物品与强化" and en["liesOfP.section.selectedInventory"] == "Items & Upgrades"
    assert zh["liesOfP.section.acquisition"] == "人性" and en["liesOfP.section.acquisition"] == "Humanity"
    assert zh["liesOfP.metric.selectedItemCount"] == "选中物品数量" and en["liesOfP.metric.selectedItemCount"] == "Selected Item Count"
    assert zh["liesOfP.metric.humanityIncreaseAmount"] == "人性增加量" and en["liesOfP.metric.humanityIncreaseAmount"] == "Humanity Increase"
    assert zh["liesOfP.metric.wheelGrantAmount"] == "锯齿形车轮增加量" and en["liesOfP.metric.wheelGrantAmount"] == "Sawtoothed Wheel Increase"
    assert zh["liesOfP.section.attributes"] == "角色属性"
    assert zh["liesOfP.metric.durability"] == "武器耐久度"
    assert en["liesOfP.metric.durability"] == "Weapon Durability"
    assert en.keys() == required, f"Unreferenced localization keys: {sorted(en.keys() - required)}"
    items, pairs = verify_item_names(module)
    print(f"lies_of_p_localization_ok: {len(en)} matching keys, {len(required)} required references, "
          f"{items} stock item names and {pairs} verified weapon pairs")


if __name__ == "__main__":
    verify()
