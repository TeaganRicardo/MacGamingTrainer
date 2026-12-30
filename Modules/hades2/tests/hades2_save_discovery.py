"""Discover Hades II semantic and physical save owners through the offline Swift worker."""
from contextlib import ExitStack
from pathlib import Path
from tempfile import TemporaryDirectory

from fixtures.hades2_journey_setup import stage
from fixtures.hades2_save import save_bytes
from headless_worker import WorkerSession


class Workspace:
    def __init__(self, session, source, target):
        self.session = session
        self.opened = self.send("open", source=source, target=target)

    def send(self, verb, **params):
        reply = self.session.send({"id": str(len(self.session.steps)), "command": "save_editor_" + verb, "params": params})
        assert reply["ok"], (verb, params, reply)
        return reply["result"]

    def edit(self, verb, **params):
        return self.send(verb, workspaceId=self.opened["workspaceId"],
                         baselineGeneration=self.opened["baselineGeneration"], **params)

    def query(self, **params):
        return self.edit("query", **params)

    def stage(self, entry, operation, value):
        return self.edit("stage", entryId=entry, operation=operation, value=value)

    def review(self):
        return self.edit("review")

    def cancel(self):
        return self.edit("cancel")


def document():
    unknown = {
        "MysteryCounter": 7.0,
        "Nested": {"OpaqueThing": "kept"},
        "DuplicateOwner": [
            ("SameKey", 1.0),
            ("SameKey", 2.0),
        ],
        "DuplicateContainers": [
            ("Twin", {"DeepNeedle": 1.0}),
            ("Twin", {"DeepNeedle": 2.0}),
        ],
    }
    unknown.update({
        "BulkItem{:03d}".format(index): float(index)
        for index in range(240)
    })
    state = {
        "Resources": {"MetaCurrency": 123.0},
        "Flags": {"HasPinnedAnyBoon": True},
        "TextLinesRecord": {},
        "TextLinesChoiceRecord": {},
        "GiftTextLinesOrderRecord": {},
        "QuestStatus": {"QuestHelpDora": "CashedOut"},
        "WeaponsUnlocked": {"WeaponStaffSwing": True},
        "WorldUpgrades": {},
        "WorldUpgradesAdded": {},
        "LastWeaponUpgradeName": {},
        "UnknownFutureField": dict(unknown),
    }
    root = {"GameState": state, "CurrentRun": {}}
    return root


