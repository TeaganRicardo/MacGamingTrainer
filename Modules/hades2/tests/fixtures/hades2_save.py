"""Authored Hades II SGB1 journey data, independent of the worker and its codec."""
import struct

from hades2_raw_corpus import literal_lz4, with_checksum


def _sized(data):
    return struct.pack("<I", len(data)) + data


def _lua(value):
    if value is None:
        return b"-"
    if isinstance(value, bool):
        return b"1" if value else b"0"
    if isinstance(value, (int, float)):
        return b"N" + struct.pack("<d", value)
    if isinstance(value, str):
        return b"S" + _sized(value.encode("utf-8", errors="surrogateescape"))
    # An ordered list of pairs represents a table with mixed Lua key types.
    pairs = value.items() if isinstance(value, dict) else value
    return b"T" + struct.pack("<ii", 0, len(pairs)) + b"".join(
        _lua(key) + _lua(item) for key, item in pairs
    )


def lua_roots(values):
    return bytes([len(values)]) + b"".join(_lua(v) for v in values)


def save_bytes(values, *, version=18, timestamp=100, flags=0, progress=(1, 0, 0, 0, 0), notable=("GameState", "CurrentRun")):
    block = literal_lz4(lua_roots(values))
    body = (
        struct.pack("<HHQ", version, flags, timestamp) + _sized(b"Crossroads")
        + struct.pack("<IIII", *progress[:4]) + (struct.pack("<I", progress[4]) if version == 18 else b"")
        + struct.pack("<BBI", 0, 0, len(notable))
        + b"".join(_sized(name.encode()) for name in notable) + _sized(b"Hub_Main") + _sized(b"F_Opening01")
    )
    return with_checksum(body + _sized(block))


def journey_roots(amount, marker, *, records=False, container=False):
    state = {
        "Resources": {"MetaCurrency": float(amount), "GiftPoints": 2.0},
        "GameplayTime": 100.0, "TotalTime": 200.0, "TotalRequiredEnemyKills": 3.0,
        "NPCInteractions": {"NPC_Hecate_01": 1.0},
        "SpecialInteractRecord": {}, "GiftRecord": {},
        "GiftResourceRecord": {}, "QuestStatus": {"QuestHelpDora": "Unlocked"},
        "ObjectivesCompleted": {}, "CompletedObjectiveSets": {},
        "MetaUpgradeState": {
            "ChanneledCast": {"Unlocked": True, "Equipped": True, "Level": 2.0},
        },
        "WeaponsUnlocked": {}, "WorldUpgrades": {},
        "WorldUpgradesAdded": {}, "LastWeaponUpgradeName": {},
        "FamiliarsUnlocked": {"HoundFamiliar": True},
        "EquippedFamiliar": "HoundFamiliar",
        "UnknownFutureField": {"Marker": marker},
        "AdvancedFixture": {
            "Number": 4.5, "Boolean": True, "Text": "initial", "Empty": "initial", "Removed": 99.0,
            "NumericZero": 0.0, "NumericOne": 1.0, "LargeScalar": float(2**100),
            "Binary": "\udcff\x00", "Nil": None,
            "Members": [(True, "boolean key"), (1.0, "numeric key"), ("1", "string key"), ("\udcff", "binary key")],
            "Precision": {
                "Large": float(2**100), "Huge": float(2**1023), "Zero": -0.0,
                "Sibling": "original", float(2**100): "large numeric key",
                "FloatBits": {
                    "QuietNaN": struct.unpack("<d", bytes.fromhex("010000000000f8ff"))[0],
                    "SignalingNaN": struct.unpack("<d", bytes.fromhex("020000000000f07f"))[0],
                    "PositiveInfinity": float("inf"), "NegativeInfinity": -float("inf"),
                },
            },
        },
    }
    if records:
        state["RunHistory"] = {1.0: {
            "RunResult": 2.0, "EndingRoomName": "F_Boss01", "ActiveBounty": "Initial bounty",
            "GameplayTime": 12.5, "ShrinePointsCache": 4.0, "TraitCache": {},
        }}
        state["FishingSuccesses"] = 9.0
        state["QuestStatus"] = {"QuestHelpDora": "Unlocked", "QuestUnlockMoros": "Complete"}
        state["QuestsViewed"] = {"QuestHelpDora": False}
        state["QuestsCompleted"] = {"QuestHelpDora": False}
        state["TextLinesRecord"] = {"UnverifiedScene": False, "HecatePostTrueEnding01": True}
        state["TextLinesChoiceRecord"] = {"UnverifiedScene": " Choice A ", "HecatePostTrueEnding01": "Earlier choice"}
        state["SpeechRecord"] = {"/VO/Unknown_0001": 3.0, "/VO/Legacy_0001": True}
        state["GiftRecord"] = {"Hecate": {1.0: "GiftPoints", "GiftPoints": 7.0},
                                     "Odysseus": {"GiftPoints": 3.0}}
        state["GiftResourceRecord"] = {"GiftPoints": 11.0}
        state["GiftTextLinesOrderRecord"] = {"Hecate": {1.0: "OriginalGiftLine"}}
        state["LifetimeResourcesGained"] = {"GiftPoints": 100.0}
        state["NPCInteractions"]["FutureNPC"] = " exact observed value "
    current = {"RunResult": 2.0, "GameplayTime": 999.0}
    if records:
        current["ResourcesGained"] = {"GiftPoints": 4.0}
        current["GiftRecord"] = {"Hecate": {"GiftPoints": 1.0}}
        current["GiftResourceRecord"] = {"GiftPoints": 1.0}
        current["TextLinesRecord"] = {"HecatePostTrueEnding01": True}
    values = [{"GameState": state, "CurrentRun": current}]
    if container:
        values.extend([12.5, {"Child": "original"}, None,
            [(float("inf"), {"Nested": "original"}), ("UniqueSibling", "original")]])
    return values


def document(amount, marker, *, records=False, container=False):
    return save_bytes(journey_roots(amount, marker, records=records, container=container),
                      timestamp=2**64 - 1 if container else 100)
