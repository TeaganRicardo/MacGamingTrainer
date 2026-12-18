"""Stage and apply native Hades I prophecy rewards through the offline worker editor."""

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
    with tempfile.TemporaryDirectory(prefix="mgt-hades-save-reward-") as temporary:
        base = Path(temporary)
        manifest = json.loads((MODULE / "module.json").read_bytes())
        manifest["saveManagement"]["roots"][0]["path"] = str(base / "saves")
        (base / "module.json").write_text(json.dumps(manifest))
        saves = base / "saves"
        saves.mkdir()
        (base / "data").mkdir()
        for name in ("catalog.json", "resource_catalog.json", "world_catalog.json", "save_catalog.json"):
            shutil.copyfile(MODULE / "data" / name, base / "data" / name)
        quests = {
            "SwordHammerUpgrades": "Complete", "BowHammerUpgrades": "Complete", "WeaponAspects": "Complete",
            "SynergyUpgrades": "Unlocked", "FirstClear": "Complete",
        }
        game = {"QuestStatus": quests, "Resources": {"Gems": 11}, "LifetimeResourcesGained": {"Gems": 19}}
        (saves / "Profile1.sav").write_bytes(build_save(state={"GameState": game, "CurrentRun": {"Untouched": 3}}))
        (saves / "Profile2.sav").write_bytes(build_save(13))
        (saves / "Profile3.sav").write_bytes(build_save(state={"GameState": {
            "QuestStatus": quests, "Resources": {"Gems": 9_007_199_254_740_991 - 200},
        }}))
        (saves / "Profile4.sav").write_bytes(build_save(state={"GameState": {
            "QuestStatus": Entries([("SwordHammerUpgrades", "Complete"), ("SwordHammerUpgrades", "Complete")]),
        }}))
        (saves / "Profile5.sav").write_bytes(build_save(state={"GameState": {
            "QuestStatus": quests, "Resources": Entries([("Gems", 1), ("Gems", 2)]),
        }}))
        launch_fixture([binary, base, "reward"], journey="hades.save_reward", provisional=True, env=dict(os.environ, HOME=str(base)), check=True)
        claimed = {
            **quests, "SwordHammerUpgrades": "CashedOut", "BowHammerUpgrades": "CashedOut", "WeaponAspects": "CashedOut",
        }
        check_edited_save(saves / "Profile2.sav", roots({
            "GameState": {
                "QuestStatus": claimed,
                "Resources": {"Gems": 411, "SuperGems": 6},
                "LifetimeResourcesGained": {"Gems": 419, "SuperGems": 6},
            },
            "CurrentRun": {"Untouched": 3},
        }))
