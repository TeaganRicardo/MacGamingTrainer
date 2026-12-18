"""The landed Workshop catalog and full archive goldens, exercised via the passive functions."""

import hashlib
import json
from pathlib import Path
import struct
import zlib

from games.deadcells.workshop.archive import Pak, workshop_pak

WORKSHOP_SETTINGS = b'{"name":"Mac Gaming Trainer","category":"Gameplay","visibility":"Private"}\n'


def database():
    rows = {
        "hero": [{"props": {
            "heroLife": 2**53 + 1, "runSpd": 0.25, "rallyPerHit": 0.2, "gravityFactor": 1.2, "onHitGlobalShield": 5,
        }, "skills": [
            {"skill": "DodgeRoll", "cooldown": 0.4, "props": {"power": 0.8}},
            {"skill": "HealFlask", "cooldown": 0.5, "props": {"power": 0.6}},
            {"skill": "JumpBeheaded", "props": {"power": 0.4}},
        ]}],
        "weapon": [{"strikeChain": [{"power": [25, 35, -1, -0.0], "coolDown": 0.25, "critMul": 2, "animSpd": 1.25}]}],
        "mob": [{"life": 200, "skill": [{"power": 5, "coolDown": 4}], "newSkill": [{"power": 8, "cooldown": 2}],
                 "props": {"moveSpeedMul": 0.5}}],
        "item": [{"group": 3, "castCD": 12, "moneyCost": 21, "cellCost": 24,
                  "commonProps": {"ammo": 10, "ammoRecoveryTick": 2, "ammoRecoveryStart": 3}},
                 {"group": 8, "castCD": 10}],
        "difficulty": [{"goldRatio": 1, "cellDropMultiplier": 2, "fountainLockLevel": 3, "exitsLocked": True,
                        "carriedInfection": 2},
                       {"fountainLockLevel": None, "exitsLocked": None, "carriedInfection": None},
                       {"other": None}],
        "blueprintDrop": [{"chance": 0.2}],
        "level": [{"tripleUps": 1, "doubleUps": 0, "baseLootLevel": 1, "mobDensity": 3, "eliteRoomChance": 0.3,
                   "props": {"timedDoor": 5, "levelTrapFrequency": 1.5}, "nextLevels": [{"gates": 1023}]},
                  {"tripleUps": 0, "doubleUps": 0}],
        "unknown": [{"text": 'title \\"12.3" 中文 true false', "field": None, "number": 2.0}],
    }
    data = {"sheets": [{"name": key, "lines": value} for key, value in rows.items()]}
    return json.dumps(data, separators=(",", ":"), ensure_ascii=False).encode()


def stamped_pak(contents, offset=0):
    # Base asset with a version stamp, wide offset, and an extra nested directory.
    header = bytes(64) + b"\0\1" + struct.pack("<I", 2) + b"\x04lang\1" + bytes(4)
    header += b"\x08data.cdb\2" + struct.pack("<QII", offset, len(contents), zlib.adler32(contents)) + b"DATA"
    return struct.pack("<3sBII", b"PAK", 1, len(header) + 12, len(contents)) + header + contents


