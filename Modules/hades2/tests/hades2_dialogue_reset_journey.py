"""Verified dialogue reset: authored owners, exact edits and read-only refusals."""
from copy import deepcopy
from hashlib import sha256
import json
from pathlib import Path
from tempfile import TemporaryDirectory

from fixtures.hades2_journey_setup import stage
from fixtures.hades2_save import journey_roots, lua_roots, save_bytes
from hades2_raw_corpus import _check_lua_edit, literal_lz4, unpack_lz4
from headless_worker import WorkerSession


SCENE = "HecatePostTrueEnding01"
RESET = "dialogueReset:" + SCENE
OWNERS = ("TextLinesRecord", "HubTextLinesRecord", "TextLinesChoiceRecord")


MISSING = object()


def repeat(field, other=MISSING):
    def duplicate(table):
        return [*table.items(), (field, table[field] if other is MISSING else other)]
    return duplicate


# The luabins format preserves duplicate keys, including two equivalent numeric
# keys. A convenient dict-only fixture would silently normalize those cases.
OWNER_CASES = {
    "gift-not-table": ("giftHistory", ("GameState", "GiftTextLinesOrderRecord", "Hecate"), "not a table"),
    "gift-owner-not-table": ("companionMissing", ("GameState", "GiftTextLinesOrderRecord"), "not a table"),
    "gift-nontext": ("giftHistory", ("GameState", "GiftTextLinesOrderRecord", "Hecate"), {1.0: 3.0}),
    "gift-repeat-index": ("giftHistory", ("GameState", "GiftTextLinesOrderRecord", "Hecate"),
                          [(1.0, "Other"), (1, "Again")]),
    "gift-repeat-character": ("giftHistory", ("GameState", "GiftTextLinesOrderRecord"), repeat("Hecate")),
    "choice-missing": ("companionMissing", ("GameState", "TextLinesChoiceRecord"), MISSING),
    "choice-not-table": ("companionMissing", ("GameState", "TextLinesChoiceRecord"), "not a table"),
    "choice-wrong-type": ("linkedHistory", ("GameState", "TextLinesChoiceRecord", SCENE), {}),
    "primary-repeat-scene": ("ambiguousOwner", ("GameState", "TextLinesRecord"), repeat(SCENE)),
    "choice-repeat-owner": ("ambiguousOwner", ("GameState",), repeat("TextLinesChoiceRecord")),
    "choice-repeat-owner-different": ("ambiguousOwner", ("GameState",), repeat("TextLinesChoiceRecord", {SCENE: "Other choice"})),
    "run-repeat-play": ("ambiguousOwner", ("CurrentRun", "TextLinesRecord"), repeat(SCENE)),
    "run-repeat-play-different": ("ambiguousOwner", ("CurrentRun", "TextLinesRecord"), repeat(SCENE, False)),
    "run-repeat-hub": ("ambiguousOwner", ("CurrentRun", "HubTextLinesRecord"), repeat(SCENE)),
    "run-repeat-choice": ("ambiguousOwner", ("CurrentRun", "TextLinesChoiceRecord"), repeat(SCENE)),
    "run-repeat-choice-different": ("ambiguousOwner", ("CurrentRun", "TextLinesChoiceRecord"), repeat(SCENE, "Other choice")),
    "room-repeat-play": ("ambiguousOwner", ("CurrentRun", "CurrentRoom", "TextLinesRecord"), repeat(SCENE)),
    "run-repeat-owner": ("ambiguousOwner", ("CurrentRun",), repeat("TextLinesRecord")),
    "run-repeat-owner-different": ("ambiguousOwner", ("CurrentRun",), repeat("TextLinesRecord", {SCENE: False})),
    "room-repeat-owner": ("ambiguousOwner", ("CurrentRun", "CurrentRoom"), repeat("TextLinesRecord")),
    "room-repeat-owner-different": ("ambiguousOwner", ("CurrentRun", "CurrentRoom"), repeat("TextLinesRecord", {SCENE: False})),
    "run-not-table": ("currentRun", ("CurrentRun", "TextLinesRecord"), "malformed"),
    "run-choice-wrong-type": ("linkedHistory", ("CurrentRun", "TextLinesChoiceRecord", SCENE), {}),
    "room-not-table": ("currentRun", ("CurrentRun", "CurrentRoom", "TextLinesRecord"), "malformed"),
}


