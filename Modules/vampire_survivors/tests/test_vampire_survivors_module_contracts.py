"""Portable module contract, manifest, build identity, and inventory checks."""

import json
from pathlib import Path
import re
import sys

MODULE = Path(__file__).resolve().parents[1]
ROOT = MODULE.parents[1]
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "Tools")]

from module_contract_helpers import check_pack_contract  # noqa: E402
from module_support import load_manifest, normalized_manifest  # noqa: E402
from supported_build import native_header, validate_supported_build  # noqa: E402


def check_supported_build() -> None:
    manifest_path = MODULE / "module.json"
    declaration = json.loads(manifest_path.read_text(encoding="utf-8"))
    supported = validate_supported_build(manifest_path)
    assert supported == declaration["supportedBuild"]
    assert declaration["steamAppId"] == "1794680"
    assert normalized_manifest(load_manifest("vampire_survivors"))["supportedBuild"] == supported

    header = MODULE / supported["nativeUUIDHeader"]
    expected = native_header(supported, game_name=declaration["displayName"])
    assert header.read_text(encoding="utf-8") == expected

    c_source = (MODULE / "native/CommandMailbox.c").read_text(encoding="utf-8")
    assert '#include "SupportedBuildIdentity.h"' in c_source
    assert "MGT_SUPPORTED_GAME_UUID_BYTES" in c_source or "mgt_rdv_game_uuid" in c_source


def check_command_flags() -> None:
    rules = {row["name"]: row for row in json.loads((MODULE / "commands.json").read_text(encoding="utf-8"))}
    for name in ("status", "diagnostics", "list_profiles"):
        assert rules[name]["pureObservation"] is True, name
        assert rules[name]["requiresTrustedTarget"] is False, name
        assert rules[name]["requiresTargetOwnership"] is False, name
    for name in ("prepare", "restore"):
        assert rules[name]["requiresTrustedTarget"] is False, name
        assert rules[name]["requiresTargetOwnership"] is True, name
        assert rules[name]["supportsOfflineIntent"] is False, name
    for name, ownership in (("local_disconnect", False), ("local_disable_all", True), ("local_quit", True)):
        assert rules[name]["requiresTrustedTarget"] is False, name
        assert rules[name]["supportsOfflineIntent"] is False, name
        assert rules[name]["requiresTargetOwnership"] is ownership, name
    for name in ("set_game_speed", "set_toggle", "set_multiplier", "disable_all", "quit", "load_profile", "restore_settings"):
        assert rules[name]["requiresTrustedTarget"] is True, name
        assert rules[name]["supportsOfflineIntent"] is True, name
        assert rules[name]["requiresTargetOwnership"] is True, name
    for name in ("save_profile", "delete_profile", "manage_newer_profile"):
        assert rules[name]["requiresTrustedTarget"] is False, name
        assert rules[name]["supportsOfflineIntent"] is False, name
        assert rules[name]["requiresTargetOwnership"] is False, name


def check_standard_layout_and_workbench() -> None:
    workbench = json.loads((MODULE / "workbench.json").read_text(encoding="utf-8"))
    assert workbench["session"].get("refreshAfterSaveRestore") is True
    assert workbench["session"].get("observedReadiness") is True
    management = workbench["management"]
    assert {"currencies", "powerups", "eggs", "progression", "options"} <= set(management["saveEditor"]["icons"])

    sections = {sec["id"]: sec for sec in workbench["sections"]}
    assert list(sections) == ["values", "common", "run", "equipment", "progression", "management"]
    assert [m["id"] for m in sections["values"]["groups"][0]["metrics"]] == [
        "health", "level", "coins", "stageTime"
    ]
    all_value_metrics = {
        m["id"]: m
        for grp in sections["values"]["groups"]
        if grp["kind"] == "metrics"
        for m in grp["metrics"]
    }
    assert "adventureStars" in all_value_metrics
    for mul_id in ("damageMultiplier", "xpMultiplier", "coinMultiplier", "enemySpeedMultiplier", "stageTimerSpeed"):
        metric = all_value_metrics[mul_id]
        assert metric.get("style") == "percent", mul_id
        assert metric.get("resetTitle") == "vampireSurvivors.stat.resetMultiplier", mul_id
        assert metric["edit"]["percent"]["reset"] == 1, mul_id
    defang = all_value_metrics["defang"]
    assert defang["edit"]["percent"]["meaning"] == "absoluteProbability"
    assert "reset" not in defang["edit"]["percent"]

    shortcut_rows = [
        row["id"]
        for sec in workbench["sections"]
        for grp in sec["groups"]
        if grp["kind"] == "rows"
        for row in grp["rows"]
        if row.get("shortcut") is True
    ]
    common_ids = [
        row["id"]
        for grp in sections["common"]["groups"]
        if grp["kind"] == "rows"
        for row in grp["rows"]
    ]
    assert "bestTreasure" in common_ids and "quickTreasureAnim" in common_ids, common_ids
    assert "triggerRandomEvent" in shortcut_rows, shortcut_rows
    slots = workbench["shortcuts"]["slots"]
    assert set(slots) == set(shortcut_rows) | {"decreaseGameSpeed", "increaseGameSpeed", "disableAll"}

    bulk_unlocks = {
        "maxAllPowerUps", "unlockAllCharacters", "unlockAllStages",
        "unlockAllArcanas", "unlockAllCollection", "unlockAllSecrets",
    }
    seen_bulk: set[str] = set()
    for grp in sections["progression"]["groups"]:
        if grp["kind"] == "rows":
            for row in grp["rows"]:
                if row["id"] in bulk_unlocks:
                    seen_bulk.add(row["id"])
                    assert row.get("confirmation") and not row.get("shortcut"), row["id"]
    assert seen_bulk == bulk_unlocks