def check_workshop_goldens(root, rules_path, invoke):
    goldens = json.loads(Path(__file__).with_name("workshop_goldens.json").read_bytes())
    WORKSHOP_RULES = json.loads(rules_path.read_bytes())
    observed = {"catalog": set(), "export": set()}
    count_hashes = 0

    def check(kind, key, params, destination):
        nonlocal count_hashes
        assert key not in observed[kind]
        observed[kind].add(key)
        reply = invoke(kind, params)
        expected = goldens[kind][key]
        if len(expected) == 3:
            assert set(reply) == {"failure"}, (key, reply)
            assert [reply["failure"].get(field) for field in ("code", "presentation", "diagnostic")] == expected, (key, reply)
            return None

        assert set(reply) == {"payload", "target"}, (key, reply)
        assert reply["target"] == {"kind": "independent"}, (key, reply)
        payload = reply["payload"]
        if kind == "catalog":
            assert set(payload) == {"sourcePath", "rules"} and payload["sourcePath"] == params["source"]
            rows = payload["rules"]
            encoded = json.dumps(rows, sort_keys=True, separators=(",", ":")).encode()
            assert [hashlib.sha256(encoded).hexdigest(), len(rows)] == expected, key
            return None

        folder = Path(payload["folder"])
        assert payload == {"folder": str(folder), "changed": expected[1], "sourcePath": params["source"]}
        assert folder.parent == destination and folder.name.startswith("Dead Cells Trainer ")
        assert folder.stat().st_mode & 0o777 == 0o700
        assert {entry.name for entry in folder.iterdir()} == {"settings.json", "res.pak"}
        assert (folder / "settings.json").read_bytes() == WORKSHOP_SETTINGS
        assert hashlib.sha256((folder / "res.pak").read_bytes()).hexdigest() == expected[0], key
        count_hashes += 1
        return folder

    source = root / "res.pak"
    original = stamped_pak(database())
    source.write_bytes(original)
    target = root / "导出"
    previous = target / "Dead Cells Trainer existing"
    previous.mkdir(parents=True)
    sentinel = previous / "res.pak"
    sentinel.write_bytes(b"keep me")
    requests = []
    index = 1

    def add(kind, **params):
        nonlocal index
        requests.append((kind, str(index), params))
        index += 1

    def export(changes, destination=target):
        add("export", source=str(source), changes=changes, destination=str(destination))

    add("catalog", source=str(source))
    export({
        rule["name"]: True if rule["operation"] in {"clear", "runeGates", "bossGates"} else rule["maximum"]
        for rule in WORKSHOP_RULES
    })
    # Key 3 was a duplicate wire request; independent offline check_workshop owns that assertion.
    index = 4
    export({"weaponDamage": 0.5, "shopPrices": 0, "skillCooldown": 0.5, "health": 1})
    for invalid in ({}, {"noSuchRule": True}, {"health": 1}, {"health": True}, {"health": 40},
                    {"openFountains": 1}, {"normalScrolls": 1.1}, {"weaponDamage": 1.0000001}):
        export(invalid)
    export({"health": 2}, root / "missing")
    export({"health": 2}, "relative")
    add("export", source=str(source), destination=str(target), changes=[])
    add("catalog", source=None)
    for i, payload in enumerate((
        workshop_pak("data.cdb", database()), workshop_pak("other", b"{}"), original[:-1] + b"!",
        stamped_pak(b"{}", 2**64 - 1), b"PAK", stamped_pak(b"{"), stamped_pak(b'{"sheets":[]}'),
        stamped_pak(b'{"sheets":[{"name":"a","lines":[]},{"name":"a","lines":[]}]}'),
    )):
        sample = root / f"{i}.pak"
        sample.write_bytes(payload)
        add("catalog", source=str(sample))
    folders = {previous}
    for kind, key, params in requests:
        folder = check(kind, key, params, target)
        if folder is not None:
            assert folder not in folders
            folders.add(folder)
    assert set(target.iterdir()) == folders and len(folders) == 3
    assert sentinel.read_bytes() == b"keep me" and source.read_bytes() == original

    index = 0
    data = database().replace(str(2**53 + 1).encode(), str(2**63 + 1).encode())
    data = data.replace(b"35,-1,", b"35,-9223372036854775809,")
    data = data.replace(b'"tripleUps":1', b'"tripleUps":9223372036854775810')
    data = data.replace(b'"fountainLockLevel":3', b'"fountainLockLevel":9223372036854775811')
    exact = data.replace(b'"heroLife":9223372036854775809', b'"heroLife":18446744073709551618')
    assert exact != data
    requests = []
    swift_target = root / "wide-swift"
    previous = swift_target / "Dead Cells Trainer existing"
    previous.mkdir(parents=True)
    (previous / "res.pak").write_bytes(b"keep me")
    archives = {}

    def workshop_sample(name, contents, changes):
        sample = root / f"{name}.pak"
        archives[sample] = contents
        sample.write_bytes(contents)
        add("catalog", source=str(sample))
        for change in changes:
            add("export", source=str(sample), changes=change, destination=str(swift_target))

    for version, raw in enumerate((workshop_pak("data.cdb", data), stamped_pak(data))):
        workshop_sample(f"wide-{version}", raw, [
            {"health": 2}, {"normalScrolls": 1}, {"health": 0.5},
            {"weaponDamage": 2, "dualScrolls": 1, "openFountains": True},
            {"health": True}, {"normalScrolls": 1.5},
        ])
    # Both leaf orderings, carry across Int.max, and wider than Int128.
    for order, (power, loot) in enumerate((([25, 2**63 + 1], 2**63 - 1), ([10**48 + 9, 25], 2**63 - 2))):
        mixed = database().replace(b"[25,35,-1,-0.0]", json.dumps(power, separators=(",", ":")).encode())
        mixed = mixed.replace(b'"baseLootLevel":1', f'"baseLootLevel":{loot}'.encode())
        mixed = mixed.replace(b'"gates":1023', f'"gates":{2**150 + 1023}'.encode())
        workshop_sample(f"catalog-{order}", stamped_pak(mixed), [
            {"weaponDamage": 2}, {"startingLootLevel": 1}, {"startingLootLevel": 12},
            {"runeGates": True, "bossGates": True},
        ])
    malformed = database().replace(b'"baseLootLevel":1', b'"baseLootLevel":"bad"')
    workshop_sample("malformed", stamped_pak(malformed), [{"startingLootLevel": 1}])


    published = {previous}
    for kind, key, params in requests:
        folder = check(kind, "wide-" + key, params, swift_target)
        if folder is not None:
            assert folder not in published
            published.add(folder)
            if params["changes"] == {"health": 2}:
                assert Pak(folder / "res.pak").read("data.cdb") == exact + b"\n"
    assert set(swift_target.iterdir()) == published
    assert (previous / "res.pak").read_bytes() == b"keep me"
    assert all(path.read_bytes() == original for path, original in archives.items())
    assert observed == {kind: set(cases) for kind, cases in goldens.items()}
    assert sum(map(len, observed.values())) == 49 and count_hashes == 18
    print("Dead Cells Workshop: 49 passive catalog/export goldens, 18 complete archive hashes")
