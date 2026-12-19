"""Shipped Hades I Save Editor page membership and bilingual results on synthetic saves."""

from base64 import b64decode
import gzip
from hashlib import sha256
import json
import os
from pathlib import Path
import shutil
import tempfile

from hades_save import Entries, build_save, root_state
from hades_save_page_samples import (
    balances_save, duplicate_equipment_state, narrative_save, relationship_index_save, relationships_save, runs_save,
)


def purpose_state():
    native = root_state()
    current = native["CurrentRun"]
    hero = current["Hero"]
    hero["UnknownFutureField"] = {"Health": 7, "Bytes": b"\xff\x00"}
    hero["Traits"] = [{"Name": "AttackMissileTrait", "Rarity": "Rare",
                       "UnknownTraitField": {"RequiredTextLines": ["NyxFirstMeeting"]}}]
    current["RoomHistory"] = [{"Name": "RoomOpening", "Encounter": {"Name": "OpeningEmpty"}}]
    current["UnknownRunField"] = {"GameplayTime": 9}
    native["GameState"]["Gift"]["NPC_Nyx_01"]["UnknownGiftField"] = {"Value": 4}
    native["GameState"]["RunHistory"][0]["RoomHistory"] = [{"Name": "RoomOpening"}]
    native["GameState"]["RoomCountCache"]["UnknownRoomField"] = 5
    # Arbitrary encoded keys also stay Advanced without disrupting ordinary browsing.
    hero["UnknownKeys"] = Entries([(True, 1), (Entries([("key", 2)]), 3)])
    return native


def occurrence(native, *keys):
    """Name a physical occurrence by the key's authored position in the fixture."""
    steps = ["0"]
    for key in keys:
        index = key - 1 if isinstance(native, list) else list(native).index(key)
        native = native[index] if isinstance(native, list) else native[key]
        steps.append(str(2 * index + 1))
    return "p:$generation:" + "/".join(steps)


def query(label, domain, **params):
    return label, {"operation": "query", "params": {"domain": domain, **params}}


def detail(label, entry):
    return label, {"operation": "detail", "params": {"entryId": entry}}


def narrative_pages(read):
    native = root_state()
    quests = (
        ("FirstClear", "Is There No Escape?", "无处可逃了吗？"),
        ("MeetOlympians", "Distant Relatives", "遥远的亲人们"),
        ("SkellyTrueDeath_B", "Eternal Rest", "永恒的安息"),
    )
    generation, replies = read(
        native,
        query("en", "narrative", language="en", limit=200),
        query("zh", "narrative", language="zh-CN", limit=200),
        query("en-in-zh", "narrative", language="zh-CN", query="Such setbacks are inevitable"),
        query("zh-in-en", "narrative", language="en", query="不要绝望"),
        query("requirements", "narrative", query="RequiredMaxCompletedRuns"),
        query("chair", "narrative", language="zh-CN", query="Chair, Deathlike"),
        *(query(f"quest-{i}-{lang}-{j}", "narrative", language=lang, query=title)
          for i, (_, en, zh) in enumerate(quests) for lang in ("en", "zh-CN") for j, title in enumerate((en, zh))),
        query("equipment", "equipment", limit=200),
        query("statistics", "statistics", limit=200),
    )
    def ident(*path):
        return occurrence(native, *path).replace("$generation", generation)

    en, zh = ({row["id"]: row for row in replies[lang]["rows"]} for lang in ("en", "zh"))
    nyx_id = ident("TextLinesRecord", "NyxFirstMeeting")
    nyx = en[nyx_id]
    assert nyx["owner"] == "Nyx" and nyx["typedValue"] == {"luaType": "boolean", "value": True}
    assert [line["speaker"] for line in nyx["content"][:2]] == ["Nyx", "Zagreus"]
    assert nyx["content"][0]["text"].startswith("Do not despair, child.")
    chinese, = replies["en-in-zh"]["rows"]
    assert chinese["id"] == nyx_id and chinese["content"][0]["speaker"] == "倪克斯"
    assert chinese["content"][0]["text"].startswith("不要绝望，孩子")
    assert nyx_id in {row["id"] for row in replies["zh-in-en"]["rows"]}
    assert not replies["requirements"]["rows"]

    # The Swift page groups Status and Viewed under a native prophecy, not
    # a legacy physical QuestStatus row. Identical titles remain distinct owners.
    for i, (key, english, chinese_title) in enumerate(quests):
        owner = "prophecy:" + key
        expected_owners = {owner, "prophecy:SkellyTrueDeath"} if key == "SkellyTrueDeath_B" else {owner}
        for lang, rows, status, title in (("en", en, "Status", english), ("zh-CN", zh, "进度", chinese_title)):
            row = rows["prophecyStatus:" + key]
            assert (row["name"], row["owner"], row["ownerId"]) == (status, title, owner)
            for j in range(2):
                found = replies[f"quest-{i}-{lang}-{j}"]["rows"]
                assert {r["ownerId"] for r in found} == expected_owners
                assert {r["id"] for r in found if r["ownerId"] == owner} == {
                    "prophecyStatus:" + key, "prophecyViewed:" + key,
                }
    chair = ident("GameState", "Cosmetics", "Cosmetic_ThanatosChair")
    assert en[chair]["name"] == "Chair, Deathlike"
    assert next(row for row in replies["chair"]["rows"] if row["id"] == chair)["name"] == "死亡风格座椅"
    chapter = ident("CodexStatus", "ChthonicGods")
    assert en[chapter]["name"] == "Chthonic Gods" and zh[chapter]["name"] == "冥府诸神"
    for label, paths in (
        ("equipment", [("GameState", "LastAwardTrait"), ("GameState", "LastAssistTrait")]),
        ("statistics", [("GameState", "RoomCountCache"), ("CurrentRun", "GameplayTime")]),
    ):
        assert {ident(*path) for path in paths} <= {row["id"] for row in replies[label]["rows"]}
    print("hades_save_readonly_bilingual_narrative_ok")