def check_localization_parity() -> None:
    en = json.loads((MODULE / "presentation/Localization/vampire_survivors.en.json").read_text(encoding="utf-8"))
    zh = json.loads((MODULE / "presentation/Localization/vampire_survivors.zh-CN.json").read_text(encoding="utf-8"))
    assert en["schemaVersion"] == 1 and zh["schemaVersion"] == 1
    assert set(en["entries"]) == set(zh["entries"]), (
        sorted(set(en["entries"]) - set(zh["entries"])),
        sorted(set(zh["entries"]) - set(en["entries"])),
    )


def check_inventory_alignment() -> None:
    workbench = json.loads((MODULE / "workbench.json").read_text(encoding="utf-8"))
    functions_md = (MODULE / "evidence/functions.md").read_text(encoding="utf-8")

    control_ids: list[str] = []

    def walk(node: object) -> None:
        if isinstance(node, dict):
            if "id" in node and any(key in node for key in ("action", "edit", "icon")):
                control_ids.append(str(node["id"]))
            for value in node.values():
                walk(value)
        elif isinstance(node, list):
            for item in node:
                walk(item)

    for section in workbench["sections"]:
        for group in section["groups"]:
            walk(group)

    missing = [
        cid for cid in control_ids if not re.search(rf"^\|[^|]*`{re.escape(cid)}`", functions_md, re.MULTILINE)
    ]
    assert not missing, f"Controls missing from evidence/functions.md: {missing}"


def check_catalog_integrity() -> None:
    catalog = json.loads(
        (MODULE / "evidence/1.17.129-27500607/game_catalog.json").read_text(encoding="utf-8")
    )
    for section in ("weapons", "characters", "stages", "powerups", "arcanas", "pickups", "events", "secrets"):
        items = catalog[section]
        assert items, section
        for key, entry in items.items():
            en, zh = entry.get("en", ""), entry.get("zhCN", "")
            assert en and en not in ("en", "en en", "zh-CN"), (section, key, entry)
            assert zh and zh not in ("en", "zh-CN"), (section, key, entry)
    assert catalog["weapons"]["WHIP"]["en"] == "Whip" and catalog["weapons"]["WHIP"]["zhCN"] == "神鞭"
    assert "Antonio" in catalog["characters"]["ANTONIO"]["en"]
    assert catalog["powerups"]["POWER"]["en"] == "Might" and catalog["powerups"]["POWER"]["zhCN"] == "力量"
    assert catalog["pickups"]["ROAST"]["en"] == "Floor Chicken" and catalog["pickups"]["ROAST"]["zhCN"] == "烤鸡"
    assert catalog["events"]["CANDYBOX"]["en"] == "Candybox" and catalog["events"]["CANDYBOX"]["zhCN"] == "糖果盒"
    assert catalog["events"]["LUCK_BOOST"]["en"] == "Luck Boost" and catalog["events"]["LUCK_BOOST"]["zhCN"] == "好运来"
    assert catalog["stages"]["FOREST"]["en"] == "Mad Forest" and catalog["stages"]["FOREST"]["zhCN"] == "疯狂森林"
    assert "Awake" in catalog["arcanas"]["4"]["en"] and "苏醒" in catalog["arcanas"]["4"]["zhCN"]

    # Every curated pickup and random event must exist in the official bilingual catalog with CJK zh-CN names,
    # and pickup choices must use flat section headers (never nested submenus).
    swift_src = (MODULE / "worker/VampireSurvivorsCatalog.swift").read_text(encoding="utf-8")
    assert "menu:" not in swift_src, "pickupChoice must use flat section grouping, never nested menu submenus"
    for array_name, section in (("curatedPickupIDs", "pickups"), ("curatedEventIDs", "events")):
        match = re.search(rf"static let {array_name}: \[String\] = \[(.*?)\]", swift_src, re.DOTALL)
        assert match, array_name
        ids = re.findall(r'"([^"]+)"', match.group(1))
        assert ids, array_name
        for item_id in ids:
            assert item_id in catalog[section], f"{array_name} contains unknown ID {item_id}"
            zh = catalog[section][item_id]["zhCN"]
            assert re.search(r"[\u4e00-\u9fff]", zh), f"{array_name}[{item_id}] lacks official zh-CN name: {zh!r}"


def main() -> None:
    check_pack_contract("vampire_survivors", namespace="vampireSurvivors")
    check_supported_build()
    check_command_flags()
    check_standard_layout_and_workbench()
    check_localization_parity()
    check_catalog_integrity()
    check_inventory_alignment()
    print("vampire_survivors_module_contracts_ok")


if __name__ == "__main__":
    main()
