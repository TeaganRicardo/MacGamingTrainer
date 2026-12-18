"""Permanent collections and prophecy status through the Hades Swift save route."""

import json
import os
import shutil
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
MODULE = ROOT / "Modules/hades"
sys.path[:0] = [str(ROOT / "tests"), str(Path(__file__).parent / "fixtures")]
from hades_save import Entries, build_save, check_edited_save, roots  # noqa: E402
from macos_fixture_policy import launch_fixture  # noqa: E402

def exercise(binary):
    with tempfile.TemporaryDirectory(prefix="mgt-hades-save-progress-") as temporary:
        base = Path(temporary)
        manifest = json.loads((MODULE / "module.json").read_bytes())
        manifest["saveManagement"]["roots"][0]["path"] = str(base / "saves")
        (base / "module.json").write_text(json.dumps(manifest))
        saves = base / "saves"
        saves.mkdir()
        (base / "data").mkdir()
        for name in ("catalog.json", "resource_catalog.json", "world_catalog.json", "save_catalog.json"):
            shutil.copyfile(MODULE / "data" / name, base / "data" / name)
        current = {"Hero": {"Traits": [{"Name": "ZeusWeaponTrait"}]}, "Untouched": 3}
        state = {
            "TraitsTaken": {"ZeusWeaponTrait": True, "PoseidonWeaponTrait": 7, "FutureTrait": 9},
            "QuestStatus": {"FirstClear": "Unlocked", "UnknownProphecy": "Future"},
            "QuestsViewed": {"FirstClear": True},
            "Resources": {"MetaPoints": 12},
            "LifetimeResourcesGained": {"MetaPoints": 13},
        }
        (saves / "Profile1.sav").write_bytes(build_save(state={"GameState": state, "CurrentRun": current}))
        duplicate = {"GameState": {"TraitsTaken": Entries([("ZeusWeaponTrait", True), ("ZeusWeaponTrait", False)])}}
        (saves / "Profile2.sav").write_bytes(build_save(state=duplicate))
        (saves / "Profile3.sav").write_bytes(build_save(state={"GameState": {
            "QuestStatus": {"SwordHammerUpgrades": "Complete"}, "Resources": {"Gems": 7},
        }}))

        (saves / "Profile4.sav").write_bytes(build_save(state={"GameState": {
            "AssistUnlocks": Entries([("FuryAssistTrait", 4), ("SkellyAssistTrait", False),
                                     ("DusaAssistTrait", 2), ("DusaAssistTrait", 3), ("FutureTrait", 6),
                                     ("ThanatosAssistTrait", 0)]),
            "Resources": {"SuperGiftPoints": 9}, "LastAssistTrait": "FuryAssistTrait",
            "Gift": {"NPC_Meg_01": {"Value": 7}},
        }, "CurrentRun": {"Hero": {"Traits": [{"Name": "FuryAssistTrait"}]}}}))

        launch_fixture([binary, base, "progress"], journey="hades.save_progress", provisional=True, env=dict(os.environ, HOME=str(base)), check=True)
        check_edited_save(saves / "Profile1.sav", roots({
            "GameState": {
                "TraitsTaken": {"PoseidonWeaponTrait": 7, "FutureTrait": 9, "AthenaWeaponTrait": True},
                "QuestStatus": {"UnknownProphecy": "Future", "MeetOlympians": "CashedOut"},
                "QuestsViewed": {"MeetOlympians": True},
                "Resources": {"MetaPoints": 12},
                "LifetimeResourcesGained": {"MetaPoints": 13},
            },
            "CurrentRun": current,
        }))
        check_edited_save(saves / "Profile4.sav", roots({
            "GameState": {
                "AssistUnlocks": Entries([
                    ("SkellyAssistTrait", False), ("DusaAssistTrait", 2), ("DusaAssistTrait", 3),
                    ("FutureTrait", 6), ("SisyphusAssistTrait", 3),
                ]),
                "Resources": {"SuperGiftPoints": 9}, "LastAssistTrait": "FuryAssistTrait",
                "Gift": {"NPC_Meg_01": {"Value": 7}},
            },
            "CurrentRun": {"Hero": {"Traits": [{"Name": "FuryAssistTrait"}]}},
        }))