def grouped_pages(read):
    native = root_state()
    game = native["GameState"]
    game["QuestStatus"]["DefaultQuestItem"] = "Unlocked"
    for key in ("DefaultCosmeticItem", "GiftRack", "Cosmetic_UISkinBlood"):
        game["Cosmetics"][key] = True
    game["Gift"] = Entries([
        ("NPC_Nyx_01", {"Value": 1, "NewTraits": ["BackstabAlphaStrikeTrait"]}),
        ("NPC_Nyx_01", {"Value": 4, "NewTraits": ["BackstabAlphaStrikeTrait"]}),
        ("NPC_Achilles_01", {"Value": 2, "NewTraits": ["DirectionalArmorTrait"]}),
    ])
    passive = ("DefaultQuestItem", "DefaultCosmeticItem", "GiftRack")
    debug_skin = occurrence(native, "GameState", "Cosmetics", "Cosmetic_UISkinBlood")
    generation, replies = read(
        native,
        *(query(f"{domain}-{key}", domain, query=key) for key in passive for domain in ("narrative", "advanced")),
        query("narrative", "narrative", limit=200), detail("debug-skin", debug_skin),
        query("gift-nyx", "relationships", query="倪克斯", language="en", limit=200),
        query("gift-first-owner", "relationships", query="Nyx", limit=1),
    )
    for key in passive:
        assert not replies[f"narrative-{key}"]["rows"] and replies[f"advanced-{key}"]["rows"]
    assert debug_skin.replace("$generation", generation) not in {r["id"] for r in replies["narrative"]["rows"]}
    assert replies["debug-skin"]["row"]["editable"]
    gift = occurrence(native, "GameState", "Gift").replace("$generation", generation)
    rows = replies["gift-nyx"]["rows"]
    assert all(row["owner"] == "Nyx" for row in rows)
    for owner in (gift + "/1", gift + "/3"):
        entity = [row for row in rows if row["ownerId"] == owner]
        assert any(row["id"] == owner and row["hasChildren"] for row in entity)
        assert any(row["name"] == "Gift progress" for row in entity)
    first = replies["gift-first-owner"]
    owner = first["rows"][0]["ownerId"]
    assert {r["id"] for r in first["rows"]} == {r["id"] for r in rows if r["ownerId"] == owner}
    assert first["nextOffset"] == first["offset"] + first["limit"]
    print("hades_save_readonly_owner_grouping_ok")


