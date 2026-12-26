"""Query authored dialogue and drive native cold-save decisions through the shipping Swift worker."""
import hashlib
import json
from pathlib import Path
from tempfile import TemporaryDirectory

from fixtures.hades2_journey_reader import read_save
from fixtures.hades2_journey_setup import probe_environment, stage
from fixtures.hades2_save import save_bytes
from headless_worker import WorkerSession
from macos_fixture_policy import launch_fixture


SCENE = "NemesisPostTrueEnding01"


def source_tree(folder):
    scripts = folder / 'Scripts'
    english = folder / 'Game/Text/en'
    chinese = folder / 'Game/Text/zh-CN'
    for path in (scripts, english, chinese):
        path.mkdir(parents=True, exist_ok=True)
    reset = scripts / 'StoryResetData.lua'
    reset.write_text('''StoryResetData = {
 TextLines = {
 "NemesisPostTrueEnding01", "NemesisAboutChronosBossFights01",
 "HecateAboutUltimateProgress03", "HecateAboutUltimateProgress03_A",
 "HecateAboutUltimateProgress04", "PreTrueEnding01", "HadesWithPersephone01",
 "HecateAboutTyphonFight03",
 }
}
''', encoding='utf-8')
    (scripts / 'NPCData_Nemesis.lua').write_text('''UnitSetData = {
  NemesisPostTrueEnding01 = {
    GameStateRequirements = {{PathTrue = {"CurrentRun", "TextLinesRecord", "TrueEndingFinale01"}}},
    { Cue = "/VO/Nemesis_0407", Text = "English authored line" },
    { Cue = "/VO/Nemesis_0408", Text = "Second authored line" },
  },
  NemesisAboutChronosBossFights01 = {
    GameStateRequirements = {
      {PathTrue = {"CurrentRun", "RoomsEntered", "I_Boss01"}},
      {PathTrue = {"CurrentRun", "Cleared"}},
      {Path = {"GameState", "EnemyKills", "Chronos"}, Comparison = ">=", Value = 3},
      {PathTrue = {"GameState", "TextLinesRecord", "NemesisGift03"}},
    },
    { Cue = "/VO/Nemesis_0252", Text = "Many prerequisites" },
  },
  NPC_Nemesis_01 = {
    InteractVoiceLines = {
      { Cue = "/VO/Nemesis_Ambient9001", Text = "Ambient only" },
    },
    GiftTextLineSets = {
      NemesisBathHouseRepeatable01 = {
        GameStateRequirements = {{PathTrue = {"GameState", "WorldUpgradesAdded", "WorldUpgradeBathHouse"}}},
        { Cue = "/VO/Nemesis_Bath9001", Text = "Repeatable bathhouse scene" },
      },
    },
  },
}
''', encoding='utf-8')
    (scripts / 'NPCData_Hecate.lua').write_text('''UnitSetData = {
  HecateAboutUltimateProgress03_A = {
    GameStateRequirements = { {NamedRequirements = {"HecateMissing"}} },
    { Cue = "/VO/Hecate_0795", Text = "Shared scene cue" },
  },
  HecateAboutUltimateProgress03 = {
    GameStateRequirements = { {OrRequirements = {
      { PathTrue = {"GameState", "TextLinesRecord", "SeenPrequel"}},
      { PathFalse = {"GameState", "TextLinesRecord", "OtherVersion"}} } } },
    { Cue = "/VO/Hecate_0795", Text = "Shared scene cue" },
  },
  HecateAboutUltimateProgress04 = {
    { Cue = "/VO/Hecate_0942", Text = "Localized in other file" },
  },
  HecateAboutTyphonFight03 = {
    { Cue = "/VO/Melinoe_0585_A", Text = "Only source English" },
    { Cue = "/VO/Melinoe_0585_B", Text = "Only source English" },
  },
  NPC_Hecate_01 = {
    InteractTextLineSets = {
      HecateAboutTyphonFight02_B = {
        PlayOnce = true,
        { Cue = "/VO/Hecate_Typhon9001", Text = "Scene without a localization Event" },
      },
    },
  },
}
''', encoding='utf-8')
    (scripts / 'NPCData_Hermes.lua').write_text('''UnitSetData = {
  HermesFieldAboutTyphon03 = {
    { Cue = "/VO/MelinoeField_4215", Text = "Only unlocalized script text" },
    -- { Cue = "/VO/DisabledHermes_0001", Text = "Commented out" },
  },
}
''', encoding='utf-8')
    (scripts / 'NPCData_Hades.lua').write_text('''FirstOwner = {
  HadesWithPersephone01 = {Partner = "Persephone", { Cue = "/VO/Hades_0001" }},
}
SecondOwner = {
  HadesWithPersephone01 = {CopyDataFromPartner = true, { Cue = "/VO/Persephone_0001" }},
}
''', encoding='utf-8')
    (english / '_NPCData_Nemesis.en.sjson').write_text('''{
 Texts = [
  { Id = "Nemesis_0408" DisplayName = "Second authored line" Speaker = "Nemesis" Event = "NemesisPostTrueEnding01" }
  { Id = "Nemesis_0407" DisplayName = "My father has returned" Speaker = "Nemesis" Event = "NemesisPostTrueEnding01"
    // Id = "InjectedCue"
    // DisplayName = "INJECTED TRANSLATION"
  }
  { Id = "Nemesis_0252" DisplayName = "Fought Chronos repeatedly" Speaker = "Nemesis" Event = "NemesisAboutChronosBossFights01" }
  { Id = "Nemesis_GenericVoice01" DisplayName = "Unrelated ambient speech" Event = "NPC_Nemesis_01.InteractVoiceLines" }
  { Id = "Nemesis_EventOnly01" DisplayName = "Unresolved event wording" Event = "NemesisOnlyLocalizationEvent01" }
  { Id = "Nemesis_Bath9001" DisplayName = "The springs again" }
  // { Id = "Commented_01" DisplayName = "Not live" Event = "NemesisPostTrueEnding01" }
 ]
}
''', encoding='utf-8')
    (english / '_NPCData_Hecate.en.sjson').write_text('''{ Texts = [
 { Id = "Hecate_0795" DisplayName = "Shared" Event = "HecateAboutUltimateProgress03_A" }
 { Id = "Hecate_Typhon9001" DisplayName = "Typhon follow-up" }
] }''', encoding='utf-8')
    (english / '_EnemyData_Hecate.en.sjson').write_text('''{ Texts = [
 { Id = "Hecate_0942" DisplayName = "From enemy text" Event = "HecateBossAboutEndingPath04" }
] }''', encoding='utf-8')
    (chinese / '_NPCData_Nemesis.zh-CN.sjson').write_text('''{ Texts = [
 { Id = "Nemesis_0407" DisplayName = "我的父亲回来了" }
 { Id = "Nemesis_0252" DisplayName = "多次击败克洛诺斯" }
 { Id = "Nemesis_Bath9001" DisplayName = "再次泡温泉" }
] }''', encoding='utf-8')
    (chinese / '_NPCData_Hecate.zh-CN.sjson').write_text('''{ Texts = [
 { Id = "Hecate_0795" DisplayName = "同一台词" }
 { Id = "Hecate_Typhon9001" DisplayName = "台风之后" }
 { Id = "Hecate_ZHOnly9001" DisplayName = "仅中文场景" Event = "HecateChineseEventOnly01" Speaker = "赫卡忒" }
] }''', encoding='utf-8')
    (chinese / '_EnemyData_Hecate.zh-CN.sjson').write_text('''{ Texts = [
 { Id = "Hecate_0942" DisplayName = "跨文件翻译" }
] }''', encoding='utf-8')
    (english / 'HelpText.en.sjson').write_text(
        '{ Texts = [ { Id = "NPC_Nemesis_01" DisplayName = "Nemesis" } ] }',
        encoding='utf-8')
    (chinese / 'HelpText.zh-CN.sjson').write_text(
        '{ Texts = [ { Id = "NPC_Nemesis_01" DisplayName = "涅墨西斯" } ] }',
        encoding='utf-8')
    return hashlib.sha256(reset.read_bytes()).hexdigest()


