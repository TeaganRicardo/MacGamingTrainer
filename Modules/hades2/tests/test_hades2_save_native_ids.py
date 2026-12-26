"""The pinned native Save identity generator must remain executable/reproducible."""

from hades2_test_resources import localization_file
import hashlib
import json
import subprocess
import sys
import tempfile
from pathlib import Path

MODULE = Path(__file__).resolve().parents[1]
GENERATOR = MODULE / "tools/generate_hades2_save_ids.py"
for family in ("Resources", "History", "Arcana", "Equipment", "Relationships", "Narrative"):
    generated = subprocess.check_output([sys.executable, "-I", "-S", GENERATOR, f"--swift-{family.lower()}"])
    assert generated == (MODULE / f"worker/Hades2Save{family}.generated.swift").read_bytes(), family
localized = json.loads(subprocess.check_output([sys.executable, "-I", "-S", GENERATOR, "--worker-localizations"]))
for language, entries in localized.items():
    table = json.loads((localization_file(language, MODULE)).read_text())["entries"]
    assert {key: value for key, value in table.items() if key.startswith("hades2.worker.generated.")} == entries

catalog = json.loads((MODULE / "data/save_native_ids.json").read_bytes())
assert "QuestHelpOdysseus" in catalog["questIDs"]
assert "DreamPoints" in catalog["resourceIDs"]
assert {"NPC_Hecate_01", "NPC_Nemesis_01"} <= set(catalog["npcInteractionIDs"])
assert {"WeaponCast", "GiftPrompt"} <= set(catalog["objectiveIDs"])
assert not ({"FutureUnit", "NPC_Giftable"} & set(catalog["npcInteractionIDs"]))
assert "UnknownObjective" not in catalog["objectiveIDs"]
assert "HecatePostTrueEnding01" in catalog["storyResetTextIDs"]
assert "UnverifiedScene" not in catalog["storyResetTextIDs"]
actions = json.loads((MODULE / "data/save_editor_metadata.json").read_bytes())["relationships"]["actionLabels"]
assert {handler for handlers in catalog["specialInteractionFunctions"].values() for handler in handlers} <= actions.keys()
assert catalog["specialInteractionFunctions"]["FrogFamiliar"] == [
    "FrogFamiliarSpecialInteractUnlockedInHub", "PetFamiliarFrog",
]
assert catalog["objectiveLocalizationIDs"]["GiftPrompt"] == "Objective_GiveGift"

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
        generated = subprocess.check_output([sys.executable, "-I", "-S", GENERATOR, scripts], text=True)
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