def purpose_pages(read):
    native = purpose_state()
    unresolved = [
        ("CurrentRun", "Hero", "UnknownFutureField"),
        ("CurrentRun", "Hero", "UnknownFutureField", "Health"),
        ("CurrentRun", "Hero", "Traits", 1, "UnknownTraitField"),
        ("CurrentRun", "RoomHistory"), ("CurrentRun", "RoomHistory", 1, "Name"),
        ("CurrentRun", "UnknownRunField", "GameplayTime"),
        ("GameState", "Gift", "NPC_Nyx_01", "UnknownGiftField", "Value"),
        ("GameState", "RunHistory", 1, "RoomHistory"),
        ("GameState", "RoomCountCache", "UnknownRoomField"),
    ]
    paths = [occurrence(native, *path) for path in unresolved]
    health = occurrence(native, "CurrentRun", "Hero", "Health")
    room = occurrence(native, "GameState", "RoomCountCache", "RoomOpening")
    domains = ("equipment", "relationships", "statistics", "history")
    generation, replies = read(
        native,
        *(query(f"{domain}-{lang}-{term}", domain, language=lang, query=term, limit=200)
          for domain in domains for lang in ("en", "zh-CN") for term in ("", "Unknown", "RoomHistory")),
        query("hero", "equipment", parentId=occurrence(native, "CurrentRun", "Hero")),
        query("unresolved-parent", "history", parentId=paths[3]),
        query("advanced-unknown", "advanced", query="UnknownFutureField", limit=200),
        query("advanced-room", "advanced", parentId=paths[3]),
        detail("unknown-health", paths[1]),
        refusals=("unresolved-parent",),
    )
    hidden = {path.replace("$generation", generation) for path in paths}
    for domain in domains:
        for lang in ("en", "zh-CN"):
            assert not hidden.intersection(row["id"] for row in replies[f"{domain}-{lang}-"]["rows"])
            for term in ("Unknown", "RoomHistory"):
                assert not replies[f"{domain}-{lang}-{term}"]["rows"]
    hero = {row["id"]: row for row in replies["hero"]["rows"]}
    assert hero[health.replace("$generation", generation)]["name"] == "Life"
    assert not hidden.intersection(hero)
    assert room.replace("$generation", generation) in {row["id"] for row in replies["statistics-en-"]["rows"]}
    assert replies["unresolved-parent"]["code"] == "save_editor_invalid"
    assert paths[1].replace("$generation", generation) in {row["id"] for row in replies["advanced-unknown"]["rows"]}
    unknown = replies["unknown-health"]["row"]
    assert unknown["editable"] and unknown["typedValue"] == {"luaType": "number", "value": 7} and unknown["warning"]
    assert any(row["hasChildren"] for row in replies["advanced-room"]["rows"])
    print("hades_save_readonly_ordinary_advanced_boundaries_ok")


def default_owner_pages(exchange):
    domains = ("all", "resources", "progression", "equipment", "relationships", "narrative", "statistics", "history")
    requests = dict([
        *(query(domain, domain, language="zh-CN") for domain in (*domains, "advanced")),
        query("global", "all", language="en", limit=200),
        query("equipment-all", "equipment", language="en", limit=200),
        query("equipment-first", "equipment", language="en", limit=1),
        query("global-mirror", "all", language="en", query="影子袭击"),
        query("progress-mirror", "progression", language="en", query="影子袭击"),
    ])
    opened = exchange(build_save(), requests)
    assert opened["domains"] == [*domains, "advanced"]
    pages = {label: answer["result"] for label, answer in opened["answers"].items()}
    for domain in (*domains, "advanced"):
        rows = pages[domain]["rows"]
        assert rows, domain
        assert all(row["editable"] and row["ownerId"] and row["groupId"] and "set" in row["operations"]
                   for row in rows), domain

    global_ids = {row["id"] for row in pages["global"]["rows"]}
    assert {"resource:MetaPoints", "mirror:1", "aspectSelection:SwordWeapon"} <= global_ids
    for label in ("global-mirror", "progress-mirror"):
        assert any(row["id"] == "mirror:1" for row in pages[label]["rows"])

    complete = pages["equipment-all"]["rows"]
    sword = next(row for row in complete if row["id"] == "aspectSelection:SwordWeapon")
    assert len(sword["choices"]) == 4
    assert all(set(choice["descriptions"]) == {"en", "zh-CN"} and all(choice["descriptions"].values())
               for choice in sword["choices"])
    first = pages["equipment-first"]
    owner = first["rows"][0]["ownerId"]
    assert first["rows"] == [row for row in complete if row["ownerId"] == owner]
    assert first["nextOffset"] == first["offset"] + first["limit"]
    duplicates = exchange(build_save(state=duplicate_equipment_state()), dict([query("ranks", "equipment")]))
    assert "aspectRank:SwordWeapon:2" not in {
        row["id"] for row in duplicates["answers"]["ranks"]["result"]["rows"]
    }
    print("hades_save_readonly_default_owner_pages_ok")


def _same_receipt_value(actual, expected):
    # JSON has one number type, but Boolean is separate (unlike Python equality).
    if isinstance(actual, bool) or isinstance(expected, bool):
        return actual is expected
    if isinstance(actual, dict) and isinstance(expected, dict):
        return actual.keys() == expected.keys() and all(_same_receipt_value(actual[key], expected[key]) for key in actual)
    if isinstance(actual, list) and isinstance(expected, list):
        return len(actual) == len(expected) and all(_same_receipt_value(left, right) for left, right in zip(actual, expected))
    return actual == expected


