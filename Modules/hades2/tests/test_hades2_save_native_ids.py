"""The pinned native Save identity generator must remain executable/reproducible."""

import hashlib
import json
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Backend"))

from games.hades2.save_id_catalog import (
    QUEST_IDS, RESOURCE_IDS, NPC_INTERACTION_IDS, OBJECTIVE_IDS,
    STORY_RESET_TEXT_IDS, SPECIAL_INTERACTION_FUNCTIONS, OBJECTIVE_LOCALIZATION_IDS,
)
from games.hades2.save_long_term import _SPECIAL_ACTIONS

MODULE = ROOT / "Modules/hades2"
GENERATOR = MODULE / "tools/generate_hades2_save_ids.py"
resources = subprocess.check_output([sys.executable, "-I", "-S", GENERATOR, "--swift-resources"])
assert resources == (MODULE / "worker/Hades2SaveResources.generated.swift").read_bytes()

assert "QuestHelpOdysseus" in QUEST_IDS
assert "DreamPoints" in RESOURCE_IDS
assert "NPC_Hecate_01" in NPC_INTERACTION_IDS
assert "NPC_Nemesis_01" in NPC_INTERACTION_IDS
assert "WeaponCast" in OBJECTIVE_IDS
assert "GiftPrompt" in OBJECTIVE_IDS
assert not ({"FutureUnit", "NPC_Giftable"} & NPC_INTERACTION_IDS)
assert "UnknownObjective" not in OBJECTIVE_IDS
assert "HecatePostTrueEnding01" in STORY_RESET_TEXT_IDS
assert "UnverifiedScene" not in STORY_RESET_TEXT_IDS
assert set(handler for handlers in SPECIAL_INTERACTION_FUNCTIONS.values() for handler in handlers) <= _SPECIAL_ACTIONS.keys()
assert SPECIAL_INTERACTION_FUNCTIONS["FrogFamiliar"] == ("FrogFamiliarSpecialInteractUnlockedInHub", "PetFamiliarFrog")
assert OBJECTIVE_LOCALIZATION_IDS["GiftPrompt"] == "Objective_GiveGift"

with tempfile.TemporaryDirectory(prefix="mgt-native-save-ids-") as temp:
    scripts = Path(temp)
    (scripts / "QuestData.lua").write_text(
        'QuestOrderData =\n{\n\t"QuestExample",\n}\n', encoding="utf-8"
    )
    (scripts / "ResourceData.lua").write_text(
        'ResourceData =\n{\n\tBaseResource =\n\t{\n\t},\n'
        '\tDreamPoints =\n\t{\n\t},\n\tMoney =\n\t{\n\t\tRunResource = true,\n\t},\n}\nResourceDisplayOrderData =\n{\n}\n',
        encoding="utf-8",
    )
    (scripts / "ObjectiveData.lua").write_text(
        'ObjectiveData =\n{\n\tGiftPrompt = { Description = "Objective_GiveGift" },\n}\n'
        'ObjectiveSetData =\n{\n\tFCastTutorial =\n\t{\n\t\tObjectives =\n'
        '\t\t{\n\t\t\t{\n\t\t\t\t"WeaponCast",\n\t\t\t}\n\t\t},\n\t},\n}\n',
        encoding="utf-8",
    )
    (scripts / "StoryResetData.lua").write_text(
        'StoryResetData =\n{\n  TextLines =\n  {\n    "HecatePostTrueEnding01",\n    -- "CommentedOutLine",\n    --[=[\n    "BlockCommentedLine",\n    ]=]\n    "HecatePostEpilogue01", -- active native line\n    "HecatePostTrueEnding01",\n  },\n  Unrelated =\n  {\n    "NotAResetTarget",\n  },\n}\n',
        encoding="utf-8",
    )
    (scripts / "NPCData_Hecate.lua").write_text(
        'UnitSetData.NPC_Hecate =\n{\n\tNPC_Hecate_01 =\n\t{\n'
        '\t\tInheritFrom = { "NPC_Giftable" },\n\t},\n'
        '\tNPC_Giftable =\n\t{\n\t\tSpecialInteractFunctionName = "SpecialInteractSalute",\n\t},\n'
        '\tNPC_Child_01 =\n\t{\n\t\tInheritFrom = { "NPC_Giftable" },\n'
        '\t\tSpecialInteractFunctionName = "HugZagreus",\n\t},\n'
        '\t-- NPC_Commented_01 = { SpecialInteractFunctionName = "FakeHandler" },\n}\n',
        encoding="utf-8",
    )
    native_sources = {path: path.read_bytes() for path in scripts.glob("*.lua")}
    expected = {
        "questIDs": ["QuestExample"],
        "resourceIDs": ["DreamPoints"],
        "npcInteractionIDs": ["NPC_Child_01", "NPC_Hecate_01"],
        "objectiveIDs": ["GiftPrompt", "WeaponCast"],
        "storyResetTextIDs": ["HecatePostEpilogue01", "HecatePostTrueEnding01"],
    }
    # The shipped native scripts have CRLF line endings. Every family must
    # regenerate identically from LF, CRLF and CR inputs, with raw-byte hashes.
    for newline in (b"\n", b"\r\n", b"\r"):
        for path, original in native_sources.items():
            path.write_bytes(original.replace(b"\n", newline))
        generated = subprocess.check_output([sys.executable, GENERATOR, scripts], text=True)
        catalog = json.loads(generated)
        for name, ids in expected.items():
            assert catalog[name] == ids, (name, newline)
        assert catalog["specialInteractionFunctions"] == {
            "NPC_Giftable": ["SpecialInteractSalute"],
            "NPC_Hecate_01": ["SpecialInteractSalute"],
            "NPC_Child_01": ["HugZagreus"],
        }
        assert catalog["objectiveLocalizationIDs"] == {"GiftPrompt": "Objective_GiveGift"}
        for name in ("QuestData.lua", "ResourceData.lua", "ObjectiveData.lua"):
            raw_sha = hashlib.sha256((scripts / name).read_bytes()).hexdigest()
            assert catalog["sourceSHA256"][name] == raw_sha, (name, newline)
        # The trusted StoryReset digest has one owner: the supported-build snapshot.
        reset_sha = hashlib.sha256((scripts / "StoryResetData.lua").read_bytes()).hexdigest()
        assert reset_sha not in generated, newline

print("hades2_save_native_ids_ok")
