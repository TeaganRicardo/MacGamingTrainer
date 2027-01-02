"""Independent Hades profile and preferences storage replay with prebuilt Host and worker."""

from hashlib import sha256
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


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
        for feature in ("attackHitboxMultiplier", "specialHitboxMultiplier", "castDurationMultiplier",
                        "chargeSpeedMultiplier", "castHitboxMultiplier", "dashSpeedMultiplier"):
            assert result["features"][feature] == 1
        assert result["features"]["infiniteCast"] is False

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
    assert current["schemaVersion"] == 12
    assert current["features"]["dashBonusLocked"] and current["features"]["damageMultiplierLocked"]
    assert not current["features"]["incomingDamageMultiplierLocked"]
    assert current["features"]["infiniteMoney"] is True and "moneyNoDecrease" not in current["features"]
    assert current["features"]["dashBonus"] == 5 and current["features"]["resourceLocks"] == {}
    current["features"]["gameSpeed"] = 2.5
    prefs.write_text(json.dumps(current))
    incompatible(home, host, worker, manifest, prefs)
    future = b'{"schemaVersion":99,"unrelated":18446744073709551617}'
    prefs.write_bytes(future)
    result, = exchange(home, host, worker, manifest, request("load", "load_profile", name="旧版"))
    assert result["error"]["code"] == "preferences_unsupported_schema" and prefs.read_bytes() == future


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        profiles(Path(directory).resolve() / "profiles", *sys.argv[1:4])
        print("Hades independent incompatible status and profiles passed")