def exercise(worker):
    with TemporaryDirectory(prefix="mgt-hades2-discovery-") as directory, ExitStack() as workers:
        base = Path(directory).resolve()
        module = Path(__file__).resolve().parents[1]
        stage(base, "editor", module)
        game = base / "native-game"
        manifest = base / "module.json"
        target = base / "saves/Profile2.sav"
        originals = {target: target.read_bytes()}

        def open_workspace(state):
            index = 20 + len(originals)
            path = base / "saves" / f"Profile{index}.sav"
            raw = save_bytes([state], progress=(12, 34, 5, 20, 7))
            path.write_bytes(raw)
            originals[path] = raw
            home = base / "homes" / str(index)
            home.mkdir(parents=True)
            session = workers.enter_context(WorkerSession([worker, manifest, "--game", "hades2"],
                                                           home=home, manifest=manifest))
            return Workspace(session, {"rootId": "main", "relativePath": path.name},
                             {"rootId": "main", "relativePath": target.name})

        text = game / "Contents/Resources/Content/Game/Text"
        (text / "en").mkdir(parents=True, exist_ok=True)
        (text / "zh-CN").mkdir(parents=True, exist_ok=True)
        (text / "en" / "Resources.en.sjson").write_text(
            'Texts = { { Id = "MetaCurrency", DisplayName = "Ashes", }, '
            '{ Id = "QuestHelpOdysseus", DisplayName = "The Wanderer\'s Task", }, '
            '{ Id = "WeaponDagger", DisplayName = "Sister Blades", }, }',
            encoding="utf-8",
        )
        (text / "zh-CN" / "Resources.zh-CN.sjson").write_text(
            'Texts = { { Id = "MetaCurrency", DisplayName = "灰烬", }, '
            '{ Id = "QuestHelpOdysseus", DisplayName = "流浪者的使命", }, '
            '{ Id = "WeaponDagger", DisplayName = "姊妹双刃", }, }',
            encoding="utf-8",
        )

        workspace = open_workspace(document())

        # Discovery is one cross-domain public seam. The player does not have to
        # know that MetaCurrency belongs to Resources before searching for it.
        english = workspace.query(domain="discover", search="Ashes", language="en")
        assert english["domain"] == "discover"
        resource = next(item for item in english["items"] if item["id"] == "resource:MetaCurrency")
        assert resource["state"] == "observed"
        assert resource["editable"] is True
        assert resource["reasonCode"] == "editable"

        # Both official languages remain searchable regardless of active UI language.
        chinese_alias = workspace.query(domain="discover", search="灰烬", language="en")
        assert any(item["id"] == "resource:MetaCurrency" for item in chinese_alias["items"])

        # A known semantic identity stays recognizable when its physical owner is
        # ambiguous or malformed. The failed identity becomes read-only without
        # hiding unrelated valid entries from the same semantic domain.
        ambiguous_state = document()
        ambiguous_state["GameState"]["Resources"] = [
            ("MetaCurrency", 123.0),
            ("MetaCurrency", 456.0),
            ("GiftPoints", 2.0),
        ]
        ambiguous_workspace = open_workspace(ambiguous_state)
        ambiguous_known = ambiguous_workspace.query(
            domain="discover", search="Ashes", language="en"
        )
        ambiguous_resources = [item for item in ambiguous_known["items"]
                               if item["path"] == ["GameState", "Resources", "MetaCurrency"]]
        assert len(ambiguous_resources) == 2
        assert len({item["id"] for item in ambiguous_resources}) == 2
        assert {item["value"] for item in ambiguous_resources} == {123, 456}
        assert all(not item["mutationKinds"] for item in ambiguous_resources)
        assert all(item["state"] == "ambiguous" and not item["editable"]
                   and item["reasonCode"] == "ambiguousOwner" and item["readOnlyReason"]
                   for item in ambiguous_resources)
        for language, status, cause in (("en", "read-only", "duplicate"), ("zh-CN", "只读", "重复")):
            found = ambiguous_workspace.query(domain="discover", search="灰烬", language=language)
            rows = [item for item in found["items"] if item["path"] == ["GameState", "Resources", "MetaCurrency"]]
            assert len(rows) == 2 and {row["value"] for row in rows} == {123, 456}
            for row in rows:
                reason = row["readOnlyReason"].lower()
                assert not row["editable"] and status in reason and cause in reason, reason
        safe_sibling = ambiguous_workspace.query(
            domain="discover", search="GiftPoints", language="en"
        )
        sibling = next(
            item for item in safe_sibling["items"]
            if item["id"] == "resource:GiftPoints"
        )
        assert sibling["domain"] == "resources"
        assert sibling["editable"] is True

        malformed_state = document()
        malformed_state["GameState"]["Resources"] = {
            "MetaCurrency": "corrupt",
            "GiftPoints": 2.0,
        }
        malformed_workspace = open_workspace(malformed_state)
        malformed_known = malformed_workspace.query(
            domain="discover", search="Ashes", language="en"
        )
        malformed_resource = next(
            item for item in malformed_known["items"]
            if item["path"] == ["GameState", "Resources", "MetaCurrency"]
        )
        assert malformed_resource["state"] == "observed"
        assert malformed_resource["editable"] is True
        assert malformed_resource["valueType"] == "string"
        assert malformed_resource["warning"]
        assert malformed_resource["value"] == "corrupt"
        assert malformed_resource["id"].startswith("advanced:")
        malformed_workspace.stage(malformed_resource["id"], "set", {"luaType": "number", "value": 10})
        fixed, = malformed_workspace.review()["changes"]
        assert fixed["id"] == malformed_resource["id"] and fixed["after"] == 10
        malformed_workspace.cancel()
        unsupported_only = malformed_workspace.query(
            domain="discover",
            search="Ashes",
            language="en",
            stateFilter="unsupported",
        )
        assert unsupported_only["items"] == []

        flag_state = document()
        flag_state["GameState"]["Flags"] = [
            ("HasPinnedAnyBoon", True),
            ("HasPinnedAnyBoon", False),
            ("HasShuffledMusicPlayer", True),
        ]
        flag_workspace = open_workspace(flag_state)
        bad_flag = next(
            item for item in flag_workspace.query(
                domain="discover", search="Has pinned a boon", language="en"
            )["items"]
            if item["id"] == "flag:HasPinnedAnyBoon"
        )
        assert bad_flag["state"] == "ambiguous"
        assert bad_flag["editable"] is False
        good_flag = next(
            item for item in flag_workspace.query(
                domain="discover",
                search="Has shuffled the music player",
                language="en",
            )["items"]
            if item["id"] == "flag:HasShuffledMusicPlayer"
        )
        assert good_flag["state"] == "observed"
        assert good_flag["editable"] is True

        relationship_state = document()
        relationship_state["GameState"]["NPCInteractions"] = {
            "NPC_Nemesis_01": "bad",
            "NPC_Hecate_01": 2.0,
        }
        relationship_workspace = open_workspace(relationship_state)
        bad_relationship = next(
            item for item in relationship_workspace.query(
                domain="discover", search="NPC_Nemesis_01", language="en"
            )["items"]
            if item["id"] == "interaction:NPC_Nemesis_01"
        )
        assert bad_relationship["state"] == "unsupported"
        assert bad_relationship["editable"] is False
        good_relationship = next(
            item for item in relationship_workspace.query(
                domain="discover", search="NPC_Hecate_01", language="en"
            )["items"]
            if item["id"] == "interaction:NPC_Hecate_01"
        )
        assert good_relationship["state"] == "observed"
        assert good_relationship["editable"] is True
        assert good_relationship["entityId"] == "person:Hecate"
        assert bad_relationship["entityId"] == "person:Nemesis"
        interaction_rows = {
            row["id"]: row for row in relationship_workspace.query(
                domain="relationships", language="en", limit=200,
            )["items"]
        }
        assert interaction_rows["interaction:NPC_Hecate_Story_01"]["entityId"] == (
            good_relationship["entityId"]
        )

        gift_state = document()
        gift_state["GameState"]["GiftRecord"] = {
            "Hecate": [
                ("GiftPoints", 1.0),
                ("GiftPoints", 2.0),
                ("MedeaPoints", 1.0),
            ],
        }
        gift_state["GameState"]["GiftResourceRecord"] = {"GiftPoints": 2.0}
        gift_workspace = open_workspace(gift_state)
        duplicate_gifts = [
            item for item in gift_workspace.query(
                domain="discover",
                search="Hecate / GiftPoints",
                language="en",
            )["items"]
            if item["id"] == "gift:Hecate:GiftPoints"
        ]
        assert len(duplicate_gifts) == 1
        assert duplicate_gifts[0]["state"] == "ambiguous"
        assert duplicate_gifts[0]["editable"] is False
        assert duplicate_gifts[0]["reasonCode"] == "ambiguousOwner"
        safe_gift = next(
            item for item in gift_workspace.query(
                domain="discover",
                search="Hecate / MedeaPoints",
                language="en",
            )["items"]
            if item["id"] == "gift:Hecate:MedeaPoints"
        )
        assert safe_gift["state"] == "observed"
        assert safe_gift["reasonCode"] == "editable" and safe_gift["editable"]
        assert safe_gift["entityId"] == good_relationship["entityId"]

        gift_person_state = document()
        gift_person_state["GameState"]["GiftRecord"] = [
            ("Hecate", {"GiftPoints": 1.0}),
            ("Hecate", {"MedeaPoints": 1.0}),
        ]
        gift_person_state["GameState"]["GiftResourceRecord"] = {"GiftPoints": 1.0}
        gift_person_workspace = open_workspace(gift_person_state)
        ambiguous_person_gift = next(
            item for item in gift_person_workspace.query(
                domain="discover",
                search="Hecate / GiftPoints",
                language="en",
            )["items"]
            if item["id"] == "gift:Hecate:GiftPoints"
        )
        assert ambiguous_person_gift["state"] == "ambiguous"
        assert ambiguous_person_gift["reasonCode"] == "ambiguousOwner"

        # Lua nil is a serialized value. A nil container is unknown, while
        # an absent card has no stored level despite its editor default of one.
        for cards, expected in ((None, "unknown"), ({"ChanneledCast": None}, "unknown"),
                                ({}, "absent"), (5.0, "unsupported"), ({"ChanneledCast": True}, "unsupported")):
            card_state = document()
            card_state["GameState"]["MetaUpgradeState"] = cards
            card_workspace = open_workspace(card_state)
            result = card_workspace.query(domain="discover", search="ChanneledCast", language="en")
            fields = [item for item in result["items"] if item["id"].startswith("card:ChanneledCast:")]
            assert len(fields) == 3 and all(item["state"] == expected for item in fields), fields
            if expected == "unsupported":
                assert all(not item["editable"] for item in fields)
            page = card_workspace.query(domain="discover", search="", language="en")
            assert all(item["state"] == "observed" for item in page["items"])
            assert any(item["id"] == "resource:MetaCurrency" for item in page["items"])

        missing_cards = workspace.query(domain="discover", search="ChanneledCast", language="en")
        missing_level = next(row for row in missing_cards["items"] if row["id"] == "card:ChanneledCast:Level")
        assert missing_level["state"] == "absent" and missing_level["editable"]

        arcana_state = document()
        arcana_state["GameState"]["MetaUpgradeState"] = [
            ("ChanneledCast", {"Unlocked": True, "Level": 1.0}),
            ("ChanneledCast", {"Unlocked": False, "Level": 2.0}),
            ("HealthRegen", {"Unlocked": True, "Level": 1.0}),
        ]
        arcana_workspace = open_workspace(arcana_state)
        bad_arcana = next(
            item for item in arcana_workspace.query(
                domain="discover", search="ChanneledCast", language="en"
            )["items"]
            if item["id"] == "card:ChanneledCast:Level"
        )
        assert bad_arcana["state"] == "ambiguous"
        assert bad_arcana["editable"] is False
        good_arcana = next(
            item for item in arcana_workspace.query(
                domain="discover", search="HealthRegen", language="en"
            )["items"]
            if item["id"] == "card:HealthRegen:Level"
        )
        assert good_arcana["state"] == "observed"
        assert good_arcana["editable"] is True

        arcana_scope = arcana_workspace.query(domain="arcana", search="", language="en")
        assert arcana_scope["items"]
        assert all(row["id"].startswith("card:") for row in arcana_scope["items"])
        quest_scope = arcana_workspace.query(domain="quests", search="", language="en")
        assert quest_scope["items"]
        assert all(row["id"].startswith(("quest:", "questClaim:", "objective:"))
                   for row in quest_scope["items"])
        assert not {row["id"] for row in quest_scope["items"]} & {
            row["id"] for row in arcana_scope["items"]
        }

        weapon_state = document()
        weapon_state["GameState"]["WeaponsUnlocked"] = [
            ("WeaponStaffSwing", True),
            ("WeaponDagger", True),
            ("WeaponDagger", False),
        ]
        weapon_workspace = open_workspace(weapon_state)
        bad_weapon = next(
            item for item in weapon_workspace.query(
                domain="discover", search="WeaponDagger", language="en"
            )["items"]
            if item["id"] == "weapon:WeaponDagger"
        )
        assert bad_weapon["state"] == "ambiguous"
        assert bad_weapon["editable"] is False
        good_weapon = next(
            item for item in weapon_workspace.query(
                domain="discover", search="WeaponTorch", language="en"
            )["items"]
            if item["id"] == "weapon:WeaponTorch"
        )
        assert good_weapon["state"] == "absent"
        assert good_weapon["editable"] is True
        weapon_workspace.stage("weapon:WeaponTorch", "set", True)
        assert any(
            change["id"] == "weapon:WeaponTorch"
            for change in weapon_workspace.review()["changes"]
        )
        weapon_workspace.cancel()

        # A single native weapon identity owns all aspects and the selection.
        # Its key cannot change when the player changes the UI language.
        owned_weapon_state = document()
        owned_weapon_state["GameState"]["WeaponsUnlocked"] = {
            "WeaponStaffSwing": True, "WeaponDagger": True,
        }
        owned_workspace = open_workspace(owned_weapon_state)
        by_locale = {}
        for locale in ("zh-CN", "en"):
            by_locale[locale] = {
                row["id"]: row
                for row in owned_workspace.query(
                    domain="weapons", language=locale, limit=200,
                )["items"]
            }
            for key in ("weapon:WeaponDagger", "aspect:DaggerBackstabAspect",
                        "aspectSelection:WeaponDagger"):
                assert by_locale[locale][key]["entityId"] == "weapon:WeaponDagger"
        assert by_locale["zh-CN"]["weapon:WeaponDagger"]["entityName"] != (
            by_locale["en"]["weapon:WeaponDagger"]["entityName"]
        )
        assert by_locale["en"]["weapon:WeaponDagger"]["entityName"] == "Sister Blades"

        # A source-owned identity can be discoverable even when no value is present.
        absent = workspace.query(
            domain="discover",
            search="HasUsedWeaponShopNavigation",
            language="en",
        )
        flag = next(item for item in absent["items"] if item["id"] == "flag:HasUsedWeaponShopNavigation")
        assert flag["state"] == "absent"
        assert flag["editable"] is True
        assert flag["reasonCode"] == "editableAbsent"

        claimed = workspace.query(
            domain="discover",
            search="QuestHelpDora",
            language="en",
        )
        claimed_quest = next(item for item in claimed["items"] if item["id"] == "quest:QuestHelpDora")
        assert claimed_quest["state"] == "observed"
        assert claimed_quest["editable"] is True
        assert claimed_quest["reasonCode"] == "editable"

        linked_quest_state = document()
        linked_quest_state["GameState"]["QuestStatus"] = {
            "QuestHelpOdysseus": "Unlocked",
        }
        linked_quest_state["GameState"]["QuestsCompleted"] = [
            ("QuestHelpOdysseus", True),
            ("QuestHelpOdysseus", False),
        ]
        linked_quest_workspace = open_workspace(linked_quest_state)
        linked_quest = next(
            item for item in linked_quest_workspace.query(
                domain="discover",
                search="QuestHelpOdysseus",
                language="en",
            )["items"]
            if item["id"] == "quest:QuestHelpOdysseus"
        )
        assert linked_quest["state"] == "ambiguous"
        assert linked_quest["editable"] is False
        assert linked_quest["reasonCode"] == "ambiguousOwner"

        starter = workspace.query(
            domain="discover",
            search="WeaponStaffSwing",
            language="en",
        )
        starter_weapon = next(item for item in starter["items"] if item["id"] == "weapon:WeaponStaffSwing")
        assert starter_weapon["editable"] is True
        assert starter_weapon["reasonCode"] == "editable"

        linked_weapon_state = document()
        linked_weapon_state["GameState"]["WeaponsUnlocked"] = {"WeaponDagger": True}
        linked_weapon_state["GameState"]["WorldUpgrades"] = [
            ("WeaponDagger", True),
            ("WeaponDagger", False),
        ]
        linked_weapon_state["GameState"]["WorldUpgradesAdded"] = {"WeaponDagger": True}
        linked_weapon_state["GameState"]["LastWeaponUpgradeName"] = {}
        linked_weapon_workspace = open_workspace(linked_weapon_state)
        linked_weapon = next(
            item for item in linked_weapon_workspace.query(
                domain="discover", search="WeaponDagger", language="en"
            )["items"]
            if item["id"] == "weapon:WeaponDagger"
        )
        assert linked_weapon["state"] == "ambiguous"
        assert linked_weapon["editable"] is False
        assert linked_weapon["reasonCode"] == "ambiguousOwner"

        # Compound semantic owners must report the semantic state, not merely the
        # presence of the row's display path. The default Staff aspect is owned by
        # its base weapon even when no separate BaseStaffAspect key exists.
        compound = workspace.query(
            domain="discover",
            search="BaseStaffAspect",
            language="en",
        )
        base_aspect = next(item for item in compound["items"] if item["id"] == "aspect:BaseStaffAspect")
        assert base_aspect["value"] == 1
        assert base_aspect["state"] == "observed"

        absent_only = workspace.query(
            domain="discover",
            search="HasUsedWeaponShopNavigation",
            language="en",
            stateFilter="absent",
        )
        assert absent_only["items"]
        assert all(item["state"] == "absent" for item in absent_only["items"])
        assert workspace.query(
            domain="discover",
            search="HasUsedWeaponShopNavigation",
            language="en",
            stateFilter="observed",
        )["total"] == 0

        concept = workspace.query(
            domain="discover",
            search="Weapon aspects",
            language="en",
        )
        assert any(item["id"] == "aspect:BaseStaffAspect" for item in concept["items"])

        ambiguous = workspace.query(
            domain="discover",
            search="SameKey",
            language="en",
        )
        duplicate = next(item for item in ambiguous["items"] if item["rawId"] == "SameKey")
        assert duplicate["state"] == "ambiguous"
        assert duplicate["editable"] is False
        assert duplicate["reasonCode"] == "ambiguousRaw"
        assert duplicate["pathAmbiguous"] is True

        # Ambiguity on a parent container must propagate to descendants reached by
        # raw discovery. Those descendants need distinct physical identities and
        # must never advertise an exact Advanced path that cannot be resolved.
        deep = workspace.query(
            domain="discover",
            search="DeepNeedle",
            language="en",
        )["items"]
        assert len(deep) == 2
        assert len({item["id"] for item in deep}) == 2
        assert all(item["state"] == "ambiguous" for item in deep)
        assert all(item["reasonCode"] == "ambiguousRaw" for item in deep)
        assert all(item["pathAmbiguous"] is True for item in deep)

        # Unknown data is searchable and writable by actual type and unique path;
        # lack of game meaning is a warning rather than a blanket write prohibition.
        unknown = workspace.query(domain="discover", search="MysteryCounter", language="en")
        mystery = next(item for item in unknown["items"] if item["rawId"] == "MysteryCounter")
        assert mystery["domain"] == "advanced"
        assert mystery["state"] == "unknown"
        assert mystery["editable"] is True
        assert mystery["reasonCode"] == "unknownRaw"
        assert mystery["path"] == ["GameState", "UnknownFutureField", "MysteryCounter"]

        # Global discovery still pages large unknown result sets at the Workspace
        # boundary instead of requiring the frontend to receive the raw tree.
        bulk = workspace.query(
            domain="discover",
            search="BulkItem",
            offset=100,
            limit=50,
            language="en",
        )
        assert bulk["total"] == 240
        assert len(bulk["items"]) == 50
        assert bulk["items"][0]["rawId"] == "BulkItem100"
        assert all(item["domain"] == "advanced" for item in bulk["items"])

        # Empty discovery is useful but does not dump every absent/unknown identity.
        default = workspace.query(domain="discover", search="", language="en")
        assert all(item["state"] == "observed" for item in default["items"])
        assert not any(item["rawId"] == "HasUsedWeaponShopNavigation" for item in default["items"])
        assert not any(item["rawId"] == "MysteryCounter" for item in default["items"])

        # Native catalogs can identify absent content without inventing write
        # authority. The same entry remains searchable by either official language.
        missing_quest = workspace.query(
            domain="discover",
            search="流浪者的使命",
            language="en",
        )
        quest = next(item for item in missing_quest["items"] if item["id"] == "quest:QuestHelpOdysseus")
        assert quest["state"] == "absent"
        assert quest["editable"] is True
        assert quest["reasonCode"] == "editableAbsent"

        coverage = {item["id"]: item for item in workspace.opened["coverage"]}
        assert set(coverage) == {
            "resources", "playerHistory", "narrative", "relationships",
            "progression", "equipment", "unknown",
        }
        assert coverage["resources"] == {
            "id": "resources",
            "discoverability": "supported",
            "understanding": "supported",
            "write": "supported",
            "reasonCode": "verifiedDescriptors",
        }
        assert coverage["playerHistory"]["discoverability"] == "partial"
        assert coverage["playerHistory"]["write"] == "partial"
        assert coverage["unknown"]["discoverability"] == "supported"
        assert coverage["unknown"]["understanding"] == "partial"
        assert coverage["unknown"]["write"] == "supported"
        assert all(path.read_bytes() == raw for path, raw in originals.items())