def fixture(variant):
    roots = journey_roots(10, "fixed-source", records=True)
    state, run = roots[0]["GameState"], roots[0]["CurrentRun"]
    state["TextLinesRecord"]["UnverifiedScene"] = True  # A physical observation is not a reset authority.
    run["HubTextLinesRecord"] = {SCENE: True, "Keep": False}
    run["TextLinesChoiceRecord"] = {SCENE: "Run choice", "Keep": "Exact choice"}
    run["CurrentRoom"] = {"TextLinesRecord": {SCENE: True, "Keep": True}, "Opaque": "keep"}
    if variant == "gift":
        state["GiftTextLinesOrderRecord"]["Hecate"][2.0] = SCENE
    elif variant == "missing":
        del state["GiftTextLinesOrderRecord"]
    elif variant == "duplicate":
        state["TextLinesChoiceRecord"] = [(SCENE, "one"), (SCENE, "two")]
    elif variant == "wrong-type":
        run["CurrentRoom"]["TextLinesRecord"][SCENE] = 1.0
    elif variant in OWNER_CASES:
        _, path, replacement = OWNER_CASES[variant]
        container = roots[0]
        for part in path[:-1]:
            container = container[part]
        key = path[-1]
        if replacement is MISSING:
            del container[key]
        else:
            container[key] = replacement(container[key]) if callable(replacement) else replacement
    return roots


