"""Check shipped Hades workspace owner identity and ordinary/Advanced boundaries."""

from hashlib import sha256
from pathlib import Path
import struct
import sys
import tempfile

from hades_save import Entries, build_save, check_edited_save, container, root_state, roots, sized
from hades_save_evidence import typed_counter, verified_checkpoint

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools"))
from generate_hades_save_catalog import extract_scenes

SOURCE = {"rootId": "main", "relativePath": "Profile1.sav"}
TARGET = {"rootId": "main", "relativePath": "Profile2.sav"}


def occurrence(fixture, *keys):
    """Name a physical occurrence by the order in which this fixture writes it."""
    steps = ["0"]
    for key in keys:
        if isinstance(fixture, list):
            index = key - 1
            fixture = fixture[index]
        else:
            index = list(fixture).index(key)
            fixture = fixture[key]
        steps.append(str(2 * index + 1))
    return "p:$open:" + "/".join(steps)


def check_scope(saves, snapshots, request, run):
    def opened():
        return request("open", "save_editor_open", source=SOURCE, target=TARGET)

    def edit(label, command, **params):
        return request(label, "save_editor_" + command, workspaceId="$open", baselineGeneration="$open", **params)

    def query(label, domain, **params):
        return edit(label, "query", domain=domain, **params)

    def stage(label, key, value):
        wire = {"luaType": "string", "value": value} if isinstance(value, str) else typed_counter(value)
        return edit(label, "stage", entryId=key, operation="set", value=wire)

    def read(*batch):
        return {reply["id"]: reply for reply in run(opened(), *batch)}

    def result(receipts, label):
        assert receipts[label]["ok"], (label, receipts[label])
        return receipts[label]["result"]

    def identifier(receipts, path):
        return path.replace("$open", result(receipts, "open")["baselineGeneration"])

    def check_written(receipts, native, raw, previous, changes):
        applied = result(receipts, "apply")
        assert applied["applied"] and applied["verified"] and applied["changeCount"] == changes
        assert applied["sourceSHA256"] == sha256(raw).hexdigest()
        assert (saves / SOURCE["relativePath"]).read_bytes() == raw
        check_edited_save(saves / TARGET["relativePath"], roots(native))
        backup = verified_checkpoint(snapshots, applied["previousSnapshotId"])
        assert (backup / "main" / TARGET["relativePath"]).read_bytes() == previous

    def prepare(native):
        raw, previous = build_save(state=native), build_save(923)
        (saves / SOURCE["relativePath"]).write_bytes(raw)
        (saves / TARGET["relativePath"]).write_bytes(previous)
        return raw, previous

    native = root_state()
    raw, previous = prepare(native)
    nyx = occurrence(native, "TextLinesRecord", "NyxFirstMeeting")
    chair = occurrence(native, "GameState", "Cosmetics", "Cosmetic_ThanatosChair")
    chapter = occurrence(native, "CodexStatus", "ChthonicGods")
    quests = (
        ("FirstClear", "Is There No Escape?", "无处可逃了吗？"),
        ("MeetOlympians", "Distant Relatives", "遥远的亲人们"),
        ("SkellyTrueDeath_B", "Eternal Rest", "永恒的安息"),
    )
    changes = (
        (("TextLinesRecord", "NyxFirstMeeting"), False),
        (("CodexStatus", "ChthonicGods", "NPC_Nyx_01", "Amount"), 9),
        (("GameState", "Cosmetics", "Cosmetic_DrapesRed"), False),
        (("GameState", "LastAwardTrait"), "DirectionalArmorTrait"),
        (("CurrentRun", "GameplayTime"), 140),
    )
    receipts = read(
        query("narrative-en", "narrative", language="en", limit=200),
        query("narrative-zh-CN", "narrative", language="zh-CN", limit=200),
        query("english-in-zh", "narrative", language="zh-CN", query="Such setbacks are inevitable"),
        query("chinese-in-en", "narrative", language="en", query="不要绝望"),
        query("requirements", "narrative", query="RequiredMaxCompletedRuns"),
        query("chair", "narrative", language="zh-CN", query="Chair, Deathlike"),
        *(query(f"quest-{i}-{lang}-{index}", "narrative", language=lang, query=title)
          for i, (_, en, cn) in enumerate(quests) for lang in ("en", "zh-CN") for index, title in enumerate((en, cn))),
        query("equipment", "equipment", limit=200), query("statistics", "statistics", limit=200),
        *(stage(f"edit-{i}", occurrence(native, *path), value) for i, (path, value) in enumerate(changes)),
        edit("apply", "apply"),
    )
    en = {r["id"]: r for r in result(receipts, "narrative-en")["rows"]}
    zh = {r["id"]: r for r in result(receipts, "narrative-zh-CN")["rows"]}
    nyx_id = identifier(receipts, nyx)
    nyx_row = en[nyx_id]
    assert nyx_row["owner"] == "Nyx" and nyx_row["typedValue"] == typed_counter(True)
    assert nyx_row["content"][0]["speaker"] == "Nyx"
    assert nyx_row["content"][0]["text"].startswith("Do not despair, child.")
    assert nyx_row["content"][1]["speaker"] == "Zagreus"
    chinese = result(receipts, "english-in-zh")["rows"]
    assert {r["id"] for r in chinese} == {nyx_id}
    assert chinese[0]["content"][0]["speaker"] == "倪克斯"
    assert chinese[0]["content"][0]["text"].startswith("不要绝望，孩子")
    assert nyx_id in {r["id"] for r in result(receipts, "chinese-in-en")["rows"]}
    assert not result(receipts, "requirements")["rows"]
    for i, (key, english, chinese_title) in enumerate(quests):
        owner = "prophecy:" + key
        matching_owners = {owner, "prophecy:SkellyTrueDeath"} if key == "SkellyTrueDeath_B" else {owner}
        for lang, rows, title, status in (("en", en, english, "Status"), ("zh-CN", zh, chinese_title, "进度")):
            # The native editor presents status and viewed as fields of a
            # prophecy. A shared title must not fold distinct native IDs.
            row = rows["prophecyStatus:" + key]
            assert (row["name"], row["owner"], row["ownerId"]) == (status, title, owner)
            for index in range(2):
                found = result(receipts, f"quest-{i}-{lang}-{index}")["rows"]
                assert {r["ownerId"] for r in found} == matching_owners
                assert {r["id"] for r in found if r["ownerId"] == owner} == {
                    "prophecyStatus:" + key, "prophecyViewed:" + key,
                }
    chair_id = identifier(receipts, chair)
    assert en[chair_id]["name"] == "Chair, Deathlike"
    assert next(r for r in result(receipts, "chair")["rows"] if r["id"] == chair_id)["name"] == "死亡风格座椅"
    chapter_id = identifier(receipts, chapter)
    assert en[chapter_id]["name"] == "Chthonic Gods" and zh[chapter_id]["name"] == "冥府诸神"
    for label, owners in (
        ("equipment", [("GameState", "LastAwardTrait"), ("GameState", "LastAssistTrait")]),
        ("statistics", [("GameState", "RoomCountCache"), ("CurrentRun", "GameplayTime")]),
    ):
        assert {identifier(receipts, occurrence(native, *path)) for path in owners} <= {
            r["id"] for r in result(receipts, label)["rows"]
        }
    for path, value in changes:
        node = native
        for key in path[:-1]:
            node = node[key]
        node[path[-1]] = value
    check_written(receipts, native, raw, previous, len(changes))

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
    raw, previous = prepare(native)
    passive = ("DefaultQuestItem", "DefaultCosmeticItem", "GiftRack")
    debug_skin = occurrence(native, "GameState", "Cosmetics", "Cosmetic_UISkinBlood")
    receipts = read(
        *(query(f"{domain}-{key}", domain, query=key) for key in passive for domain in ("narrative", "advanced")),
        query("narrative", "narrative", limit=200), edit("debug-skin", "detail", entryId=debug_skin),
        query("gift-nyx", "relationships", query="倪克斯", language="en", limit=200),
        query("gift-first-owner", "relationships", query="Nyx", limit=1),
    )
    for key in passive:
        assert not result(receipts, f"narrative-{key}")["rows"]
        assert result(receipts, f"advanced-{key}")["rows"]
    assert identifier(receipts, debug_skin) not in {r["id"] for r in result(receipts, "narrative")["rows"]}
    assert result(receipts, "debug-skin")["row"]["editable"]
    gift_owner = identifier(receipts, occurrence(native, "GameState", "Gift"))
    rows = result(receipts, "gift-nyx")["rows"]
    assert all(r["owner"] == "Nyx" for r in rows)
    for owner in (gift_owner + "/1", gift_owner + "/3"):
        gift_rows = [r for r in rows if r["ownerId"] == owner]
        assert any(r["id"] == owner and r["hasChildren"] for r in gift_rows)
        assert any(r["name"] == "Gift progress" for r in gift_rows)
    page = result(receipts, "gift-first-owner")
    owner = page["rows"][0]["ownerId"]
    assert {r["id"] for r in page["rows"]} == {r["id"] for r in rows if r["ownerId"] == owner}
    assert page["nextOffset"] == page["offset"] + page["limit"]
    assert (saves / SOURCE["relativePath"]).read_bytes() == raw
    assert (saves / TARGET["relativePath"]).read_bytes() == previous

    with tempfile.TemporaryDirectory(prefix="mgt-hades-visible-dialogue-") as folder:
        native_text = Path(folder) / "NPCData.lua"
        native_text.write_text('''UnitSetData.NPCs = { NPC_Nyx_01 = { InteractTextLineSets = {
            VisibleScene = { RequiredTextLines = { { Text = "invisible prerequisite" } },
                EndVoiceLines = { { Text = "invisible callback metadata" } },
                { Cue = "/VO/Nyx_1", Text = "Visible English", Speaker = "NPC_Nyx_01",
                  Choices = { { Text = "Visible choice", Speaker = "CharProtag" } } } }
        } } }''')
        text = {lang: {"NPC_Nyx_01": {"DisplayName": nyx_name}, "PlayerUnit": {"DisplayName": zagreus},
                       "Nyx_1": {"DisplayName": "可见中文"}}
                for lang, nyx_name, zagreus in (("en", "Nyx", "Zagreus"), ("zh-CN", "倪克斯", "扎格列欧斯"))}
        extracted = extract_scenes([native_text], text)["VisibleScene"]["content"]
        assert extracted["en"] == [{"speaker": "Nyx", "text": "Visible English"},
                                   {"speaker": "Zagreus", "text": "Visible choice"}]
        assert extracted["zh-CN"][0] == {"speaker": "倪克斯", "text": "可见中文"}
        assert "invisible" not in str(extracted)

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
    hero["UnknownKeys"] = Entries([(True, 1), (Entries([("key", 2)]), 3)])
    raw, previous = prepare(native)
    unresolved = [
        ("CurrentRun", "Hero", "UnknownFutureField"), ("CurrentRun", "Hero", "UnknownFutureField", "Health"),
        ("CurrentRun", "Hero", "Traits", 1, "UnknownTraitField"), ("CurrentRun", "RoomHistory"),
        ("CurrentRun", "RoomHistory", 1, "Name"), ("CurrentRun", "UnknownRunField", "GameplayTime"),
        ("GameState", "Gift", "NPC_Nyx_01", "UnknownGiftField", "Value"),
        ("GameState", "RunHistory", 1, "RoomHistory"), ("GameState", "RoomCountCache", "UnknownRoomField"),
    ]
    paths = [occurrence(native, *path) for path in unresolved]
    health = occurrence(native, "CurrentRun", "Hero", "Health")
    domains = ("equipment", "relationships", "statistics", "history")
    receipts = read(
        *(query(f"{domain}-{lang}-{term}", domain, language=lang, query=term, limit=200)
          for domain in domains for lang in ("en", "zh-CN") for term in ("", "Unknown", "RoomHistory")),
        query("hero", "equipment", parentId=occurrence(native, "CurrentRun", "Hero")),
        query("unresolved-parent", "history", parentId=paths[3]),
        query("invalid-parent", "history", parentId=2),
        query("scalar-parent", "equipment", parentId=health),
        query("cross-domain-parent", "narrative", parentId=occurrence(native, "CurrentRun", "Hero")),
        query("advanced-unknown", "advanced", query="UnknownFutureField", limit=200),
        query("advanced-room", "advanced", parentId=paths[3]), edit("unknown-health", "detail", entryId=paths[1]),
        stage("edit-unknown", paths[1], 13), stage("edit-room", paths[4], "RoomPreRun"),
        stage("edit-health", health, 41), edit("review", "review"), edit("apply", "apply"),
    )
    hidden = {identifier(receipts, path) for path in paths}
    for domain in domains:
        for lang in ("en", "zh-CN"):
            assert not hidden.intersection(r["id"] for r in result(receipts, f"{domain}-{lang}-")["rows"])
            for term in ("Unknown", "RoomHistory"):
                assert not result(receipts, f"{domain}-{lang}-{term}")["rows"]
    hero_rows = {r["id"]: r for r in result(receipts, "hero")["rows"]}
    assert hero_rows[identifier(receipts, health)]["name"] == "Life" and not hidden.intersection(hero_rows)
    room = occurrence(native, "GameState", "RoomCountCache", "RoomOpening")
    assert identifier(receipts, room) in {r["id"] for r in result(receipts, "statistics-en-")["rows"]}
    unavailable = receipts["unresolved-parent"]
    assert not unavailable["ok"] and unavailable["error"]["code"] == "save_editor_invalid"
    assert unavailable["error"]["presentation"] == "hades.saveEditor.error.requiresAdvanced", unavailable
    for label in ("invalid-parent", "scalar-parent", "cross-domain-parent"):
        failure = receipts[label]
        assert not failure["ok"] and failure["error"]["presentation"] == "hades.saveEditor.error.invalidQuery", failure
    assert identifier(receipts, paths[1]) in {r["id"] for r in result(receipts, "advanced-unknown")["rows"]}
    unknown = result(receipts, "unknown-health")["row"]
    assert unknown["editable"] and unknown["typedValue"] == typed_counter(7) and unknown["warning"]
    assert any(r["hasChildren"] for r in result(receipts, "advanced-room")["rows"])
    review = result(receipts, "review")["actions"]
    assert {r["id"] for r in review} == {identifier(receipts, path) for path in (paths[1], paths[4], health)}
    assert all(r["typedValue"] for r in review)
    hero["UnknownFutureField"]["Health"] = 13
    current["RoomHistory"][0]["Name"] = "RoomPreRun"
    hero["Health"] = 41
    check_written(receipts, native, raw, previous, 3)
    print("Hades Swift Save: installed bilingual owner identity, hidden metadata and Advanced physical edits verified")