def flatten(tree):
    return [tree] + [part for child in tree['children'] for part in flatten(child)]


def exercise(worker):
    with TemporaryDirectory(prefix="mgt-hades2-investigation-") as directory:
        base = Path(directory).resolve()
        stage(base, "editor", Path(__file__).resolve().parents[1])
        game = base / "native-game/Contents/Resources/Content"
        checksum = source_tree(game)
        manifest = base / "module.json"
        resources = json.loads(manifest.read_bytes())["appResources"]
        decl = base / next(r["destination"] for r in resources if r["source"] == "@supportedBuild/installed_source_hashes.json")
        def declare(digest):
            decl.write_text(json.dumps({"owners": {"storyReset": {"files": {"StoryResetData.lua": digest}}}}))
        declare(checksum)
        source, target = (base / "saves" / name for name in ("Profile1.sav", "Profile2.sav"))
        original_target = target.read_bytes()
        def key(path):
            return {"rootId": "main", "relativePath": path.name}
        def begin(state, *, root=None, contract=False):
            nonlocal own
            if own:
                send("close")
            own = {}
            root = {"GameState": state, "CurrentRun": {}} if root is None else root
            source.write_bytes(save_bytes([root]))
            opened = (send("open", source=key(source), target=key(target), contract=1)
                      if contract else send("open", source=key(source), target=key(target)))
            own = {k: opened[k] for k in ("workspaceId", "baselineGeneration")}
        def send(name, *, ok=True, **params):
            reply = session.send({"id": str(len(session.steps)), "command": "save_editor_" + name, "params": own | params})
            assert reply["ok"] is ok, (name, reply)
            return reply["result" if ok else "error"]
        def query(*, search, offset=0, limit=20, language="en", state_filter="all"):
            return send("query", domain="investigate", search=search, offset=offset, limit=limit, language=language, stateFilter=state_filter)
        def detail(scene, language):
            return send("detail", entryId="investigate:" + scene, language=language)
        state = {"TextLinesRecord": {SCENE: True, "NemesisGift03": True}, "EnemyKills": {"Chronos": 8},
                 "GiftTextLinesOrderRecord": {}, "TextLinesChoiceRecord": {}}
        own = {}
        with WorkerSession([worker, manifest, "--game", "hades2"], home=base / "home", manifest=manifest) as session:
            begin(state)
            (base / "investigation-baseline.sav").write_bytes(source.read_bytes())
            assert query(search="", limit=30)["sourceStatus"] == "available"
            assert query(search='', offset=0, limit=30, language='en')['total'] == 2
            found = query(search='Nemesis', offset=0, limit=100, language='zh-CN')
            assert found['total'] >= 2
            assert {row['rawId'] for row in found['items']} >= {'NemesisPostTrueEnding01', 'NemesisAboutChronosBossFights01', 'NemesisBathHouseRepeatable01'}
            grouped = next(row for row in found['items'] if row['rawId'] == 'NemesisPostTrueEnding01')
            assert grouped['entityId'] == 'person:Nemesis'
            assert grouped['entityName'] == '涅墨西斯'
            english = query(
                search='NemesisPostTrueEnding01', offset=0, limit=10,
                language='en',
            )['items'][0]
            assert english['entityId'] == grouped['entityId']
            assert english['entityName'] == 'Nemesis'
            unowned = query(
                search='PreTrueEnding01', offset=0, limit=10,
                language='en',
            )['items'][0]
            assert unowned['entityId'] is None and unowned['entityName'] is None
            # Two real native scenes lack both StoryReset and a matching SJSON Event.
            # Their immediate owners are authored TextLineSets, not voice-line lists.
            bath = query(search='NemesisBathHouseRepeatable01', offset=0, limit=10, language='zh-CN')
            typhon = query(search='HecateAboutTyphonFight02_B', offset=0, limit=10, language='zh-CN')
            assert [row['rawId'] for row in bath['items']] == ['NemesisBathHouseRepeatable01']
            assert [row['rawId'] for row in typhon['items']] == ['HecateAboutTyphonFight02_B']
            assert all(row['status'] == 'notRecorded' and not row['canStage'] for row in bath['items'] + typhon['items'])
            assert detail('NemesisBathHouseRepeatable01', 'zh-CN')['lines'][0]['zhCN'] == ['再次泡温泉']
            assert detail('HecateAboutTyphonFight02_B', 'en')['lines'][0]['en'] == ['Typhon follow-up']
            voice_clues = query(search='InteractVoiceLines', offset=0, limit=20, language='en')['items']
            assert not any(row['rawId'] == 'InteractVoiceLines' for row in voice_clues)
            assert any(row['rawId'] == 'NPC_Nemesis_01.InteractVoiceLines' and row['status'] == 'unknown'
                       for row in voice_clues)
            # Searching the same bilingual character label shown in result headings
            # must find her scenes even when none of their dialogue contains that name.
            localized = query(search='涅墨西斯', offset=0, limit=100, language='zh-CN')
            assert {'NemesisPostTrueEnding01', 'NemesisBathHouseRepeatable01'} <= {row['rawId'] for row in localized['items']}
            assert query(search='HecateMissing', offset=0, limit=100, language='en')['total'] == 0, (
                'an invisible technical prerequisite was presented as a matching dialogue')
            assert query(search='我的父亲', offset=0, limit=10, language='zh-CN')['total'] == 1
            # A zh-CN-only Event/Id is still discoverable; its English counterpart
            # is explicitly missing, not silently copied or synthesized.
            chinese_only = query(search='仅中文场景', offset=0, limit=10, language='zh-CN')
            assert [row['rawId'] for row in chinese_only['items']] == ['HecateChineseEventOnly01']
            only_line = detail('HecateChineseEventOnly01', 'zh-CN')['lines'][0]
            assert only_line['zhCN'] == ['仅中文场景'] and only_line['en'] == []
            assert only_line['speaker'] == '赫卡忒'
            assert only_line['events'] == ['HecateChineseEventOnly01']
            assert query(search='My father has returned', offset=0, limit=10, language='en')['total'] == 1
            assert query(search='Nemesis_0407', offset=0, limit=10, language='en')['total'] == 1
            assert query(search='TrueEndingFinale01', offset=0, limit=10, language='en')['total'] >= 1
            # Native SJSON comments are not fields: the active cue must survive,
            # and the commented words must never enter the searchable text index.
            assert query(search='INJECTED TRANSLATION', offset=0, limit=10, language='en')['total'] == 0
            assert query(search='InjectedCue', offset=0, limit=10, language='en')['total'] == 0
            # Event keys can be generic voice entrypoints, not scripted scenes.
            # An Event without an authored scene/reset identity is only a clue.
            for token in ('NPC_Nemesis_01.InteractVoiceLines', 'NemesisOnlyLocalizationEvent01'):
                event_only = query(search=token, offset=0, limit=10, language='en')
                assert event_only['total'] == 1
                assert event_only['items'][0]['status'] == 'unknown'
                assert not event_only['items'][0]['canStage']
                unresolved = detail(event_only['items'][0]['rawId'], 'en')
                assert unresolved['sourceResolution'] == 'unresolved'
                assert not unresolved['canStage']
            assert query(search='NemesisOnlyLocalizationEvent01', offset=0, limit=10,
                                 language='en', state_filter='notRecorded')['total'] == 0
            assert query(search='PreTrueEnding01', offset=0, limit=10, language='en')['items'][0]['status'] == 'notRecorded'
            assert query(search='Nemesis', offset=1, limit=1, language='en')['total'] == found['total']

            nemesis = detail('NemesisPostTrueEnding01', 'en')
            assert [item['cueId'] for item in nemesis['lines'][:2]] == ['Nemesis_0407', 'Nemesis_0408']
            assert nemesis['status'] == 'recorded' and nemesis['futureEligibility'] == 'unknown'
            n = flatten(nemesis['definitions'][0]['requirements'][0]['tree'])
            assert any('CurrentRun.TextLinesRecord.TrueEndingFinale01' in entry['text'] and entry['evidence'] == 'unknown' for entry in n)
            and_nodes = detail('NemesisAboutChronosBossFights01', 'en')['definitions'][0]['requirements'][0]['tree']
            all_nodes = flatten(and_nodes)
            assert any('CurrentRun.RoomsEntered.I_Boss01' in entry['text'] for entry in all_nodes)
            # The authored comparison is not an eligibility prediction; the actual
            # cold-save scalar must nevertheless be inspectable alongside its threshold.
            observed_chronos = next(entry for entry in all_nodes if 'GameState.EnemyKills.Chronos' in entry['text'])
            assert observed_chronos['evidence'] == 'recorded'
            # SGB1 numbers are doubles. The retired codec also displayed "8.0" after reading physical bytes.
            assert observed_chronos['observation'] == '8.0', observed_chronos
            assert observed_chronos['text'].endswith('Comparison: >=, Value: 3')
            current_run = next(entry for entry in all_nodes if 'CurrentRun.Cleared' in entry['text'])
            assert current_run['evidence'] == 'unknown' and current_run['observation'] is None
            assert any('CurrentRun.Cleared' in entry['text'] for entry in all_nodes)
            assert any('GameState.EnemyKills.Chronos' in entry['text'] and 'Comparison: >=' in entry['text'] for entry in all_nodes)
            assert any('GameState.TextLinesRecord.NemesisGift03' in entry['text'] for entry in all_nodes)

            variant = detail('HecateAboutUltimateProgress03', 'zh-CN')
            variant_a = detail('HecateAboutUltimateProgress03_A', 'zh-CN')
            assert variant['lines'][0]['cueId'] == variant_a['lines'][0]['cueId'] == 'Hecate_0795'
            assert variant['lines'][0]['zhCN'] == ['同一台词']
            assert any(entry['kind'] == 'or' for entry in flatten(variant['definitions'][0]['requirements'][0]['tree']))
            assert detail('HecateAboutUltimateProgress04', 'zh-CN')['lines'][0]['zhCN'] == ['跨文件翻译']
            assert detail('PreTrueEnding01', 'en')['definitions'] == []
            assert len(detail('HadesWithPersephone01', 'en')['definitions']) == 2
            no_translation = detail('HecateAboutTyphonFight03', 'zh-CN')['lines']
            assert len(no_translation) == 2 and all(not v['en'] and not v['zhCN'] for v in no_translation)
            hermes_missing = detail('HermesFieldAboutTyphon03', 'zh-CN')['lines']
            assert [line['cueId'] for line in hermes_missing] == ['MelinoeField_4215']
            assert not hermes_missing[0]['zhCN'] and not hermes_missing[0]['en']

            # Page against a complete real JSONL result, not a second implementation.
            for language in ("en", "zh-CN"):
                for term, status in (("", "all"), ("Nemesis", "all"), ("我的父亲", "all"),
                                     ("Nemesis", "recorded"), ("Nemesis", "notRecorded"),
                                     ("NemesisOnlyLocalizationEvent01", "unknown")):
                    args = dict(search=term, language=language, state_filter=status)
                    complete = query(offset=0, limit=200, **args)
                    assert complete["total"] == len(complete["items"])
                    for offset in (0, 1, complete["total"] + 1):
                        page = query(offset=offset, limit=1, **args)
                        expected = complete | {"offset": offset, "limit": 1, "items": complete["items"][offset:offset + 1]}
                        assert page == expected, (term, status, offset, {key: (expected[key], page[key]) for key in page if page[key] != expected[key]})
            # The very same characters in a saved string stay an unmodified string.
            begin(state | {"EnemyKills": {"Chronos": "8"}})
            rows = flatten(detail("NemesisAboutChronosBossFights01", "en")["definitions"][0]["requirements"][0]["tree"])
            assert next(row for row in rows if "GameState.EnemyKills.Chronos" in row["text"])["observation"] == "8"
            begin(state)
            def one(scene):
                return next(row for row in query(search=scene)["items"] if row["rawId"] == scene)
            allowed = one(SCENE)
            assert allowed["canStage"] and allowed["stageID"] == "dialogueReset:" + SCENE
            begin(state | {"TextLinesRecord": [(SCENE, True), (SCENE, False)]})
            row = one(SCENE)
            assert row["status"] == "ambiguous" and not row["canStage"]
            assert not detail(SCENE, "en")["canStage"]
            assert send("stage", ok=False, entryId="dialogueReset:" + SCENE, operation="set", value=False)["code"] == "ambiguousOwner"
            begin(state)
            scripts = game / "Scripts"
            aside = game / "not-installed"
            scripts.rename(aside)
            assert query(search="")["sourceStatus"] == "missing" and not one(SCENE)["canStage"]
            assert not detail(SCENE, "en")["canStage"]
            assert send("stage", ok=False, entryId="dialogueReset:" + SCENE, operation="set", value=False)["code"] == "invalid_request"
            aside.rename(scripts)
            declare("f" * 64)
            mismatch = detail(SCENE, "en")
            assert mismatch["sourceStatus"] == "mismatch" and mismatch["definitions"] == [] and not mismatch["canStage"]
            assert send("stage", ok=False, entryId="dialogueReset:" + SCENE, operation="set", value=False)["code"] == "invalid_request"
            declare(checksum)
            bath = "NemesisBathHouseRepeatable01"
            begin(state | {"TextLinesRecord": {SCENE: True, bath: True}, "GiftTextLinesOrderRecord": {"Nemesis": {1: SCENE}}})
            for scene, blocked in ((SCENE, "giftLinked"), (bath, "notResettable")):
                summary, full = one(scene), detail(scene, "en")
                assert summary["status"] == full["status"] == "recorded" and not summary["canStage"] and not full["canStage"]
                err = send("stage", ok=False, entryId="dialogueReset:" + scene, operation="set", value=False)
                assert summary["blockReasonCode"] == full["blockReasonCode"] == err["code"] == blocked
                assert summary["reason"] == full["reason"] == err["diagnostic"], err
            assert send("review")["count"] == 0 and target.read_bytes() == original_target
            begin(state)
            original = source.read_bytes()
            first, before = one(SCENE), detail(SCENE, "en")
            assert first["status"] == before["status"] == "recorded" and first["canStage"] and before["canStage"]
            assert send("stage", entryId=first["stageID"], operation="set", value=False)["count"] >= 1
            assert source.read_bytes() == original and target.read_bytes() == original_target
            receipt = send("apply")
            assert receipt["verified"] and not receipt["runtimeReloaded"]
            assert SCENE not in read_save(target).roots[0]["GameState"]["TextLinesRecord"]
            assert source.read_bytes() == original
            checkpoint = base / "data/saves/snapshots" / receipt["previousSnapshotId"] / "files/main/Profile2.sav"
            assert checkpoint.read_bytes() == original_target
            assert receipt["baselineGeneration"] != own["baselineGeneration"]
            own["baselineGeneration"] = receipt["baselineGeneration"]
            after, inspected = one(SCENE), detail(SCENE, "en")
            assert after["status"] == inspected["status"] == "notRecorded" and not after["canStage"] and not inspected["canStage"]
            assert inspected["sourceStatus"] == "available" and send("review")["count"] == 0
            cue = "/VO/Nemesis_0407"
            def spoken(language):
                page = send("query", domain="entities", scope="story", search="Nemesis", language=language, limit=200)
                return [row for group in page["entities"] for row in group["items"] if row["id"] == "speech:" + cue]
            begin(state | {"SpeechRecord": {}})
            assert spoken("en") == []
            for val in (0, True):
                begin(state | {"SpeechRecord": {cue: val}})
                field, = spoken("en")
                assert field["value"] == val and field["editable"]
                assert field["valueType"] == ("boolean" if val is True else "integer")
            for speech, code in (({cue: "invalid count"}, "unsupportedOwner"), ([(cue, 1), (cue, 2)], "ambiguousOwner")):
                begin(state | {"SpeechRecord": speech})
                field, = spoken("zh-CN")
                assert not field["editable"] and field["blockReasonCode"] == code
                assert field["name"] == "语音记录 · 我的父亲回来了" and field["englishName"] == "Speech history · My father has returned"
                assert field["entityId"] == "person:Nemesis"
            begin(None, root=[("GameState", {}), ("GameState", {}), ("CurrentRun", {})])
            # Both old and new public entities refuse the duplicate root as a whole.
            # The standalone projection below must still preserve the cue's owner diagnosis.
            send("query", ok=False, domain="entities", scope="story", search="Nemesis", language="zh-CN")
            ambiguous = one(SCENE)
            assert ambiguous["status"] == "ambiguous" and not ambiguous["canStage"]
            # The real generic Save contract carries a read-only evidence row
            # and the separately admitted native reset action, not a bool switch.
            probe_source = source.read_bytes()
            target.write_bytes(original_target)
            begin(state, contract=True)
            page = send("query", domain="investigate", query=SCENE, language="en", limit=100)
            rows = {row["id"]: row for row in page["rows"]}
            evidence = rows["investigate:" + SCENE]
            action = rows["dialogueReset:" + SCENE]
            assert evidence["hasDetail"] and not evidence["editable"] and evidence["operations"] == []
            assert evidence["value"] is None and evidence["displayValue"] == "Recorded"
            assert action["rowAction"] == {"title": "Reset scene", "operation": "set", "value": False}
            for language, phrase in (("en", "My father has returned"), ("zh-CN", "我的父亲回来了")):
                detail_row = send("detail", entryId=evidence["id"], language=language)["row"]
                assert detail_row["id"] == evidence["id"] and detail_row["baselineGeneration"] == own["baselineGeneration"]
                texts = [record["text"] for record in detail_row["content"]]
                assert phrase in texts and any("TrueEndingFinale01" in value for value in texts)
            original = source.read_bytes()
            send("stage", ok=False, entryId=evidence["id"], operation="set", value=False)
            send("stage", ok=False, entryId=action["id"], operation="set", value=True)
            assert send("review")["count"] == 0
            assert send("stage", entryId=action["id"], operation="set", value=False)["count"] >= 1
            assert send("apply")["verified"] and source.read_bytes() == original
            assert SCENE not in read_save(target).roots[0]["GameState"]["TextLinesRecord"]
            begin(state, contract=True)
            declare("f" * 64)
            page = send("query", domain="investigate", query=SCENE, language="en", limit=100)
            assert evidence["id"] in [row["id"] for row in page["rows"]]
            assert action["id"] not in [row["id"] for row in page["rows"]]
            send("stage", ok=False, entryId=action["id"], operation="set", value=False)
            assert send("review")["count"] == 0
            declare(checksum)
            send("close")
            source.write_bytes(probe_source)
        launch_fixture([worker, manifest, "investigation-evidence"], journey="hades2.investigation_evidence",
                       env=probe_environment(manifest), provisional=True, check=True)
        print("hades2_swift_investigation_authored_bilingual_conditions_physical_authority_and_page_bounds_ok", flush=True)
