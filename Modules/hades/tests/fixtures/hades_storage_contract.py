"""Independent #1527 replay with prebuilt Host, normal and interruption workers.

Run with -I -S. Only the literal SGB1 writer from hades_save is needed;
its Python Save service and comparison helpers are deliberately not used.
"""

import ctypes
from hashlib import sha256
import json
import os
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile
import zlib

sys.path.insert(0, str(Path(__file__).resolve().parent))
from hades_save import Entries, RawNumber, build_save, container, lua, sized  # noqa: E402


def request(label, command, **params):
    return {"id": label, "command": command, "params": params}


def exchange(home, host, worker, manifest, *batch):
    inputs, output = home / "requests", home / "replies"
    inputs.write_text(json.dumps(batch))
    output.unlink(missing_ok=True)
    subprocess.run([host, worker, manifest, inputs, output], cwd=home, check=True, timeout=25,
                   env=dict(HOME=str(home), CFFIXED_USER_HOME=str(home), PATH=os.defpath, TMPDIR=str(home)))
    rows = json.loads(output.read_bytes())["replies"]
    assert [r["id"] for r in rows] == [r["id"] for r in batch]
    assert all(row["gameID"] == "hades" for row in rows)
    return rows


def incompatible(home, host, worker, manifest, prefs):
    # Only observe a uniquely named, inert copy of this fixture's own Host.
    selector = json.loads(Path(manifest).read_bytes())["targetApplication"]
    name = selector["processName"]
    assert name.startswith("mgt") and Path(name).name == name
    launcher = home / "Hades/Game.macOS.app/Contents/MacOS" / name
    launcher.parent.mkdir(parents=True)
    shutil.copy2(host, launcher)
    before = prefs.read_bytes()
    read = request("read", "status")
    passive, active, replay = exchange(home, launcher, worker, manifest, request("observe", "observe_status"), read, read)
    assert replay == active and prefs.read_bytes() == before
    for row in (passive, active):
        assert row["ok"] and row["result"]["status"] == "incompatible"
        assert not row["result"]["connected"]
        speed = row["result"]["features"]["gameSpeed"]
        assert speed["desired"] == 2.5 and speed["actual"] is None and speed["active"] is None
    assert passive["result"]["pid"] == active["result"]["pid"] > 0


