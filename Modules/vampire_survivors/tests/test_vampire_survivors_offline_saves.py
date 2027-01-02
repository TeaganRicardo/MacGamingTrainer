# mgt-test: both
"""Real-format Vampire Survivors SaveData & SaveData2 offline editor & Core Save recovery tests."""

import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

MODULE = Path(__file__).resolve().parents[1]
ROOT = MODULE.parents[1]
sys.path[:0] = [str(MODULE / "tests"), str(ROOT / "tests"), str(ROOT / "Tools")]

from fixture_worker_build import build_fixture_worker  # noqa: E402
from portable_worker_fixture import INLINE_BYTES, _decode_reply, _encode_request  # noqa: E402
from test_vampire_survivors_workbench import stage_emitted_pack  # noqa: E402


def stage_hermetic_save_pack(root: Path, worker: Path) -> tuple[Path, Path]:
    """Use a synthetic non-running targetApplication in the temp fixture manifest so
    stopped-only Save Editor unit tests stay hermetic even if the real game is open."""
    binary, pack_manifest = stage_emitted_pack(root, worker)
    manifest = json.loads(pack_manifest.read_text(encoding="utf-8"))
    manifest["targetApplication"] = {
        "bundleIdentifier": "com.poncle.VampireSurvivors.OfflineFixture",
        "processName": "Vampire Survivors OfflineFixture",
        "executableName": "Vampire Survivors OfflineFixture",
    }
    pack_manifest.write_text(json.dumps(manifest, indent=2), encoding="utf-8")
    return binary, pack_manifest

REMOTE_REL = "Library/Application Support/Steam/userdata/10001/1794680/remote"


def with_valid_checksum(raw_template: str) -> bytes:
    """Populate the exact Vampire Survivors SHA-256 checksum over empty-checksum UTF-8 JSON."""
    assert '"checksum":""' in raw_template
    digest = hashlib.sha256(raw_template.encode("utf-8")).hexdigest()
    return raw_template.replace('"checksum":""', f'"checksum":"{digest}"', 1).encode("utf-8")


def verify_checksum(data: bytes) -> None:
    text = data.decode("utf-8")
    m = re.search(r'"checksum":"([0-9a-f]{64})"', text)
    assert m, f"Missing 64-hex SHA-256 checksum in save: {text[:240]}"
    stripped = text[:m.start(1)] + text[m.end(1):]
    expected = hashlib.sha256(stripped.encode("utf-8")).hexdigest()
    assert m.group(1) == expected, (m.group(1), expected)


def make_save_data() -> bytes:
    template = (
        '{"Coins":1234.0,"LifetimeCoins":5000.0,"TotalCoins":5000.0,"AdventureStars":7.0,'
        '"SelectedMaxWeapons":6,"AlwaysQuickTreasureAnim":false,"CheatCodeUsed":false,'
        '"BoughtPowerups":["POWER","POWER","ARMOR"],'
        '"EggData":{"PEPPINO":{"maxHp":10.0,"total":42.0},"ANTONIO":{"total":5.0}},'
        '"UnlockedCharacters":["ANTONIO","PEPPINO"],"BoughtCharacters":["ANTONIO"],'
        '"UnlockedStages":["FOREST"],"UnlockedHypers":[],"UnlockedArcanas":["4"],'
        '"UnlockedWeapons":["WHIP"],"CollectedWeapons":["WHIP"],"CollectedItems":[],'
        '"Secrets":["SECRET_TEST"],"Achievements":["DO_NOT_TOUCH"],'
        '"OpaqueFutureField":{"nested":[1,2,3],"note":"preserve verbatim"},'
        '"checksum":""}'
    )
    return with_valid_checksum(template)