def verify_page_case(exchange, name, original, case):
    assert case["queries"].keys() == case["results"].keys()
    envelope = exchange(original, case["queries"])
    generation, workspace = envelope["baselineGeneration"], envelope["workspaceId"]
    for label, answer in envelope["answers"].items():
        assert answer.keys() == {"result"}, (name, label, answer)
        actual = json.dumps(answer["result"]).replace(generation, "$generation").replace(workspace, "$workspace")
        assert _same_receipt_value(json.loads(actual), case["results"][label]), (name, label)
    return envelope


def captured_pages(exchange):
    # Exact original query vectors and all their receipt fields, matched on
    # both the old workspace and current Swift at e0827e1f. Only session IDs vary.
    samples = {
        "balances": balances_save,
        "runs": runs_save,
        "narrative": narrative_save,
        "relationships": relationships_save,
        "relationship-index": relationship_index_save,
    }
    with gzip.open(Path(__file__).with_name("hades_save_readonly_pages.json.gz"), "rt", encoding="utf-8") as stream:
        captured = json.load(stream)
    assert captured.keys() == samples.keys()
    for name, build in samples.items():
        case = captured[name]
        envelope = verify_page_case(exchange, name, build(), case)
        if name == "runs":
            for page in ("stats", "history"):
                ids = [row["id"] for row in envelope["answers"][page]["result"]["rows"]]
                assert ids.count(f"p:{envelope['baselineGeneration']}:0/3/1") == 1
        if name == "relationship-index":
            total = envelope["answers"]["catalog0"]["result"]["total"]
            print(f"Hades Swift Save: {total} complete relationship rows per locale")
    print("hades_save_readonly_balance_history_narrative_and_relationship_receipts_ok")


def equipment_pages(exchange):
    # Inputs are the disposable aspect and expert-Mirror documents produced by
    # the previous fixture writer, never personal saves. The paired Mirror
    # readbacks after Apply remain with the edit/restore test.
    with gzip.open(Path(__file__).with_name("hades_save_readonly_equipment.json.gz"), "rt", encoding="utf-8") as stream:
        cases = json.load(stream)
    for name, case in cases.items():
        envelope = verify_page_case(exchange, name, b64decode(case["syntheticSave"]), case)
        if name == "aspect-empty-equipment":
            assert envelope["answers"]["all"]["result"]["total"] == 30
    print("hades_save_readonly_aspect_and_mirror_receipts_ok")


def exercise(binary):
    from macos_fixture_policy import launch_fixture

    module = Path(__file__).resolve().parents[2]
    with tempfile.TemporaryDirectory(prefix="mgt-hades-readonly-scopes-") as temporary:
        base = Path(temporary)
        saves = base / "saves"
        saves.mkdir()
        manifest = json.loads((module / "module.json").read_bytes())
        manifest["saveManagement"]["roots"][0]["path"] = str(saves)
        (base / "module.json").write_text(json.dumps(manifest))
        (base / "data").mkdir()
        for name in ("catalog.json", "resource_catalog.json", "world_catalog.json", "save_catalog.json"):
            shutil.copyfile(module / "data" / name, base / "data" / name)

        def exchange(original, requests):
            source = saves / "Profile1.sav"
            source.write_bytes(original)
            (base / "scope-queries.json").write_text(json.dumps(requests))
            launch_fixture([binary, base, "readonly-scope"], journey="hades.save_readonly_scope", provisional=True,
                           env=dict(os.environ, HOME=str(base)), check=True)
            envelope = json.loads((base / "scope-replies.json").read_bytes())
            assert envelope["sourceSHA256"] == sha256(original).hexdigest()
            assert list(saves.iterdir()) == [source] and source.read_bytes() == original
            assert envelope["answers"].keys() == requests.keys()
            return envelope

        def read(native, *requests, refusals=()):
            envelope = exchange(build_save(state=native), dict(requests))
            replies = envelope["answers"]
            for label, reply in replies.items():
                assert reply.keys() == ({"error"} if label in refusals else {"result"}), (label, reply)
            return envelope["baselineGeneration"], {
                label: reply["error" if label in refusals else "result"] for label, reply in replies.items()
            }

        for check in (narrative_pages, grouped_pages, purpose_pages):
            check(read)
        default_owner_pages(exchange)
        captured_pages(exchange)
        equipment_pages(exchange)
