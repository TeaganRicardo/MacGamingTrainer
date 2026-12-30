"""Observed quest lifecycle, read-only source detail and owner-scoped Apply on the Swift Save worker."""
from hashlib import sha256
import json
from pathlib import Path
from tempfile import TemporaryDirectory

from fixtures.hades2_journey_reader import read_save
from fixtures.hades2_journey_setup import stage
from fixtures.hades2_save import save_bytes
from headless_worker import WorkerSession


def exercise(worker):
    with TemporaryDirectory(prefix="mgt-hades2-quest-workflow-") as directory:
        base = Path(directory).resolve()
        stage(base, "record", Path(__file__).resolve().parents[1])
        game = base / "native-game/Contents/Resources/Content"
        scripts = game / "Scripts"
        for language, name in (("en", "Doom's Herald"), ("zh-CN", "毁灭使者")):
            texts = game / "Game/Text" / language
            texts.mkdir(parents=True, exist_ok=True)
            (texts / ("HelpText." + language + ".sjson")).write_text(
                '{ Texts = [{ Id = "QuestUnlockMoros" DisplayName = "' + name + '" }'
                '{ Id = "NPC_Moros_01" DisplayName = "' + ('Moros' if language == 'en' else '摩罗斯') + '" }'
                '{ Id = "Moros" DisplayName = "' + ('Moros' if language == 'en' else '摩罗斯') + '" }'
                '{ Id = "Moros_0001" DisplayName = "' + ('We meet again' if language == 'en' else '我们又见面了') + '" }] }', encoding="utf-8")
        reset = b'StoryResetData = { TextLines = {} }'
        (scripts / "StoryResetData.lua").write_bytes(reset)
        (scripts / "QuestData.lua").write_text('''QuestData = {}
OverwriteTableKeys( QuestData, {
 DefaultQuestItem = { DebugOnly = true },
 QuestUnlockMoros = {
  InheritFrom = { "DefaultQuestItem" },
  UnlockGameStateRequirements = {{ PathTrue = { "GameState", "Flags", "QuestLogUnlocked" } }},
  CompleteGameStateRequirements = {{ OrRequirements = {
   { PathTrue = { "GameState", "TextLinesRecord", "MorosFirstMeeting" } },
   { NamedRequirements = { "DynamicNativeRequirement" } }
  } }},
  SetupEvents = {{ FunctionName = "OverwriteSelf", Args = {
   CompleteGameStateRequirements = {{ NamedRequirements = { "LaterStage" } }}
  } }},
  Nested = { QuestUnlockMoros = { CompleteGameStateRequirements = {} } },
 },
 QuestHelpDora = { CompleteGameStateRequirements = {} },
 QuestGiftNectar = { CompleteGameStateRequirements = {} },
 QuestCatchFish = { CompleteGameStateRequirements = {} },
})''', encoding="utf-8")
        (scripts / "NPCData_Moros.lua").write_text('''UnitSetData = {
 NPC_Moros_01 = {
  InteractTextLineSets = {
   MorosFirstMeeting = {
    { Cue = "/VO/Moros_0001", Text = "We meet again" },
   },
  },
 },
}''', encoding="utf-8")
        state = {
            "Resources": {}, "Flags": {"QuestLogUnlocked": True},
            "QuestStatus": {"QuestUnlockMoros": "Unlocked", "QuestHelpDora": "CashedOut", "QuestGiftNectar": "Complete"},
            "QuestsCompleted": {"QuestGiftNectar": True},
            "QuestsViewed": {"QuestUnlockMoros": True},
            "QuestsUpdated": {"QuestUnlockMoros": False},
            "PlayedQuestInterstitials": {"QuestUnlockMoros": True},
            "TextLinesRecord": {"MorosFirstMeeting": True},
            "SpeechRecord": {"/VO/Moros_0001": 3},
            "NPCInteractions": {"NPC_Moros_01": 4},
            "GiftRecord": {"Moros": {"GiftPoints": 2}},
            "GiftResourceRecord": {"GiftPoints": 2},
            "GiftTextLinesOrderRecord": {}, "TextLinesChoiceRecord": {},
        }
        manifest = base / "module.json"
        resources = json.loads(manifest.read_bytes())["appResources"]
        declaration = base / next(r["destination"] for r in resources if r["source"] == "@supportedBuild/installed_source_hashes.json")
        hashes = json.loads(declaration.read_bytes())
        hashes["owners"]["storyReset"]["files"]["StoryResetData.lua"] = sha256(reset).hexdigest()
        declaration.write_text(json.dumps(hashes))
        src, dst = (base / "saves" / name for name in ("Profile1.sav", "Profile2.sav"))
        untouched = dst.read_bytes()
        def authored():
            return save_bytes([{"GameState": state, "CurrentRun": {}}])
        original = authored()
        src.write_bytes(original)
        with WorkerSession([worker, manifest, "--game", "hades2"], home=base / "home", manifest=manifest) as session:
            def send(verb, **params):
                reply = session.send({"id": str(len(session.steps)), "command": "save_editor_" + verb, "params": own | params})
                assert reply["ok"], (verb, reply)
                return reply["result"]
            def reopen():
                nonlocal own
                if own:
                    send("close")
                own = {}
                opened = send("open", source={"rootId": "main", "relativePath": src.name},
                              target={"rootId": "main", "relativePath": dst.name})
                own = {k: opened[k] for k in ("workspaceId", "baselineGeneration")}
            def detail_for(identifier, language):
                return send("detail", entryId=identifier, language=language)
            def query(**params):
                return send("query", **params)
            own = {}
            reopen()
            result = query(domain="entities", scope="story", search="毁灭使者", language="zh-CN")
            groups = {g["id"]: g for g in result["entities"]}
            assert "quest:QuestUnlockMoros" in groups, "quest lifecycle and context are not grouped as one subject"
            fields = {r["id"]: r for r in groups["quest:QuestUnlockMoros"]["items"]}
            assert fields["quest:QuestUnlockMoros"]["value"] == "Unlocked"
            assert fields["questObservation:QuestsViewed:QuestUnlockMoros"]["value"] is True
            assert fields["questObservation:QuestsUpdated:QuestUnlockMoros"]["value"] is False
            assert fields["questObservation:PlayedQuestInterstitials:QuestUnlockMoros"]["value"] is True
            assert not any(row["domain"] == "investigate" for row in fields.values())
            context_id = "investigate:quest:QuestUnlockMoros"
            detail = detail_for(context_id, language="en")
            assert detail["scene"] == "quest:QuestUnlockMoros" and not detail["canStage"]
            assert detail["futureEligibility"] == "unknown" and detail["sourceResolution"] == "resolved"
            assert len(detail["definitions"]) == 2  # direct owner plus explicitly named base
            conditions = repr(detail["definitions"])
            assert "UnlockGameStateRequirements" in conditions and "CompleteGameStateRequirements" in conditions
            assert "DynamicNativeRequirement" in conditions and "dynamic" in conditions
            assert "LaterStage" in conditions and "chosen by the game" in conditions
            localized = detail_for(context_id, language="zh-CN")
            assert not localized["canStage"] and "由游戏选择" in repr(localized["definitions"])
            assert "recorded" in conditions and "QuestLogUnlocked" in conditions
            assert detail["sourceProvenance"]["buildVerification"] == "unverified"
            person = next(g for g in query(domain="entities", scope="story", search="摩罗斯", language="zh-CN")["entities"]
                          if g["id"] == "person:Moros")
            person_fields = {row["id"]: row for row in person["items"]}
            assert person["name"] == "摩罗斯"
            assert person_fields["interaction:NPC_Moros_01"]["value"] == 4
            assert person_fields["gift:Moros:GiftPoints"]["value"] == 2
            spoken = next(row for row in person["items"] if row["domain"] == "speechHistory")
            assert spoken["value"] == 3 and "我们又见面了" in spoken["name"] and spoken["editable"]
            assert person_fields["dialogue:MorosFirstMeeting"]["content"] == ["我们又见面了"]
            # Each observed lifecycle remains distinguishable, including absent source
            # identities on deliberate search, without inventing a writable unlock.
            for name, expected in (("QuestHelpDora", "CashedOut"), ("QuestGiftNectar", "Complete"), ("QuestCatchFish", "absent")):
                page = query(domain="entities", scope="story", search=name, language="en")
                group = next(g for g in page["entities"] if g["id"] == "quest:" + name)
                row = next((r for r in group["items"] if r["id"] == "quest:" + name), None)
                assert (row["value"] if row and row["value"] is not None else "absent") == expected
            # Existing quest action still owns its completion companion, rather than
            # treating presentation/voice history as independent edit controls.
            send("stage", entryId="quest:QuestUnlockMoros", operation="setEnum", value="Complete")
            changes = send("review")
            assert changes["count"] >= 1
            assert src.read_bytes() == original and dst.read_bytes() == untouched, "staging changed a file"
            linked = next(effect for effect in changes["changes"] if effect["id"] == "linked:quest:QuestUnlockMoros")
            assert linked["before"] is None and linked["after"] is True
            applied = send("apply")
            assert applied["verified"] and src.read_bytes() == original
            backup = base / "data/saves/snapshots" / applied["previousSnapshotId"] / "files/main" / dst.name
            assert backup.read_bytes() == untouched
            written = dst.read_bytes()
            installed = read_save(dst).roots[0]["GameState"]
            assert installed["QuestStatus"]["QuestUnlockMoros"] == "Complete"
            assert installed["QuestsCompleted"]["QuestUnlockMoros"] is True
            assert installed["PlayedQuestInterstitials"]["QuestUnlockMoros"] is True
            # Duplicate presentation owners stay explicitly ambiguous and read-only.
            state["QuestsViewed"] = [("QuestUnlockMoros", True), ("QuestUnlockMoros", False)]
            src.write_bytes(authored())
            reopen()
            page = query(domain="entities", scope="story", search="QuestUnlockMoros", language="en")
            observation = next(r for g in page["entities"] for r in g["items"]
                               if r["id"] == "questObservation:QuestsViewed:QuestUnlockMoros")
            assert observation["value"] is None and observation["reasonCode"] == "ambiguousOwner"
            assert not observation["editable"] and detail_for(context_id, "en")["canStage"] is False
            state["SpeechRecord"] = [("/VO/Moros_0001", 3), ("/VO/Moros_0001", 4)]
            src.write_bytes(authored())
            reopen()
            page = query(domain="entities", scope="story", search="Moros", language="en")
            spoken = next(row for group in page["entities"] for row in group["items"] if row["domain"] == "speechHistory")
            assert spoken["value"] is None and spoken["reasonCode"] == "ambiguousOwner"
            # Detail binds to freshly captured bytes. Duplicate direct source owners
            # are unresolved; a nested look-alike never grants a quest definition.
            quest_source = scripts / "QuestData.lua"
            quest_source.write_text(quest_source.read_text() + '\nOverwriteTableKeys(QuestData, {\n QuestUnlockMoros = { CompleteGameStateRequirements = {} },\n})\n')
            unresolved = detail_for(context_id, "en")
            assert unresolved["sourceResolution"] == "unresolved" and unresolved["blockReasonCode"] == "questSourceUnresolved"
            assert unresolved["sourceIdentity"] != detail["sourceIdentity"]
            assert not unresolved["canStage"] and unresolved["stageID"] == ""
            assert src.read_bytes() == authored() and dst.read_bytes() == written
        print("hades2_swift_quest_lifecycle_source_conditions_physical_apply_and_ambiguous_owners_ok", flush=True)
