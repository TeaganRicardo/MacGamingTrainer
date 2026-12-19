"""Entity pages, owner-local edits and source-bound grouping through the Hades II Swift worker."""
from hashlib import sha256
import json
from pathlib import Path
from tempfile import TemporaryDirectory

from fixtures.hades2_journey_setup import stage
from fixtures.hades2_journey_reader import read_save
from fixtures.hades2_save import save_bytes
from headless_worker import WorkerSession


def exercise(worker):
    with TemporaryDirectory(prefix="mgt-hades2-entity-workspace-") as directory:
        base = Path(directory).resolve()
        module = Path(__file__).resolve().parents[1]
        stage(base, "record", module)
        state = {"Resources": {"MetaCurrency": 123, "GiftPoints": 0}, "GameplayTime": 10, "TotalTime": 20,
                 "TotalRequiredEnemyKills": 0, "NPCInteractions": {"NPC_Nemesis_01": 3},
                 "MetaUpgradeState": {"ChanneledCast": {"Unlocked": True, "Level": 2, "Equipped": False}},
                 "Flags": {}, "TextLinesRecord": {}, "TextLinesChoiceRecord": {}, "GiftTextLinesOrderRecord": {}}
        scene = "NemesisPostTrueEnding01"
        src = base / "saves/Profile1.sav"
        dst = base / "saves/Profile2.sav"
        untouched = dst.read_bytes()
        manifest = base / "module.json"
        argv = [worker, manifest, "--game", "hades2"]

        def key(path):
            return {"rootId": "main", "relativePath": path.name}
        def send(verb, params, *, ok=True):
            reply = session.send({"id": str(len(session.steps)), "command": "save_editor_" + verb, "params": params})
            assert reply["ok"] is ok, (verb, reply)
            return reply["result" if ok else "error"]
        def query(**params):
            return send("query", own | {"domain": "entities"} | params)
        def open_workspace():
            result = send("open", {"source": key(src), "target": key(dst)})
            return {k: result[k] for k in ("workspaceId", "baselineGeneration")}

        src.write_bytes(save_bytes([{"GameState": state, "CurrentRun": {}}]))
        original = src.read_bytes()
        with WorkerSession(argv, home=base / "home", manifest=manifest) as session:
            own = open_workspace()
            page = query(language="en", limit=200)
            assert page["scope"] == "all" and page["total"] >= 3
            groups = page["entities"]
            assert any(g["id"] == "entry:resource:MetaCurrency" for g in groups)
            assert all(g["items"] and all(not any(k.startswith("_") for k in r) for r in g["items"]) for g in groups)
            for index, group in enumerate(groups):
                single = query(language="en", offset=index, limit=1)
                assert single["entities"] == [group] and single["total"] == page["total"]
                assert single["hasMore"] is (index + 1 < page["total"])

            card = query(scope="growth", search="ChanneledCast", language="en", limit=1)
            assert card["total"] == 1 and card["entities"][0]["id"] == "arcana:ChanneledCast"
            fields = {row["id"]: row for row in card["entities"][0]["items"]}
            assert set(fields) == {"card:ChanneledCast:" + suffix for suffix in ("Unlocked", "Level", "Equipped")}
            assert all(row["editable"] and row["mutationKinds"] == ["set"] for row in fields.values())
            field = "card:ChanneledCast:Level"
            assert fields[field]["value"] == 2
            send("stage", own | {"entryId": field, "operation": "set", "value": 3})
            review = send("review", own)
            assert review["actionCount"] == 1 and review["changes"][0]["after"] == 3
            pinned = query(scope="growth", search="ChanneledCast", language="en")["entities"][0]["items"]
            assert next(r for r in pinned if r["id"] == field)["value"] == 2
            assert send("cancel", own)["count"] == 0 and src.read_bytes() == original and dst.read_bytes() == untouched

            people = query(scope="story", search="Nemesis", language="zh-CN", limit=10)
            person = next(group for group in people["entities"] if group["id"] == "person:Nemesis")
            assert any(row["id"] == "interaction:NPC_Nemesis_01" for row in person["items"])
            missing = query(scope="resources", search="GiftPoints", language="en")
            assert any(g["id"] == "entry:resource:GiftPoints" and g["items"][0]["value"] == 0 for g in missing["entities"])
            assert all(row["rawId"] != "GiftPoints" for group in query(scope="resources")["entities"] for row in group["items"])
            for invalid in ("future", "", 5, None):
                error = send("query", own | {"domain": "entities", "scope": invalid}, ok=False)
                assert (error["code"], error["presentation"]) == ("invalid_request", "hades2.saveEditor.error.invalidQuery")
            send("close", own)

        # Tie this exact stored scene to an installed NPC source, not to a guessed substring.
        state["TextLinesRecord"][scene] = True
        state["TextLinesChoiceRecord"][scene] = "ChoiceA"
        src.write_bytes(save_bytes([{"GameState": state, "CurrentRun": {"TextLinesRecord": {scene: True}}}]))
        original = src.read_bytes()
        game = base / "native-game/Contents/Resources/Content"
        script = game / "Scripts"
        story = script / "StoryResetData.lua"
        story.write_text('StoryResetData = { TextLines = { "NemesisPostTrueEnding01" } }')
        (script / "NPCData_Nemesis.lua").write_text('''UnitSetData = {
 NPC_Nemesis_01 = { InteractTextLineSets = {
  NemesisPostTrueEnding01 = { { Cue = "/VO/Nemesis_0407", Text = "I remember this" } },
 } },
}''')
        voice_event = "NemesisVoiceOnly.VoiceLines"
        captions = {"en": ("Nemesis", "I remember this", "A voice without a scene"),
                    "zh-CN": ("涅墨西斯", "我记得这件事", "没有剧情记录的语音")}
        for language, (person, line, voice) in captions.items():
            (game / "Game/Text" / language / "Nemesis.sjson").write_text(f"""{{ Texts = [
 {{ Id = "NPC_Nemesis_01" DisplayName = "{person}" }}
 {{ Id = "Nemesis_0407" DisplayName = "{line}" Event = "{scene}" }}
 {{ Id = "Nemesis_9999" DisplayName = "{voice}" Event = "{voice_event}" }}
] }}""")
        resources = json.loads(manifest.read_bytes())["appResources"]
        declaration = base / next(row["destination"] for row in resources if row["source"] == "@supportedBuild/installed_source_hashes.json")
        contract = json.loads(declaration.read_bytes())
        contract["owners"]["storyReset"]["files"][story.name] = sha256(story.read_bytes()).hexdigest()
        declaration.write_text(json.dumps(contract))
        with WorkerSession(argv, home=base / "home", manifest=manifest) as session:
            own = open_workspace()
            linked = query(scope="story", search="Nemesis", language="en", limit=1)
            assert linked["total"] >= 1
            person = next(group for group in linked["entities"] if group["id"] == "person:Nemesis")
            fields = {row["id"]: row for row in person["items"]}
            assert {"interaction:NPC_Nemesis_01", "dialogue:" + scene} <= fields.keys()
            assert all(row["domain"] != "investigate" and (row["domain"] != "dialogue" or scene not in row["name"])
                       for row in fields.values())
            record = fields["dialogue:" + scene]
            assert record["editable"] and record["content"] == ["I remember this"]
            evidence = send("detail", own | {"entryId": "investigate:" + scene, "language": "en"})
            assert evidence["sourceStatus"] == "available"
            assert src.read_bytes() == original and dst.read_bytes() == untouched

            play, reset = "dialogue:" + scene, "dialogueReset:" + scene
            for language, (person, line, _) in captions.items():
                page = query(scope="story", search="Nemesis", language=language)
                rows = {r["id"]: r for group in page["entities"] for r in group["items"]}
                assert "dialogue:" + voice_event not in rows and "dialogueReset:" + voice_event not in rows
                assert (rows[play]["entityName"], rows[play]["content"]) == (person, [line])
                assert (rows[reset]["mutationKinds"], rows[reset]["choices"]) == (["set"], [False])
            send("stage", own | {"entryId": play, "operation": "set", "value": False, "language": "en"})
            for language, (person, line, _) in captions.items():
                action, = send("review", own | {"language": language})["actions"]
                assert (action["entryId"], action["entityId"], action["entityName"]) == (play, "person:Nemesis", person)
                assert (action["content"], action["hostName"]) == ([line], line)
                assert action["name"] == ("Played" if language == "en" else "已播放")
            assert send("cancel", own)["count"] == 0
            assert src.read_bytes() == original and dst.read_bytes() == untouched

            send("stage", own | {"entryId": reset, "operation": "set", "value": False})
            for language, names in (("en", ["Scene choice", "Current run · Played scene"]),
                                    ("zh-CN", ["剧情选择", "当前挑战 · 已播放剧情"])):
                action, = send("review", own | {"language": language})["actions"]
                assert (action["entityName"], action["hostName"]) == captions[language][:2]
                assert [(e["name"], e["before"], e["after"]) for e in action["effects"]] == [
                    (names[0], "ChoiceA", None), (names[1], True, None)]
            assert src.read_bytes() == original and dst.read_bytes() == untouched
            receipt = send("apply", own)
            assert receipt["verified"]
            checkpoint = base / "data/saves/snapshots" / receipt["previousSnapshotId"] / "files/main/Profile2.sav"
            assert checkpoint.read_bytes() == untouched
        installed = read_save(dst).roots[0]
        for owner in (installed["GameState"]["TextLinesRecord"], installed["GameState"]["TextLinesChoiceRecord"],
                      installed["CurrentRun"]["TextLinesRecord"]):
            assert scene not in owner
        assert src.read_bytes() == original
        print("hades2_swift_save_entity_pages_scoped_drafts_and_verified_npc_owner_ok", flush=True)
