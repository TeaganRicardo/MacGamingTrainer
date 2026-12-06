"""Synthetic Hades II Save document and adapter used by shared and native journeys."""

import os
from pathlib import Path
import struct

from core.adapter import GameAdapter
from games.hades2.adapter import Hades2Adapter
from games.hades2.command_contract import Hades2CommandContract
from games.hades2.save_document import Hades2SaveDocument, Hades2SaveHeader, LuaTable


def table(values):
    return LuaTable(0, len(values), list(values.items()))


def document(amount, marker):
    state = table({
        "Resources": table({"MetaCurrency": float(amount), "GiftPoints": 2.0}),
        "GameplayTime": 100.0, "TotalTime": 200.0, "TotalRequiredEnemyKills": 3.0,
        "NPCInteractions": table({"NPC_Hecate_01": 1.0}),
        "SpecialInteractRecord": table({}), "GiftRecord": table({}),
        "GiftResourceRecord": table({}), "QuestStatus": table({"QuestHelpDora": "Unlocked"}),
        "ObjectivesCompleted": table({}), "CompletedObjectiveSets": table({}),
        "MetaUpgradeState": table({
            "ChanneledCast": table({"Unlocked": True, "Equipped": True, "Level": 2.0}),
        }),
        "WeaponsUnlocked": table({}), "WorldUpgrades": table({}),
        "WorldUpgradesAdded": table({}), "LastWeaponUpgradeName": table({}),
        "FamiliarsUnlocked": table({"HoundFamiliar": True}),
        "EquippedFamiliar": "HoundFamiliar",
        "UnknownFutureField": table({"Marker": marker}),
        "AdvancedFixture": table({
            "Number": 4.5, "Boolean": True, "Text": "initial", "Empty": "initial", "Removed": 99.0,
            "NumericZero": 0.0, "NumericOne": 1.0, "LargeScalar": float(2**100),
            "Binary": "\udcff\x00", "Nil": None,
            "Members": LuaTable(0, 4, [(True, "boolean key"), (1.0, "numeric key"), ("1", "string key"), ("\udcff", "binary key")]),
            "Precision": table({
                "Large": float(2**100), "Huge": float(2**1023), "Zero": -0.0,
                "Sibling": "original", float(2**100): "large numeric key",
                "FloatBits": table({
                    "QuietNaN": struct.unpack("<d", bytes.fromhex("010000000000f8ff"))[0],
                    "SignalingNaN": struct.unpack("<d", bytes.fromhex("020000000000f07f"))[0],
                    "PositiveInfinity": float("inf"), "NegativeInfinity": -float("inf"),
                }),
            }),
        }),
    })
    if os.environ.get("MGT_SAVE_JOURNEY_RECORDS") == "1":
        state["RunHistory"] = table({1.0: table({
            "RunResult": 2.0, "EndingRoomName": "F_Boss01", "ActiveBounty": "Initial bounty",
            "GameplayTime": 12.5, "ShrinePointsCache": 4.0, "TraitCache": table({}),
        })})
        state["FishingSuccesses"] = 9.0
        state["QuestStatus"] = table({"QuestHelpDora": "Unlocked", "QuestUnlockMoros": "Complete"})
        state["QuestsViewed"] = table({"QuestHelpDora": False})
        state["QuestsCompleted"] = table({"QuestHelpDora": False})
        state["TextLinesRecord"] = table({"UnverifiedScene": False, "HecatePostTrueEnding01": True})
        state["TextLinesChoiceRecord"] = table({"UnverifiedScene": " Choice A ", "HecatePostTrueEnding01": "Earlier choice"})
        state["SpeechRecord"] = table({"/VO/Unknown_0001": 3.0, "/VO/Legacy_0001": True})
        state["GiftRecord"] = table({"Hecate": table({1.0: "GiftPoints", "GiftPoints": 7.0}),
                                     "Odysseus": table({"GiftPoints": 3.0})})
        state["GiftResourceRecord"] = table({"GiftPoints": 11.0})
        state["GiftTextLinesOrderRecord"] = table({"Hecate": table({1.0: "OriginalGiftLine"})})
        state["LifetimeResourcesGained"] = table({"GiftPoints": 100.0})
        state["NPCInteractions"]["FutureNPC"] = " exact observed value "
    header = Hades2SaveHeader(
        game_version=0x12, save_flags=0, timestamp=100, location="Crossroads",
        completed_runs=1, accumulated_meta_points=0, active_shrine_points=0,
        meta_upgrade_level=0, cosmetics_points=0, easy_mode=0, hard_mode=0,
        notable_lua_data=("GameState", "CurrentRun"),
        map_name="Hub_Main", next_map_name="F_Opening01",
    )
    current = table({"RunResult": 2.0, "GameplayTime": 999.0})
    if os.environ.get("MGT_SAVE_JOURNEY_RECORDS") == "1":
        current["ResourcesGained"] = table({"GiftPoints": 4.0})
        current["GiftRecord"] = table({"Hecate": table({"GiftPoints": 1.0})})
        current["GiftResourceRecord"] = table({"GiftPoints": 1.0})
        current["TextLinesRecord"] = table({"HecatePostTrueEnding01": True})
    values = [table({"GameState": state, "CurrentRun": current})]
    if os.environ.get("MGT_SAVE_CONTAINER_FIXTURE") == "1":
        header.timestamp = 18446744073709551615
        values.extend([12.5, table({"Child": "original"}), None,
            LuaTable(0, 2, [(float("inf"), table({"Nested": "original"})), ("UniqueSibling", "original")])])
    return Hades2SaveDocument(header, values).to_bytes()


class SaveOnlyAdapter(Hades2Adapter):
    def __init__(self, context, game_path=None):
        # Deliberately skip Hades runtime/debugger initialization. Inherited
        # Save methods still use the real command/workspace/service owners.
        GameAdapter.__init__(self, context)
        self._explicit_game_path = Path(game_path) if game_path is not None else None
        self._game_path = self._explicit_game_path
        self.command_contract = Hades2CommandContract(self)
        self.save_workspaces = self._create_save_workspaces()

    def dispatch(self, command, params, request_id):
        if not command.startswith("save_editor_"):
            raise AssertionError("native Save fixture attempted a non-Save command")
        return self.command_contract.dispatch(command, params, request_id)

    def metadata(self):
        return GameAdapter.metadata(self)

    def state_for_error(self):
        # This fixture has no target runtime state to project on a Save error.
        return None

    def reply_replayed(self):
        pass

    def close(self):
        self.save_workspaces.clear()