def exercise(worker):
    refusals = {
        "unknown": "notResettable", "unknown-no-source": "notResettable", "no-source": "invalid_request",
        "gift": "giftLinked", "missing": "companionMissing", "duplicate": "ambiguousOwner",
        "not-in-verified-list": "notResettable",
        "wrong-type": "linkedHistory", "changed-hash": "invalid_request", **{k: v[0] for k, v in OWNER_CASES.items()},
    }
    for variant in ("verified", *refusals):
        with TemporaryDirectory(prefix="mgt-dialogue-reset-") as directory:
            base = Path(directory).resolve()
            stage(base, "record", Path(__file__).resolve().parents[1])
            source, target = (base / "saves" / name for name in ("Profile1.sav", "Profile2.sav"))
            roots = fixture(variant)
            original = save_bytes(roots)
            source.write_bytes(original)
            untouched = target.read_bytes()
            manifest = base / "module.json"
            argv = [worker, manifest, "--game", "hades2"]
            with WorkerSession(argv, home=base / "home", manifest=manifest) as session:
                def send(name, *, ok=True, **params):
                    reply = session.send(dict(id=str(len(session.steps)), command="save_editor_" + name, params=params))
                    assert reply["ok"] is ok, (variant, name, reply)
                    return reply["result" if ok else "error"]

                def scope(result):
                    return {k: result[k] for k in ("workspaceId", "baselineGeneration")}

                chosen_target = {"rootId": "main", "relativePath": target.name}
                own = scope(send("open", source={"rootId": "main", "relativePath": source.name}, target=chosen_target))
                scene = "UnverifiedScene" if variant.startswith("unknown") else SCENE
                operation = "dialogueReset:" + scene
                if variant == "changed-hash":
                    (base / "native-game/Contents/Resources/Content/Scripts/StoryResetData.lua").write_bytes(b"-- changed\n")
                if variant == "not-in-verified-list":
                    # The digest matches the captured file, but the generated catalog still contains an older scene.
                    observed = (f'Other = {{ TextLines = {{ "{SCENE}" }} }}\nStoryResetData = {{'
                                f'TextLines = {{ "HecatePostEpilogue01", -- "{SCENE}"\n }}, Other = {{ "{SCENE}" }} }}').encode()
                    (base / "native-game/Contents/Resources/Content/Scripts/StoryResetData.lua").write_bytes(observed)
                    resource, = [r for r in json.loads(manifest.read_bytes())["appResources"]
                                 if r["source"] == "@supportedBuild/installed_source_hashes.json"]
                    declaration = base / resource["destination"]
                    hashes = json.loads(declaration.read_bytes())
                    hashes["owners"]["storyReset"]["files"]["StoryResetData.lua"] = sha256(observed).hexdigest()
                    declaration.write_text(json.dumps(hashes))
                if variant in ("unknown-no-source", "no-source"):
                    (base / "native-game/Contents/Resources/Content/Scripts/StoryResetData.lua").unlink()
                def visible():
                    page = send("query", **own, domain="entities", search=scene, scope="all", language="en")
                    return {row["id"]: row for group in page["entities"] for row in group["items"]}

                if variant != "verified":
                    assert operation not in visible(), variant
                    refusal = send("stage", **own, entryId=operation, operation="set", value=False, ok=False)
                    assert refusal["code"] == refusals[variant], (variant, refusal)
                    assert send("review", **own)["count"] == 0
                    if variant in {"unknown", "unknown-no-source"}:
                        investigation = send("query", **own, domain="investigate", search=scene, language="en")
                        row, = [r for r in investigation["items"] if r["rawId"] == scene]
                        reason = "notResettable" if variant == "unknown" else "sourceUnavailable"
                        assert row["status"] == "recorded" and not row["canStage"] and not row["stageID"]
                        assert row["blockReasonCode"] == reason, (variant, row)
                    elif variant not in {"no-source", "changed-hash"}:
                        investigation = send("query", **own, domain="investigate", search=SCENE, language="en")
                        row, = [r for r in investigation["items"] if r["rawId"] == SCENE]
                        assert not row["canStage"] and not row["stageID"]
                        assert row["sourceStatus"] == "available"
                        assert row["blockReasonCode"] == refusals[variant], (variant, row)
                        send("stage", **own, entryId="resource:MetaCurrency", operation="set", value=22)
                        send("stage", **own, entryId=operation, operation="set", value=False, ok=False)
                        kept = send("review", **own)["actions"]
                        assert [item["id"] for item in kept] == ["resource:MetaCurrency"], variant
                    assert source.read_bytes() == original and target.read_bytes() == untouched
                    continue

                assert visible()[RESET]["hostName"] == "A resettable scene"
                def evidence(owner):
                    rows = send("query", **owner, domain="investigate", search=SCENE, language="en")["items"]
                    return next(row for row in rows if row["rawId"] == SCENE)
                query = evidence(own)
                assert (query["sourceStatus"], query["status"], query["canStage"], query["stageID"]) == (
                    "available", "recorded", True, RESET)
                expected_effects = {
                    "linked:dialogue:" + SCENE: "Earlier choice",
                    "linked:dialogue:CurrentRun.TextLinesRecord:" + SCENE: True,
                    "linked:dialogue:CurrentRun.HubTextLinesRecord:" + SCENE: True,
                    "linked:dialogue:CurrentRun.TextLinesChoiceRecord:" + SCENE: "Run choice",
                    "linked:dialogue:CurrentRun.CurrentRoom.TextLinesRecord:" + SCENE: True,
                }
                def stage_reset():
                    return send("stage", **own, entryId=RESET, operation="set", value=False, language="en")
                review = stage_reset()
                action, = review["actions"]
                assert (action["entryId"], action["before"], action["after"]) == (RESET, True, False)
                assert (review["actionCount"], review["effectCount"], review["physicalChangeCount"]) == (1, 5, 6)
                assert {x["id"]: x["before"] for x in action["effects"]} == expected_effects
                assert all(x["operation"] == "unset" and x["after"] is None for x in action["effects"])
                assert {x["id"] for x in review["changes"]} == {RESET, *expected_effects}
                send("stage", **own, entryId="resource:MetaCurrency", operation="set", value=22)
                refused = send("stage", **own, entryId="dialogueReset:UnverifiedScene", operation="set", value=False, ok=False)
                assert refused["code"] == "notResettable"
                assert {row["id"] for row in send("review", **own)["actions"]} == {RESET, "resource:MetaCurrency"}
                assert send("cancel", **own)["count"] == 0
                assert source.read_bytes() == original and target.read_bytes() == untouched
                stage_reset()
                # Explicit playback writes to the same physical owner cannot silently replace the reset.
                send("stage", **own, entryId="dialogue:" + SCENE, operation="set", value=False, ok=False)
                assert send("review", **own)["actionCount"] == 1
                receipt = send("apply", **own)
                assert receipt["verified"] and not receipt["runtimeReloaded"]
                assert source.read_bytes() == original
                checkpoint = base / "data/saves/snapshots" / receipt["previousSnapshotId"] / "files/main/Profile2.sav"
                assert checkpoint.read_bytes() == untouched
                expected = deepcopy(roots)
                state, run = expected[0]["GameState"], expected[0]["CurrentRun"]
                del state["TextLinesRecord"][SCENE], state["TextLinesChoiceRecord"][SCENE]
                for key in OWNERS:
                    del run[key][SCENE]
                del run["CurrentRoom"]["TextLinesRecord"][SCENE]
                lua = lua_roots(expected)
                header = save_bytes(expected)[8:-(4 + len(literal_lz4(lua)))]
                _check_lua_edit(target.read_bytes(), header, lua, decompress=unpack_lz4)
                again = scope(send("open", source=chosen_target))
                detail = evidence(again)
                assert detail["status"] == "notRecorded" and not detail["canStage"] and not detail["stageID"]
    print(f"hades2_dialogue_reset_five_companions_exact_bytes_and_{len(refusals)}_refusals_ok", flush=True)