def profiles(home, host, worker, manifest):
    data = home / "Library/Application Support/MacGamingTrainer/hades"
    prefs = data / "preferences.json"
    folder = data / "profiles"
    folder.mkdir(parents=True)
    chord = {"keyCode": 18, "keyLabel": "1", "modifiers": 6144}
    legacy = dict(invincibility=True, moneyNoDecrease=True, rerollsNoDecrease=False, fullGodGauge=False,
                  damageMultiplier=2, moveSpeedMultiplier=3, attackSpeedMultiplier=4, dashBonus=5)
    older = dict(schemaVersion=1, features=legacy, shortcuts={"moneyNoDecrease": chord},
                 name="旧版", gameID="hades", updatedAt="2026-12-12")
    newer = dict(older, name="Future", schemaVersion=99, opaque=2**67)
    v2 = dict(legacy, fullHealth=True, infiniteAmmo=False, forceRerolls=False, incomingDamageMultiplier=1,
              boonRarityEnabled=True, boonRarityTarget="Rare", gameSpeed=1.25, healthLock=None,
              moneyLock=None, rerollsLock=0)
    v3 = dict(v2)
    for old, current in (("fullHealth", "infiniteHealth"), ("moneyNoDecrease", "infiniteMoney"),
                         ("rerollsNoDecrease", "infiniteRerolls"), ("forceRerolls", "forceEnableRerolls")):
        v3[current] = v3.pop(old)
    v4 = dict(v3, boonForceLegendary=True, boonForceDuo=False)
    v5 = dict(v4, fishingChance=0, chaosGateChance=12.5)
    v6 = dict(v5, moneyMultiplierEnabled=False, resourceMultiplierEnabled=False,
              moneyMultiplier=2, resourceMultiplier=2, resourceLocks={})
    v7 = dict(v6, autoFishing=True, freezeTightDeadline=False)
    v8 = dict(v7, dodgeBonus=2.5, dashIntervalMultiplier=0.5)
    v9 = dict(v8, criticalBonus=8, enemyProjectileSpeedMultiplier=0.75, enemyHealthMultiplier=1.25)
    intermediate = [dict(older, name=f"v{i}", schemaVersion=i, features=fields)
                    for i, fields in enumerate((v2, v3, v4, v5, v6, v7, v8, v9), start=2)]
    records = {folder / (sha256(record["name"].encode()).hexdigest() + ".json"): json.dumps(record).encode()
               for record in (older, newer, *intermediate)}
    for path, content in records.items():
        path.write_bytes(content)

    migrated = exchange(home, host, worker, manifest,
                        *(request(row["name"], "load_profile", name=row["name"]) for row in intermediate))
    for version, reply in enumerate(migrated, start=2):
        result = reply["result"]
        assert result["features"]["infiniteHealth"] is True and result["features"]["gameSpeed"]["desired"] == 1.25
        assert result["rerollsLock"] == 0 and result["boonRarityTarget"] == "Rare"
        assert result["boonForceLegendary"] is (version >= 4) and result["resourceLocks"] == {}
        assert (result["fishingChance"], result["chaosGateChance"]) == ((0, 12.5) if version >= 5 else (None, None))
        assert result["features"]["autoFishing"] is (version >= 7) and result["features"]["freezeTightDeadline"] is False
        assert result["features"]["dodgeBonus"] == (2.5 if version >= 8 else 0)
        assert result["features"]["dashIntervalMultiplier"] == (0.5 if version >= 8 else 1)
        assert result["features"]["criticalBonus"] == (8 if version >= 9 else 0)
        assert result["features"]["enemyProjectileSpeedMultiplier"] == (0.75 if version >= 9 else 1)
        assert result["features"]["enemyHealthMultiplier"] == (1.25 if version >= 9 else 1)
        for feature in ("attackHitboxMultiplier", "specialHitboxMultiplier", "castDurationMultiplier"):
            assert result["features"][feature] == 1

    loaded, saved, off, *refused = exchange(
        home, host, worker, manifest,
        request("load", "load_profile", name="旧版"),
        request("save", "save_profile", name="副本", shortcuts={"infiniteMoney": chord}),
        request("off", "disable_all"),
        *(request(action, action, name="Future") for action in ("load_profile", "save_profile", "delete_profile")),
    )
    assert loaded["result"]["shortcuts"] == {"infiniteMoney": chord}
    assert loaded["result"]["features"]["infiniteMoney"] is True
    assert saved["ok"] and off["ok"]
    assert all(row["error"]["code"] == "profile_unsupported_schema" for row in refused)
    assert all(path.read_bytes() == content for path, content in records.items())
    assert json.loads(prefs.read_bytes())["features"]["infiniteMoney"] is False

    # Durable intent lives on disk, not in the prior worker's reply cache.
    copied, = exchange(home, host, worker, manifest, request("load", "load_profile", name="副本"))
    assert copied["result"]["shortcuts"] == {"infiniteMoney": chord}
    current = json.loads(prefs.read_bytes())
    assert current["schemaVersion"] == 10
    assert current["features"]["infiniteMoney"] is True and "moneyNoDecrease" not in current["features"]
    assert current["features"]["dashBonus"] == 5 and current["features"]["resourceLocks"] == {}
    current["features"]["gameSpeed"] = 2.5
    prefs.write_text(json.dumps(current))
    incompatible(home, host, worker, manifest, prefs)
    future = b'{"schemaVersion":99,"unrelated":18446744073709551617}'
    prefs.write_bytes(future)
    result, = exchange(home, host, worker, manifest, request("load", "load_profile", name="旧版"))
    assert result["error"]["code"] == "preferences_unsupported_schema" and prefs.read_bytes() == future


def check_document(raw, expected):
    # Compare the physical luabins independently of the worker's choice of LZ4 encoding.
    header = container(b"", compressed=b"")[8:-4]  # Exclude the empty block length.
    assert raw[:4] == b"SGB1" and raw[8:8 + len(header)] == header
    assert struct.unpack_from("<I", raw, 4)[0] == zlib.adler32(raw[8:])
    block = raw[12 + len(header):]
    assert struct.unpack_from("<I", raw, 8 + len(header))[0] == len(block)
    decode = ctypes.CDLL("/usr/lib/libcompression.dylib").compression_decode_buffer
    decode.argtypes = [ctypes.c_void_p, ctypes.c_size_t, ctypes.c_void_p, ctypes.c_size_t,
                       ctypes.c_void_p, ctypes.c_int]
    decode.restype = ctypes.c_size_t
    result = ctypes.create_string_buffer(len(expected) + 1)
    size = decode(result, len(result), block, len(block), None, 0x101)  # COMPRESSION_LZ4_RAW
    assert size == len(expected) and result.raw[:size] == expected


