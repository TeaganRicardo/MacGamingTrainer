"""Direct narrative facts, separate verified resets, and repairs in one physical save."""
from pathlib import Path
from tempfile import TemporaryDirectory

from fixtures.hades2_journey_reader import read_save
from fixtures.hades2_journey_setup import stage
from fixtures.hades2_save import save_bytes
from headless_worker import WorkerSession


def exercise(worker):
    with TemporaryDirectory(prefix="mgt-native-narrative-edits-") as temporary:
        base = Path(temporary).resolve()
        stage(base, "record", Path(__file__).resolve().parents[1])
        game = {"Resources": {"GiftPoints": 2}, "Flags": {"UncataloguedBoolean": True},
                "QuestStatus": {"QuestHelpDora": "CashedOut", "QuestUnlockMoros": "Unlocked"},
                "QuestsCompleted": {"QuestHelpDora": True}, "QuestsViewed": {"QuestHelpDora": True},
                "TextLinesRecord": {"GiftLine": True, "UnverifiedScene": False, "HecatePostTrueEnding01": True},
                "TextLinesChoiceRecord": {"UnverifiedScene": " Choice A "},
                "GiftTextLinesOrderRecord": {"Hecate": {1: "GiftLine"}},
                "SpeechRecord": {"/VO/Unknown_0001": 3, "/VO/Legacy_0001": True},
                "KeepOpaque": {"Future": "unchanged"}}
        run = {"TextLinesRecord": {"GiftLine": True}, "SpeechRecord": {"/VO/Unknown_0001": 1}}
        path = base / "saves/Profile1.sav"
        original = save_bytes([{"GameState": game, "CurrentRun": run}])
        path.write_bytes(original)
        script = base / "native-game/Contents/Resources/Content/Scripts/StoryResetData.lua"
        verified = script.read_bytes()
        script.unlink()  # Physical facts remain editable without installed reset evidence.
        manifest = base / "module.json"
        key = {"rootId": "main", "relativePath": path.name}

        def send(command, params, *, ok=True):
            reply = session.send(dict(id=str(len(session.steps)), command="save_editor_" + command, params=params))
            assert reply["ok"] is ok, (command, params, reply)
            return reply["result" if ok else "error"]

        def reopen():
            opened = send("open", {"source": key, "target": key})
            return {k: opened[k] for k in ("workspaceId", "baselineGeneration")}

        def edit(entry, value, *, ok=True):
            op = "setEnum" if entry.startswith("quest:") else "set"
            return send("stage", own | {"entryId": entry, "operation": op, "value": value, "language": "en"}, ok=ok)

        with WorkerSession([worker, manifest, "--game", "hades2"], home=base / "home", manifest=manifest) as session:
            own = reopen()
            assert edit("quest:QuestCatchFish", "Unrecorded")["actionCount"] == 0
            assert edit("resource:GiftPoints", 1_000_000)["actions"][0]["after"] == 1_000_000
            assert send("unstage", own | {"entryId": "resource:GiftPoints"})["actionCount"] == 0
            quests = send("query", own | {"domain": "progression", "search": "QuestHelpDora", "language": "en"})
            assert next(row for row in quests["items"] if row["id"] == "quest:QuestHelpDora")["editable"]
            edits = {
                "quest:QuestHelpDora": "Unlocked", "quest:QuestUnlockMoros": "CashedOut", "quest:QuestCatchFish": "Complete",
                "flag:UncataloguedBoolean": False, "dialogue:GiftLine": False, "dialogue:UnverifiedScene": True,
                "dialogueChoice:UnverifiedScene": " Choice B ", "questObservation:QuestsViewed:QuestHelpDora": False,
                "questObservation:QuestsUpdated:QuestHelpDora": True, "speech:/VO/Unknown_0001": 12,
                "speech:/VO/Legacy_0001": False,
            }
            for entry, value in edits.items():
                edit(entry, value)
            review = send("review", own | {"language": "en"})
            assert review["actionCount"] == 11 and review["effectCount"] >= 2
            assert {r["id"]: r["after"] for r in review["actions"]} == edits
            assert path.read_bytes() == original
            for entry, value in (("questObservation:QuestsCompleted:QuestCatchFish", False), ("dialogueReset:GiftLine", False),
                                 ("speech:/VO/Unknown_0001", 1.5), ("speech:/VO/Unknown_0001", -1),
                                 ("speech:/VO/Legacy_0001", 1), ("dialogueChoice:UnverifiedScene", True)):
                edit(entry, value, ok=False)
                assert send("review", own | {"language": "en"}) == review
                assert path.read_bytes() == original
            applied = send("apply", own)
            assert applied["applied"] and applied["verified"] and not applied["runtimeReloaded"]
            backup = base / "data/saves/snapshots" / applied["previousSnapshotId"] / "files/main/Profile1.sav"
            assert backup.read_bytes() == original
            fresh = read_save(path).roots[0]
            state = fresh["GameState"]
            for quest, value in (("QuestHelpDora", "Unlocked"), ("QuestUnlockMoros", "CashedOut"), ("QuestCatchFish", "Complete")):
                assert state["QuestStatus"][quest] == value
            assert "QuestHelpDora" not in state["QuestsCompleted"] and state["QuestsCompleted"]["QuestUnlockMoros"] is True
            assert state["QuestsCompleted"]["QuestCatchFish"] is True and state["Resources"]["GiftPoints"] == 2
            assert state["Flags"]["UncataloguedBoolean"] is False and state["TextLinesRecord"]["GiftLine"] is False
            assert state["TextLinesRecord"]["UnverifiedScene"] is True and state["TextLinesChoiceRecord"]["UnverifiedScene"] == " Choice B "
            assert state["QuestsViewed"]["QuestHelpDora"] is False and state["QuestsUpdated"]["QuestHelpDora"] is True
            assert state["SpeechRecord"]["/VO/Unknown_0001"] == 12 and state["SpeechRecord"]["/VO/Legacy_0001"] is False
            assert fresh["CurrentRun"]["TextLinesRecord"]["GiftLine"] is True and fresh["CurrentRun"]["SpeechRecord"]["/VO/Unknown_0001"] == 1
            assert state["GiftTextLinesOrderRecord"]["Hecate"][1] == "GiftLine" and state["KeepOpaque"]["Future"] == "unchanged"

            own = reopen()
            assert send("review", own)["actionCount"] == 0
            err = edit("dialogueReset:HecatePostTrueEnding01", False, ok=False)
            assert err["presentation"] == "hades2.saveEditor.error.evidenceUnavailable"
            edit("dialogueReset:UnverifiedScene", False, ok=False)
            script.write_bytes(verified)
            assert edit("dialogueReset:HecatePostTrueEnding01", False)["actionCount"] == 1
            edit("dialogueReset:UnverifiedScene", False, ok=False)
            send("apply", own)
            state = read_save(path).roots[0]["GameState"]
            assert "HecatePostTrueEnding01" not in state["TextLinesRecord"] and state["TextLinesRecord"]["UnverifiedScene"] is True
            send("close", own)

            # Same-status selection repairs a missing physical completion bit.
            game["QuestStatus"]["QuestCatchFish"] = "Complete"
            assert "QuestCatchFish" not in game["QuestsCompleted"]
            path.write_bytes(save_bytes([{"GameState": game, "CurrentRun": run}]))
            own = reopen()
            assert edit("quest:QuestCatchFish", "Complete")["actionCount"] == 1
            send("apply", own)
            assert read_save(path).roots[0]["GameState"]["QuestsCompleted"]["QuestCatchFish"] is True
    print("hades2_narrative_eleven_mixed_edits_verified_reset_and_same_status_repair_ok", flush=True)
