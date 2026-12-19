"""Search and stage native interaction meanings over a real isolated Swift Save workspace."""
from pathlib import Path
from tempfile import TemporaryDirectory

from fixtures.hades2_journey_reader import read_save
from fixtures.hades2_journey_setup import stage
from fixtures.hades2_save import save_bytes
from headless_worker import WorkerSession


def exercise(worker):
    with TemporaryDirectory(prefix="mgt-hades2-field-meanings-") as directory:
        base = Path(directory).resolve()
        stage(base, "editor", Path(__file__).resolve().parents[1])
        for language, names in {
            "en": {"NPC_Hecate_01": "Hecate", "NPC_Hecate_Story_01": "Hecate", "NPC_Apollo_Story_01": "Apollo",
                   "FrogFamiliar": "Frinos", "Shrine": "Oath of the Unseen",
                   "NPCUseTextSpecial": "Salute", "FamiliarUseTextSpecial": "Confide",
                   "Objective_NemesisBet": "Win the wager", "DashStrike": "Dash-Strike",
                   "TimeChallengeValue": "TimeChallengeValue",
                   "ChallengeSwitch_Value": "{$Amount}{!Icons.Currency}",
                   "Objective_WeaponStaffDash": "{$Keywords.DashStrike}{!Icons.ObjectiveSeparator}Press {RU} then {A2}",
                   "Objective_WeaponStaffSwing5": "{!Icons.Omega} Attack{!Icons.ObjectiveSeparator}Hold {A2}"},
            "zh-CN": {"NPC_Hecate_01": "赫卡忒", "NPC_Hecate_Story_01": "赫卡忒", "NPC_Apollo_Story_01": "阿波罗",
                      "FrogFamiliar": "弗利诺斯", "Shrine": "无形者之誓",
                      "NPCUseTextSpecial": "致意", "FamiliarUseTextSpecial": "倾诉",
                      "Objective_NemesisBet": "赢得赌约", "DashStrike": "突袭",
                      "Objective_WeaponStaffDash": "{$Keywords.DashStrike}{!Icons.ObjectiveSeparator}按 {RU} 后按 {A2}",
                      "Objective_WeaponStaffSwing5": "{!Icons.Omega} 攻击{!Icons.ObjectiveSeparator}长按 {A2}"},
        }.items():
            folder = base / "native-game/Contents/Resources/Content/Game/Text" / language
            folder.mkdir(parents=True, exist_ok=True)
            (folder / ("Fields." + language + ".sjson")).write_text("\n".join(
                '{ Id = "' + key + '" DisplayName = "' + value + '" }'
                for key, value in names.items()), encoding="utf-8")
        state = {"Resources": {}, "Flags": {"FutureFlag": True},
                 "NPCInteractions": {"NPC_Hecate_01": 3, "NPC_Hecate_Story_01": 9,
                                     "NPC_HorseAndChariot_01": 3, "NPC_LeopardGuest": 4},
                 "SpecialInteractRecord": {"NPC_Hecate_01": 4, "FrogFamiliar": 5, "Shrine": 1,
                                          "FutureInteraction": "stored value"},
                 "ObjectivesCompleted": {"NemesisBet": 2}, "LifetimeTraitStats": {"FutureTrait": {"UseCount": 2}}}
        src, dst = (base / "saves" / name for name in ("Profile1.sav", "Profile2.sav"))
        original = save_bytes([{"GameState": state, "CurrentRun": {}}])
        src.write_bytes(original)
        untouched = dst.read_bytes()
        manifest = base / "module.json"
        with WorkerSession([worker, manifest, "--game", "hades2"], home=base / "home", manifest=manifest) as session:
            def send(verb, **params):
                reply = session.send({"id": str(len(session.steps)), "command": "save_editor_" + verb, "params": own | params})
                assert reply["ok"], (verb, reply)
                return reply["result"]
            def query(**params):
                return send("query", **params)
            own = {}
            opened = send("open", source={"rootId": "main", "relativePath": src.name},
                          target={"rootId": "main", "relativePath": dst.name})
            own = {k: opened[k] for k in ("workspaceId", "baselineGeneration")}
            page = query(domain="entities", scope="story", search="Hecate Salute", language="en")
            assert page["total"] == 1, "the actual salute action cannot be found by its character and purpose"
            person = page["entities"][0]
            assert person["id"] == "person:Hecate"
            fields = {row["id"]: row for row in person["items"]}
            assert "Conversations" in fields["interaction:NPC_Hecate_01"]["name"]
            assert "Salute" in fields["specialInteraction:NPC_Hecate_01"]["name"]
            assert fields["interaction:NPC_Hecate_01"]["hostId"] == "NPC_Hecate_01"
            assert fields["interaction:NPC_Hecate_Story_01"]["hostId"] == "NPC_Hecate_Story_01"
            assert fields["interaction:NPC_Hecate_01"]["hostName"] != fields["interaction:NPC_Hecate_Story_01"]["hostName"]
            assert fields["interaction:NPC_Hecate_Story_01"]["value"] == 9
            context = query(domain="entities", search="赫卡忒 捉迷藏", language="en")
            assert any(group["id"] == "person:Hecate" for group in context["entities"])
            for offer, actor in (("HermesUpgrade", "NPC_Hermes_01"),
                                         ("SpellDrop", "NPC_Selene_01")):
                rows = query(domain="relationships", language="en", limit=200)["items"]
                contexts = {row["rawId"]: row["hostName"] for row in rows
                            if row["id"].startswith("specialInteraction:") and row["rawId"] in (offer, actor)}
                assert contexts[offer] != contexts[actor]
            assert "Special interactions" not in str(fields)
            # Apollo's story object has no special handler. It must not acquire a
            # fabricated zero-valued salute just because it is a known NPC.
            apollo = query(domain="relationships", search="Apollo", language="en")
            assert all(row["id"] != "specialInteraction:NPC_Apollo_Story_01" for row in apollo["items"])
            familiar = query(domain="entities", search="弗利诺斯 倾诉", language="en")
            assert any(group["id"] == "familiar:FrogFamiliar" for group in familiar["entities"])
            shrine = query(domain="entities", search="Shrine", language="en")
            assert any("Fate" in row["name"]
                       for group in shrine["entities"] for row in group["items"]
                       if row["id"] == "specialInteraction:Shrine")
            objective = query(domain="entities", scope="records", search="赢得赌约", language="en")
            assert any(row["id"] == "objective:NemesisBet" for group in objective["entities"] for row in group["items"])
            countdown = query(domain="entities", scope="records", search="TimeChallengeValue", language="en")
            assert next(row for group in countdown["entities"] for row in group["items"]
                        if row["id"] == "objective:TimeChallengeValue")["name"] == "Objective completions · Timed challenge countdown"
            for term, identity, label in (("突袭", "WeaponStaffDash", "Dash-Strike"),
                                            ("Ω 攻击", "WeaponStaffSwing5", "Ω Attack")):
                objective = query(domain="entities", scope="records", search=term, language="en")
                row = next(row for group in objective["entities"] for row in group["items"] if row["id"] == "objective:" + identity)
                assert row["name"] == "Objective completions · " + label
            owners = query(domain="relationships", language="en", limit=200)["items"]
            assert all("Recorded value" not in row["name"] and "Special interactions" not in row["name"] for row in owners)
            assert next(row for row in owners if row["id"] == "specialInteraction:HubGardenPlot")["entityName"] == "Soil Plots"
            # The renamed descriptor retains the exact writable field and staging path.
            send("stage", entryId="specialInteraction:NPC_Hecate_01", operation="set", value=7)
            assert send("review")["actions"][0]["after"] == 7
            assert read_save(src).roots[0]["GameState"]["SpecialInteractRecord"]["NPC_Hecate_01"] == 4
            assert send("cancel")["count"] == 0
            for needle in ("FutureInteraction", "FutureFlag", "FutureTrait", "NPC_HorseAndChariot_01", "NPC_LeopardGuest"):
                ordinary = query(domain="entities", search=needle, language="en")
                assert ordinary["total"] == 0, "unidentified data was given a misleading ordinary label"
            raw = query(domain="advanced", path=["GameState", "SpecialInteractRecord"], language="en")
            future = next(row for row in raw["items"] if row["rawId"] == "FutureInteraction")
            assert future["editable"] and future["value"] == "stored value"

            assert src.read_bytes() == original and dst.read_bytes() == untouched
        print("hades2_swift_save_field_owners_bilingual_search_and_unknown_advanced_only_ok", flush=True)
