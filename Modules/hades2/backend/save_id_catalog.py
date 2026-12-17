"""Load the passive Save catalogs for the retained Python comparison."""

import json
from pathlib import Path

_DATA = Path(__file__).resolve().parents[1] / "data"
_catalog = json.loads((_DATA / "save_native_ids.json").read_text(encoding="utf-8"))
EDITOR_METADATA = json.loads((_DATA / "save_editor_metadata.json").read_text(encoding="utf-8"))

QUEST_IDS = frozenset(_catalog["questIDs"])
RESOURCE_IDS = frozenset(_catalog["resourceIDs"])
NPC_INTERACTION_IDS = frozenset(_catalog["npcInteractionIDs"])
OBJECTIVE_IDS = frozenset(_catalog["objectiveIDs"])
STORY_RESET_TEXT_IDS = frozenset(_catalog["storyResetTextIDs"])
SPECIAL_INTERACTION_FUNCTIONS = {key: tuple(value) for key, value in _catalog["specialInteractionFunctions"].items()}
OBJECTIVE_LOCALIZATION_IDS = _catalog["objectiveLocalizationIDs"]