def check_workspace_edges(saves, snapshots, request, run):
    source = saves / SOURCE["relativePath"]
    target = saves / TARGET["relativePath"]
    native = root_state()
    unknown = native["GameState"]["UnknownFutureField"]
    unknown["Precise"] = 1.0
    original, previous = build_save(state=native), build_save(923)
    source.write_bytes(original)
    target.write_bytes(previous)
    target.chmod(0o600)
    precise = occurrence(native, "GameState", "UnknownFutureField", "Precise")
    physical_balance = occurrence(native, "GameState", "Resources", "MetaPoints")
    next_value = 1.0000000000000002

    def opened(label):
        return request(label, "save_editor_open", source=SOURCE, target=TARGET)

    def edit(label, command, workspace="open", **params):
        ref = "$" + workspace
        return request(label, "save_editor_" + command, workspaceId=ref, baselineGeneration=ref, **params)

    def stage(label, workspace, entry, value):
        return edit(label, "stage", workspace, entryId=entry, operation="set", value=typed_counter(value))

    def result(reply):
        assert reply["ok"], reply
        return reply["result"]

    opened_reply, staged, installed = map(result, run(
        opened("open"), stage("stage", "open", precise, next_value),
        edit("apply", "apply", draftEntryIds=["resource:Gems", physical_balance, precise]),
        stopped=True,
    ))
    action, = staged["actions"]
    assert (action["before"], action["after"], action["effects"]) == ("1", "1.0000000000000002", [])
    assert action["owner"] and action["group"] and "set" in action["operations"]
    assert installed["applied"] and installed["verified"] and not installed["hot"] and not installed["runtimeReloaded"]
    assert installed["changeCount"] == 1 and installed["continuousDraftEntryIds"] == ["resource:Gems"]
    assert installed["baselineGeneration"] != opened_reply["baselineGeneration"]
    assert installed["sourceSHA256"] == sha256(original).hexdigest()
    assert source.read_bytes() == original and (target.stat().st_mode & 0o777) == 0o600
    unknown["Precise"] = next_value
    check_edited_save(target, roots(native))
    backup = verified_checkpoint(snapshots, installed["previousSnapshotId"])
    assert (backup / "main" / TARGET["relativePath"]).read_bytes() == previous
    print("Hades Swift Save: one-ULP physical change and mixed-draft generation continuity verified")

    current = target.read_bytes()
    inventory = sorted(snapshots.iterdir())
    workspaces = [f"open-{i}" for i in range(8)]
    batch = [
        *(item for i, ws in enumerate(workspaces)
          for item in (opened(ws), stage(f"dirty-{i}", ws, "resource:MetaPoints", 30 + i))),
        opened("full"),
        *(edit(f"retained-{i}", "review", ws) for i, ws in enumerate(workspaces)),
        edit("released", "close", workspaces[0]), opened("new"),
        edit("closed", "review", workspaces[0]), edit("new-review", "review", "new"),
    ]
    replies = {reply["id"]: reply for reply in run(*batch, stopped=True)}
    ids = {result(replies[ws])["workspaceId"] for ws in workspaces}
    assert len(ids) == 8
    full = replies["full"]
    assert not full["ok"] and full["error"]["code"] == "workspace_limit", full
    assert full["error"]["presentation"] == "host.save.error.workspaceLimit"
    for i in range(8):
        dirty = result(replies[f"dirty-{i}"])
        assert dirty == result(replies[f"retained-{i}"])
        assert dirty["count"] == 1 and dirty["actions"][0]["after"] == str(30 + i)
    assert result(replies["released"]) == {"closed": True}
    active = result(replies["new"])["workspaceId"]
    assert active not in ids and result(replies["new-review"])["count"] == 0
    for expired in (replies["closed"], run(
        request("restart", "save_editor_review", workspaceId=active), stopped=True,
    )[0]):
        assert not expired["ok"] and expired["error"]["presentation"] == "host.save.error.workspaceExpired", expired
    assert source.read_bytes() == original and target.read_bytes() == current
    assert sorted(snapshots.iterdir()) == inventory
    print("Hades Swift Save: all eight dirty workspaces retained, explicit close frees capacity, restart clears sessions")


