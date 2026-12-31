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
    assert declaration["steamAppId"].isdigit()
    assert normalized_manifest(load_manifest("demonic_mahjong"))["supportedBuild"] == supported

    header = MODULE / supported["nativeUUIDHeader"]
    expected = native_header(supported, game_name=declaration["displayName"])
    assert header.read_text(encoding="utf-8") == expected

    c_source = (MODULE / "native/CommandMailbox.c").read_text(encoding="utf-8")
    assert '#include "SupportedBuildIdentity.h"' in c_source
    assert "MGT_SUPPORTED_GAME_UUID_BYTES" in c_source or "mgt_rdv_game_uuid" in c_source


def check_command_flags() -> None:
    rules = {row["name"]: row for row in json.loads((MODULE / "commands.json").read_text(encoding="utf-8"))}
    for name in ("status", "diagnostics"):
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


def check_standard_layout_and_workbench() -> None:
    workbench = json.loads((MODULE / "workbench.json").read_text(encoding="utf-8"))
    assert workbench["session"].get("refreshAfterSaveRestore") is True
    management = workbench["management"]
    assert {"progression", "characters", "talents", "runInventory"} <= set(management["saveEditor"]["icons"])

    sections = {sec["id"]: sec for sec in workbench["sections"]}
    assert [m["id"] for m in sections["values"]["groups"][0]["metrics"]] == [
        "health", "soul", "coins", "drawsRemaining"
    ]
    for group in sections["values"]["groups"]:
        for metric in group["metrics"]:
            if metric.get("style") == "percent":
                assert metric.get("resetTitle") == "demonicMahjong.stat.resetMultiplier", metric["id"]

    page_shortcut_slots: list[str] = []
    for sec in workbench["sections"]:
        for grp in sec["groups"]:
            if grp["kind"] != "rows":
                continue
            for row in grp["rows"]:
                if row["kind"] == "speed":
                    page_shortcut_slots.extend(["decreaseGameSpeed", "increaseGameSpeed"])
                elif row.get("shortcut") is True:
                    page_shortcut_slots.append(row["id"])
                paired = row.get("pairedAction")
                if isinstance(paired, dict) and paired.get("shortcut") is True:
                    page_shortcut_slots.append(paired["id"])
    if workbench["session"].get("disableAll") is not None:
        page_shortcut_slots.append("disableAll")
    slots = workbench["shortcuts"]["slots"]
    assert slots == page_shortcut_slots, (slots, page_shortcut_slots)
    for sec in workbench["sections"]:
        for grp in sec["groups"]:
            if grp["kind"] != "rows":
                continue
            for row in grp["rows"]:
                if row["kind"] == "toggle":
                    assert row.get("shortcut") is True, row["id"]
                elif row["kind"] == "action" and sec["id"] != "progression":
                    assert row.get("shortcut") is True, row["id"]

    bulk_unlocks = {
        "unlockAllCharacters", "maxCharacterLevels", "unlockAllCollections",
        "unlockAllAvailability", "unlockAllPatterns",
    }
    for grp in sections["progression"]["groups"]:
        if grp["kind"] == "rows":
            for row in grp["rows"]:
                if row["id"] in bulk_unlocks:
                    assert row.get("confirmation") and not row.get("shortcut"), row["id"]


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


def main() -> None:
    check_pack_contract("demonic_mahjong", namespace="demonicMahjong")
    check_supported_build()
    check_command_flags()
    check_standard_layout_and_workbench()
    check_inventory_alignment()
    print("demonic_mahjong_module_contracts_ok")


if __name__ == "__main__":
    main()