def make_fresh_save_data2() -> bytes:
    # Matches real fresh Steam SaveData2 shape where EggData contains a scalar total.
    template = (
        '{"Coins":0.0,"LifetimeCoins":0.0,"TotalCoins":0.0,"AdventureStars":0.0,'
        '"SelectedMaxWeapons":6,"AlwaysQuickTreasureAnim":false,"CheatCodeUsed":false,'
        '"BoughtPowerups":[],"EggData":{"total":0.0},'
        '"UnlockedCharacters":["ANTONIO"],"BoughtCharacters":["ANTONIO"],'
        '"UnlockedStages":["FOREST"],"UnlockedHypers":[],"UnlockedArcanas":[],'
        '"UnlockedWeapons":[],"CollectedWeapons":[],"CollectedItems":[],"Secrets":[],'
        '"checksum":""}'
    )
    return with_valid_checksum(template)


def main() -> None:
    with tempfile.TemporaryDirectory(prefix="mgt-vs-saves-") as temp:
        root = Path(temp)
        worker = root / "worker"
        build_fixture_worker(ROOT, MODULE.name, worker, optimize=False)
        binary, pack_manifest = stage_hermetic_save_pack(root, worker)

        home = root / "home"
        remote = home / REMOTE_REL
        remote.mkdir(parents=True)
        save1 = remote / "SaveData"
        save2 = remote / "SaveData2"
        original1 = make_save_data()
        original2 = make_fresh_save_data2()
        verify_checksum(original1)
        verify_checksum(original2)
        save1.write_bytes(original1)
        save2.write_bytes(original2)

        rel1 = "10001/1794680/remote/SaveData"
        rel2 = "10001/1794680/remote/SaveData2"
        key1 = {"rootId": "steam", "relativePath": rel1}
        key2 = {"rootId": "steam", "relativePath": rel2}

        session = root / "ipc-session"
        session.mkdir()
        (session / "session.json").write_text(
            json.dumps({"version": 1, "inlineBytes": INLINE_BYTES, "hostPID": os.getpid()}),
            encoding="utf-8",
        )
        env = dict(
            os.environ,
            HOME=str(home),
            CFFIXED_USER_HOME=str(home),
            MGT_JSONL_SESSION_V1=str(session),
            MGT_WORKER_LOCALIZATION_FILES=json.dumps([
                str(MODULE / "presentation/Localization/vampire_survivors.en.json"),
                str(MODULE / "presentation/Localization/vampire_survivors.zh-CN.json"),
            ]),
        )
        proc = subprocess.Popen(
            [str(binary), str(pack_manifest), "--game", "vampire_survivors"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            env=env,
        )
        try:
            def send(req_id: str, cmd: str, params: dict | None = None) -> dict:
                req = {"id": req_id, "command": cmd, "params": params or {}}
                assert proc.stdin and proc.stdout
                proc.stdin.write(_encode_request(session, req) + b"\n")
                proc.stdin.flush()
                line = proc.stdout.readline()
                assert line, f"Worker exited early on {req_id}"
                return _decode_reply(session, line)

            def apply(req_id: str, workspace: dict) -> dict | None:
                """Apply to SaveData. Only macOS can tell that the game is closed, so elsewhere
                the Worker must refuse and leave the file alone."""
                before = save1.read_bytes()
                reply = send(req_id, "save_editor_apply", {**workspace, "expectedTarget": key1})
                if sys.platform == "linux":
                    assert not reply["ok"] and reply["error"]["code"] == "target_unidentified", reply
                    assert save1.read_bytes() == before
                    return None
                assert reply["ok"], reply
                verify_checksum(save1.read_bytes())
                return reply["result"]

            # 1. Inventory must discover both files without guessing a default.
            inv = send("inv", "save_editor_inventory", {"language": "en"})
            assert inv["ok"], inv
            sources = inv["result"]["sources"]
            assert {row["relativePath"] for row in sources} == {rel1, rel2}, sources
            assert inv["result"].get("defaultSource") is None

            # 2. Open SaveData (versioned contract=1), query all 5 domains in EN & zh-CN, stage 5 edits.
            r_open = send("o1", "save_editor_open", {"contract": 1, "source": key1, "language": "en"})
            assert r_open["ok"], r_open
            ws_id = r_open["result"]["workspaceId"]
            gen = r_open["result"]["baselineGeneration"]

            r_target = send("t1", "save_editor_target", {
                "workspaceId": ws_id, "baselineGeneration": gen, "target": key1,
            })
            assert r_target["ok"], r_target

            q_cur_en = send("q_cur_en", "save_editor_query", {"workspaceId": ws_id, "domain": "currencies", "language": "en"})
            q_cur_zh = send("q_cur_zh", "save_editor_query", {"workspaceId": ws_id, "domain": "currencies", "language": "zh-CN"})
            q_pu = send("q_pu", "save_editor_query", {"workspaceId": ws_id, "domain": "powerups", "language": "en"})
            q_egg = send("q_egg", "save_editor_query", {"workspaceId": ws_id, "domain": "eggs", "language": "en"})
            q_prog = send("q_prog", "save_editor_query", {"workspaceId": ws_id, "domain": "progression", "language": "en"})
            q_opt = send("q_opt", "save_editor_query", {"workspaceId": ws_id, "domain": "options", "language": "en"})
            for name, reply in [("cur_en", q_cur_en), ("cur_zh", q_cur_zh), ("pu", q_pu), ("egg", q_egg), ("prog", q_prog), ("opt", q_opt)]:
                assert reply["ok"], (name, reply)

            cur_en = {row["id"]: row for row in q_cur_en["result"]["rows"]}
            cur_zh = {row["id"]: row for row in q_cur_zh["result"]["rows"]}
            assert cur_en["coins"]["displayValue"] == "1234"
            assert cur_en["adventureStars"]["displayValue"] == "7"
            assert cur_zh["adventureStars"]["name"] == "冒险星"

            pu_entries = {row["id"]: row for row in q_pu["result"]["rows"]}
            assert pu_entries["powerup:POWER"]["displayValue"] == "2/5"

            egg_entries = {row["id"]: row for row in q_egg["result"]["rows"]}
            assert egg_entries["egg:PEPPINO"]["displayValue"] == "42"

            prog_entries = {row["id"]: row for row in q_prog["result"]["rows"]}
            assert prog_entries["unlockedCharactersCount"]["displayValue"] == "2"
            assert prog_entries["unlockedCharactersCount"]["editable"] is False

            # Stage 5 edits across currencies, powerups, eggs, and options.
            for idx, (entry_id, value) in enumerate([
                ("coins", 98765),
                ("adventureStars", 25),
                ("powerup:POWER", 5),
                ("egg:PEPPINO", 1000),
                ("alwaysQuickTreasureAnim", True),
            ], start=1):
                r_stage = send(f"s{idx}", "save_editor_stage", {
                    "workspaceId": ws_id,
                    "baselineGeneration": gen,
                    "entryId": entry_id,
                    "operation": "set",
                    "value": value,
                })
                assert r_stage["ok"], (entry_id, r_stage)

            r_rev = send("rev", "save_editor_review", {"workspaceId": ws_id, "language": "en"})
            assert r_rev["ok"] and r_rev["result"]["count"] == 5, r_rev
            # Preview MUST NOT write to disk.
            assert save1.read_bytes() == original1

            # Apply changes only the staged values and leaves the sibling alone.
            receipt = apply("apply", {"workspaceId": ws_id, "baselineGeneration": gen})
            assert save2.read_bytes() == original2
            assert send("close1", "save_editor_close", {"workspaceId": ws_id})["ok"]
            if receipt:
                assert receipt["verified"] is True
                assert receipt.get("hot") is False and receipt["runtimeReloaded"] is False
                snap_id = receipt["previousSnapshotId"]
                assert snap_id, receipt

                parsed = json.loads(save1.read_bytes().decode("utf-8"))
                assert int(parsed["Coins"]) == 98765
                assert int(parsed["AdventureStars"]) == 25
                assert parsed["BoughtPowerups"].count("POWER") == 5
                assert parsed["BoughtPowerups"].count("ARMOR") == 1
                assert int(parsed["EggData"]["PEPPINO"]["total"]) == 1000
                assert parsed["AlwaysQuickTreasureAnim"] is True
                assert parsed["Achievements"] == ["DO_NOT_TOUCH"]
                assert parsed["OpaqueFutureField"] == {"nested": [1, 2, 3], "note": "preserve verbatim"}

                # Core Save restores the exact original SaveData bytes.
                r_restore = send("restore", "core.save.restore", {"snapshotId": snap_id, "preserveCurrent": True})
                assert r_restore["ok"], r_restore
                assert save1.read_bytes() == original1

            # A backup row says what its saves hold. One that cannot be read is only left out.
            save1.write_bytes(original1.replace(b'"Coins":1234.0', b'"Coins":9999.0'))
            for taken, lines in ((save1.read_bytes(), ["SaveData2: Coins 0, Bought Characters 1"]),
                                 (original1, ["SaveData: Coins 1,234, Bought Characters 1", "SaveData2: Coins 0, Bought Characters 1"])):
                save1.write_bytes(taken)
                before = {row["id"] for row in send(f"before{len(lines)}", "core.save.list")["result"]["snapshots"]}
                backup_response = send(f"backup{len(lines)}", "core.save.backup")
                backup_error = backup_response.get("error")
                backup_category = ((backup_error.get("code"), backup_error.get("presentation"))
                                   if isinstance(backup_error, dict) else None)
                assert backup_response["ok"], f"Synthetic backup error category: {backup_category!r}"
                row = next(row for row in send(f"after{len(lines)}", "core.save.list")["result"]["snapshots"] if row["id"] not in before)
                assert row["valid"] and not row["namingWarning"] and row["fileCount"] == 2, row
                assert row["localizedPresentation"]["en"]["details"] == lines, row

            # Fresh SaveData2 (scalar EggData={"total":0.0}) opens cleanly!
            r_open2 = send("o2", "save_editor_open", {"contract": 1, "source": key2, "language": "en"})
            assert r_open2["ok"], r_open2
            assert send("close2", "save_editor_close", {"workspaceId": r_open2["result"]["workspaceId"]})["ok"]

            # Corrupted checksum save is refused cleanly without mutating disk!
            unsigned = re.sub(rb'"checksum":"[0-9a-f]{64}"', b'"checksum":""', original1)
            corrupt = original1.replace(b'"Coins":1234.0', b'"Coins":9999.0')
            save1.write_bytes(corrupt)
            r_corrupt = send("o_bad", "save_editor_open", {"contract": 1, "source": key1, "language": "en"})
            assert not r_corrupt["ok"], r_corrupt
            assert save1.read_bytes() == corrupt

            # So is one with no checksum at all.
            save1.write_bytes(unsigned)
            assert not send("o_none", "save_editor_open", {"contract": 1, "source": key1, "language": "en"})["ok"]
            assert save1.read_bytes() == unsigned

            # What the editor cannot represent stays exactly as it is.
            unusual = with_valid_checksum(unsigned.decode().replace('"TotalCoins":5000.0', '"TotalCoins":1e300')
                                          .replace('["POWER","POWER","ARMOR"]', '["POWER",7]')
                                          .replace('"AdventureStars":7.0', '"AdventureStars":-0.5')
                                          .replace('"LifetimeCoins":5000.0', '"LifetimeCoins":9007199254740993')
                                          .replace('"SelectedMaxWeapons":6', '"SelectedMaxWeapons":6.5')
                                          .replace('"total":5.0', '"total":-1e300'))
            save1.write_bytes(unusual)
            r_odd = send("o_odd", "save_editor_open", {"contract": 1, "source": key1, "language": "en"})
            assert r_odd["ok"], r_odd
            odd = {"workspaceId": r_odd["result"]["workspaceId"], "baselineGeneration": r_odd["result"]["baselineGeneration"]}
            assert send("t_odd", "save_editor_target", {**odd, "target": key1})["ok"]
            rows = send("q_odd", "save_editor_query", {"workspaceId": odd["workspaceId"], "language": "en"})
            assert rows["ok"], rows
            shown = {row["id"] for row in rows["result"]["rows"]}
            assert "coins" in shown and not shown & {
                "totalCoins", "lifetimeCoins", "adventureStars", "selectedMaxWeapons", "egg:ANTONIO", "powerup:POWER",
            }, shown
            assert send("s_odd", "save_editor_stage", {**odd, "entryId": "coins", "operation": "set", "value": 1})["ok"]
            apply("a_odd", odd)
            changed = save1.read_bytes()
            for kept in (b'"TotalCoins":1e300', b'"BoughtPowerups":["POWER",7]', b'"ANTONIO":{"total":-1e300}',
                         b'"AdventureStars":-0.5', b'"LifetimeCoins":9007199254740993', b'"SelectedMaxWeapons":6.5'):
                assert kept in changed, kept
            assert send("c_odd", "save_editor_close", {"workspaceId": odd["workspaceId"]})["ok"]

            # A decimal is shown as it is, the whole number beside it is another
            # value, and one the player did not change keeps its own bytes.
            exact = with_valid_checksum(unsigned.decode().replace('"Coins":1234.0', '"Coins":12.5')
                                        .replace('"TotalCoins":5000.0', '"TotalCoins":0.30000000000000004')
                                        .replace('"LifetimeCoins":5000.0', '"LifetimeCoins":1.50')
                                        .replace('"total":42.0', '"total":41.75'))
            save1.write_bytes(exact)
            r_dec = send("o_dec", "save_editor_open", {"contract": 1, "source": key1, "language": "en"})
            assert r_dec["ok"], r_dec
            dec = {"workspaceId": r_dec["result"]["workspaceId"], "baselineGeneration": r_dec["result"]["baselineGeneration"]}
            assert send("t_dec", "save_editor_target", {**dec, "target": key1})["ok"]
            rows = send("q_dec", "save_editor_query", {"workspaceId": dec["workspaceId"], "language": "en"})
            assert rows["ok"], rows
            by_id = {row["id"]: row for row in rows["result"]["rows"]}
            for entry_id, value in {"coins": 12.5, "totalCoins": 0.30000000000000004, "lifetimeCoins": 1.5,
                                    "egg:PEPPINO": 41.75}.items():
                row = by_id[entry_id]
                assert (row["valueType"], row["value"], row["displayValue"]) == ("number", value, str(value)), row
            for index, (entry_id, value) in enumerate([("coins", 12), ("lifetimeCoins", 1.5), ("egg:PEPPINO", 42.25)]):
                reply = send(f"s_dec{index}", "save_editor_stage",
                             {**dec, "entryId": entry_id, "operation": "set", "value": value})
                assert reply["ok"], (entry_id, reply)
            for index, (entry_id, value) in enumerate([("selectedMaxWeapons", 6.5), ("coins", -1), ("egg:PEPPINO", 1e12)]):
                assert not send(f"r_dec{index}", "save_editor_stage",
                                {**dec, "entryId": entry_id, "operation": "set", "value": value})["ok"], entry_id
            if apply("a_dec", dec):
                changed = save1.read_bytes()
                for kept in (b'"Coins":12.0,', b'"LifetimeCoins":1.50,', b'"TotalCoins":0.30000000000000004,', b'"total":42.25}'):
                    assert kept in changed, kept
        finally:
            if proc.stdin:
                proc.stdin.close()
            try:
                proc.wait(timeout=10)
            except subprocess.TimeoutExpired:
                proc.terminate()
                proc.wait(timeout=5)
        assert not list(session.glob("payload-*.json"))

    print("vampire_survivors_offline_saves_ok")


if __name__ == "__main__":
    main()