def check_mixed_workspace(saves, snapshots, request, run):
    native = root_state()
    game = native["GameState"]
    before, previous = build_save(state=native), build_save(901, "independent-destination")
    source, target = saves / SOURCE["relativePath"], saves / TARGET["relativePath"]
    source.write_bytes(before)
    target.write_bytes(previous)
    support = saves.parent / "Library/Application Support"
    other_saves = support / "Supergiant Games/Hades II"
    other_snapshots = support / "MacGamingTrainer/hades2/saves/snapshots"
    other_saves.mkdir(parents=True)
    other_snapshots.mkdir(parents=True)
    # Hades must not interpret or replace any of the other module's files.
    other_files = {name: b"other-game:" + name.encode() for name in (
        "Profile1.sav", "Profile2.sav", "Profile1_Temp.sav", "Profile1.v.sav", "Profile1.sjson", "activeProfile",
    )}
    for name, content in other_files.items():
        (other_saves / name).write_bytes(content)

    marker = "combined-workspace"
    balance, mirror, rank = "resource:MetaPoints", "mirror:1", "aspectRank:SwordWeapon:2"

    def edit(label, command, **params):
        return request(label, "save_editor_" + command, workspaceId="$open", baselineGeneration="$open", **params)

    def stage(label, entry, value):
        wire = {"luaType": "string", "value": value} if isinstance(value, str) else typed_counter(value)
        return edit(label, "stage", entryId=entry, operation="set", value=wire)

    physical = (
        ("statistics", ("GameState", "TimesCleared"), 50),
        ("completed", ("GameState", "CompletedRunsCache"), 6),
        ("gift", ("GameState", "Gift", "NPC_Nyx_01", "Value"), 4),
        ("dialogue", ("TextLinesRecord", "NyxFirstMeeting"), False),
        ("unknown", ("GameState", "UnknownFutureField", "Marker"), marker),
    )
    old_stage = stage("balance-18", balance, 18)
    sequence = run(
        request("open", "save_editor_open", source=SOURCE, target=TARGET),
        stage("balance-20", balance, 20), stage("balance-25", balance, 25),
        edit("unstage", "unstage", entryId=balance), old_stage,
        stage("mirror", mirror, True), stage("rank", rank, 3),
        edit("before-refusal", "review"),
        stage("locked-selector", "aspectSelection:SwordWeapon", 4),
        edit("after-refusal", "review"),
        *(stage(label, occurrence(native, *path), value) for label, path, value in physical),
        edit("before-overlap", "review"), stage("overlap", "h:completed_runs", 99),
        edit("after-overlap", "review"), edit("apply", "apply"), old_stage,
        request("after-replay", "save_editor_review", workspaceId="$open"),
    )
    old_reply, replay = [row for row in sequence if row["id"] == old_stage["id"]]
    assert old_reply == replay
    replies = {row["id"]: row for row in sequence}

    def result(label):
        reply = replies[label]
        assert reply["ok"], reply
        return reply["result"]

    balance_action, = result("balance-25")["actions"]
    assert balance_action["id"] == balance and balance_action["after"] == "25" and result("unstage")["count"] == 0
    assert len(next(a for a in result("mirror")["actions"] if a["id"] == mirror)["effects"]) == 2
    assert len(next(a for a in result("rank")["actions"] if a["id"] == rank)["effects"]) == 3
    assert not replies["locked-selector"]["ok"] and result("before-refusal") == result("after-refusal")
    conflict = replies["overlap"]
    assert not conflict["ok"] and conflict["error"]["presentation"] == "hades.saveEditor.error.headerConflict"
    assert result("before-overlap") == result("after-overlap")
    assert result("after-overlap")["count"] == len(physical) + 3
    applied = result("apply")
    assert applied["verified"] and applied["hot"] and not applied["runtimeReloaded"]
    assert applied["changeCount"] == len(physical) + 3 and applied["sourceSHA256"] == sha256(before).hexdigest()
    generation = result("open")["baselineGeneration"]
    assert result("balance-18")["baselineGeneration"] == generation != applied["baselineGeneration"]
    current = result("after-replay")
    assert current["count"] == 0 and current["actions"] == []
    assert current["baselineGeneration"] == applied["baselineGeneration"]

    game["Resources"]["MetaPoints"] = 18
    game["MetaUpgradesUnlocked"] = dict.fromkeys(("BackstabMetaUpgrade", "FirstStrikeMetaUpgrade"), True)
    game["WeaponUnlocks"]["SwordWeapon"] = {2: 3}
    game["LastWeaponUpgradeData"]["SwordWeapon"] = {"Index": 2}
    game["LastInteractedWeaponUpgrade"] = {"WeaponName": "SwordWeapon", "ItemIndex": 2}
    for _, path, value in physical:
        node = native
        for key in path[:-1]:
            node = node[key]
        node[path[-1]] = value
    header = bytearray(container(b"", compressed=b"")[8:-4])
    struct.pack_into("<I", header, struct.calcsize("<IQ") + len(sized(b"RoomPreRun\xff")), 6)
    check_edited_save(target, roots(native), header=bytes(header))
    assert source.read_bytes() == before
    backup = verified_checkpoint(snapshots, applied["previousSnapshotId"])
    assert (backup / "main" / TARGET["relativePath"]).read_bytes() == previous
    assert {path.name: path.read_bytes() for path in other_saves.iterdir()} == other_files
    assert not list(other_snapshots.iterdir())
    assert {path.name for path in snapshots.iterdir()} == {applied["previousSnapshotId"]}
    print("Hades Swift Save: mixed install, old stage receipt replay without a new draft, and Hades II isolation")