def saves(home, host, worker, manifest):
    folder = home / "saves"
    folder.mkdir(parents=True)
    target = {"rootId": "main", "relativePath": "Profile2.sav"}
    untouched = [("duplicate", RawNumber("010000000000f07f")), ("duplicate", -0.0)]
    state = {"GameState": Entries([("removed", 1), ("Resources", {"MetaPoints": 12}), *untouched])}
    extra = (b"\x80", False, None)
    original = build_save(state=state, extra=extra)
    initial = {"Profile1.sav": original, "Profile2.sav": build_save(111),
               "Profile1_Temp.sav": build_save(33), "Profile2.v.sav": b"validator",
               "Profile2.ctrls": b"bindings", "Profile2.sjson": b"settings",
               "activeProfile": b"SGB1" + sized("Profile1"), "Hades.log": b"not a save"}
    newer = {"Profile1.sav": build_save(222), "Profile2.sav": build_save(333),
             "activeProfile": b"SGB1" + sized("Profile2")}
    for name, data in initial.items():
        (folder / name).write_bytes(data)
    for name, data in newer.items():
        (home / ("new-" + name)).write_bytes(data)

    def read(path):
        return {file.name: file.read_bytes() for file in path.iterdir()}

    def edit(label, op, **params):
        return request(label, "save_editor_" + op, workspaceId="$open", baselineGeneration="$open", **params)

    start = request("open", "save_editor_open", target=target)
    fail = edit("interrupt", "apply")
    retry = edit("retry", "apply")
    rows = exchange(
        home, host, worker, manifest, start,
        edit("remove", "stage", entryId="p:$open:0/1/0", operation="unset"),
        edit("balance", "stage", entryId="resource:MetaPoints", operation="set", value={"luaType": "number", "value": 47}),
        edit("before", "review"), fail, fail, edit("after", "review"), retry, retry,
        request("list", "core.save.list"),
    )
    assert rows[4] == rows[5] and rows[7] == rows[8]
    assert rows[4]["error"]["code"] == "restore_failed"
    assert rows[3]["result"]["count"] == 2 and rows[3]["result"] == rows[6]["result"]
    before = {**initial, **newer}
    assert read(home / "rolled-back") == before
    applied = rows[7]["result"]
    assert applied["applied"] and applied["verified"] and applied["hot"] and not applied["runtimeReloaded"]
    assert applied["sourceSHA256"] == sha256(original).hexdigest()
    assert applied["baselineGeneration"] != rows[0]["result"]["baselineGeneration"]
    inventory = rows[-1]["result"]
    assert len(inventory["snapshots"]) == 2 and not inventory["recoveryPaths"]
    candidate = (home / "attempt.sav").read_bytes()
    assert read(folder) == {**before, "Profile2.sav": candidate}
    assert sha256(candidate).hexdigest() == applied["installedSHA256"]
    wanted = {"GameState": Entries([("Resources", {"MetaPoints": 47}), *untouched])}
    check_document(candidate, bytes([1 + len(extra)]) + b"".join(lua(node) for node in (wanted, *extra)))

    restore = request("restore", "core.save.restore", snapshotId=applied["previousSnapshotId"], preserveCurrent=True)
    restored, reopened = exchange(home, host, worker, manifest, restore, start)
    assert restored["result"]["operation"]["restored"] and read(folder) == before
    assert reopened["result"]["sourceSHA256"] == sha256(newer["Profile2.sav"]).hexdigest()

    # A broken checksum must surface the actual localized error, not a source-code match.
    damaged = bytearray(newer["Profile2.sav"])
    damaged[4] ^= 1
    (folder / "Profile2.sav").write_bytes(damaged)
    invalid, = exchange(home, host, worker, manifest, request("invalid", "save_editor_open", source=target))
    error = invalid["error"]
    assert error["code"] == "save_editor_invalid"
    assert error["presentation"] == "hades.saveEditor.error.checksumMismatch"
    localization = Path(__file__).resolve().parents[2] / "frontend/Presentation/Localization"
    for lang, expected in (("en", "This Hades save file failed checksum verification."),
                           ("zh-CN", "此 Hades 存档文件的校验和不匹配。")):
        strings = json.loads((localization / f"hades.{lang}.json").read_bytes())["entries"]
        assert strings[error["presentation"]] == expected
    assert read(folder) == {**before, "Profile2.sav": damaged}


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        base = Path(directory).resolve()
        profiles(base / "profiles", *sys.argv[1:4])
        saves(base / "saves", sys.argv[1], *sys.argv[4:6])
        print("Hades independent incompatible status, profiles, structural Save, rollback, retry, restore and errors passed")
