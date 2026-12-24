"""The landed Workshop catalog and full archive goldens, exercised via the passive functions."""

import hashlib
import json
import math
from pathlib import Path
import struct
import zlib
from decimal import Decimal

from offline_contract import pak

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
        pak(database(), 0), pak(b"{}", 0, name=b"other"), original[:-1] + b"!",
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

    for version, raw in enumerate((pak(data, 0), stamped_pak(data))):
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
                assert (folder / "res.pak").read_bytes() == pak(exact + b"\n", 0)
    assert set(swift_target.iterdir()) == published
    assert (previous / "res.pak").read_bytes() == b"keep me"
    assert all(path.read_bytes() == original for path, original in archives.items())
    assert observed == {kind: set(cases) for kind, cases in goldens.items()}
    assert sum(map(len, observed.values())) == 49 and count_hashes == 18
    print("Dead Cells Workshop: 49 passive catalog/export goldens, 18 complete archive hashes")


# Independently expected displayed bounds; confidence cannot come from simply
# applying the same conversion to rules.json in the test and in the editor.
PERCENT_BOUNDS = {
    "health": (25, 2000), "weaponDamage": (10, 2000), "criticalDamage": (10, 800),
    "weaponAnimation": (25, 400), "attackRecovery": (10, 400), "skillCooldown": (5, 400),
    "enemyLife": (5, 1000), "enemyAttack": (5, 400), "enemyAttackCooldown": (25, 500),
    "enemySpeed": (10, 300), "rally": (0, 800), "hitProtection": (100, 2000), "flaskHealing": (10, 300),
    "runSpeed": (50, 250), "rollCooldown": (10, 300), "jumpStrength": (50, 200), "gravity": (50, 150),
    "gold": (100, 1000), "cells": (100, 1000), "shopPrices": (0, 500), "blueprintPrices": (1, 500),
    "blueprintDrops": (0, 10000), "ammo": (100, 1000), "ammoRecovery": (10, 400),
    "mobDensity": (25, 200), "eliteRoomChance": (0, 500), "timedDoors": (100, 2000), "trapFrequency": (15, 300),
}


CHANCE_RULES = {"rally", "flaskHealing", "blueprintDrops", "eliteRoomChance"}
DISCOUNT_RULES = {"shopPrices", "blueprintPrices"}


def check_workshop_inventory(declarations):
    # The fixture expectations, not the current PAK or the production metadata,
    # define coverage. An unexercised rule must not disappear from this check
    # merely because none of the fixture PAKs contains its operand.
    expected = {
        name: ("chance" if name in CHANCE_RULES else "discount" if name in DISCOUNT_RULES else "scale",
               Decimal(low) / 100, Decimal(high) / 100)
        for name, (low, high) in PERCENT_BOUNDS.items()
    }
    expected.update({
        "startingLootLevel": ("add", 0, 12),
        "normalScrolls": ("add", 0, 5),
        "dualScrolls": ("add", 0, 5),
        "runeGates": ("runeGates", 0, 1),
        "bossGates": ("bossGates", 0, 1),
        "openFountains": ("clear", 0, 1),
        "openDifficultyExits": ("clear", 0, 1),
        "removeCarriedMalaise": ("clear", 0, 1),
    })
    actual = {}
    for row in declarations:
        name = row["name"]
        assert name not in actual, f"deadcells Workshop {name}: duplicate rule"
        actual[name] = row["operation"], row["minimum"], row["maximum"]
    for name in sorted(expected.keys() | actual.keys()):
        want, found = expected.get(name), actual.get(name)
        assert want == found, f"deadcells Workshop {name}: operation/range coverage; expected {want!r}, got {found!r}"


def check_workshop_percent(root, invoke):
    def asset(name, rows):
        path = root / (name + ".pak")
        path.write_bytes(pak(json.dumps({"sheets": rows}, separators=(",", ":")).encode(), 0))
        return path

    def edit(source, draft, *, toggles=None, **params):
        return invoke("percent", {"source": str(source), "draft": draft, "toggles": toggles or {}, **params})

    full = root / "percent-full.pak"
    full.write_bytes(stamped_pak(database()))
    rows = {rule["id"]: rule for rule in invoke("catalog", {"source": str(full)})["payload"]["rules"]}
    assert {name for name, row in rows.items() if row["kind"] == "number"} == set(PERCENT_BOUNDS)
    assert {name for name, row in rows.items() if row.get("percentPresentation") == "chance"} == CHANCE_RULES
    assert {name for name, row in rows.items() if row.get("percentPresentation") == "discount"} == DISCOUNT_RULES
    assert {name for name, row in rows.items() if row.get("percentPresentation") == "scale"} == (
        set(PERCENT_BOUNDS) - CHANCE_RULES - DISCOUNT_RULES
    )
    assert all("percentPresentation" not in row for row in rows.values() if row["kind"] != "number")

    for bound in range(2):
        inputs = {name: f"{pair[bound]}%" for name, pair in PERCENT_BOUNDS.items()}
        observed = edit(full, inputs)["changes"]
        expected = {name: pair[bound] / 100 for name, pair in PERCENT_BOUNDS.items() if pair[bound] != 100}
        assert observed == expected, (bound, observed, expected)
    for name, (lower, upper) in PERCENT_BOUNDS.items():
        for invalid in (lower - 0.01, upper + 0.01):
            assert edit(full, {name: str(invalid)}) == {"invalidDraft": True}, (name, invalid)

    all_neutral = dict.fromkeys(PERCENT_BOUNDS, "100.00%")
    assert edit(full, {}, action="preview") == edit(full, all_neutral, action="preview") == {"changes": {}}
    assert edit(full, all_neutral, action="export", destination=str(root)) == {"changes": {}}
    assert edit(full, {"health": ""}) == {"changes": {}}
    for invalid in ("1.25×", "e150", "150%%", "%"):
        assert edit(full, {"health": invalid}) == {"invalidDraft": True}, invalid

    round_trip = edit(full, dict.fromkeys(PERCENT_BOUNDS, "１２５.２５％"), render=True)
    assert round_trip == {"changes": dict.fromkeys(PERCENT_BOUNDS, 1.2525),
                          "formatted": dict.fromkeys(PERCENT_BOUNDS, ["125.25", "125.25%"])}
    assert edit(full, {key: labels[0] for key, labels in round_trip["formatted"].items()}) == {
        "changes": round_trip["changes"],
    }
    assert edit(full, {"normalScrolls": "2", "health": "125%"}, toggles={"openFountains": True}) == {
        "changes": {"normalScrolls": 2, "health": 1.25, "openFountains": True},
    }
    assert edit(full, {"normalScrolls": " ２ "}) == {"changes": {"normalScrolls": 2}}
    for invalid in ("2%", "2.0", "1e0", "-1", "６", "inf"):
        assert edit(full, {"normalScrolls": invalid}) == {"invalidDraft": True}, invalid

    before = 9223372036854775809
    source = asset("percent-operands", [
        {"name": "hero", "lines": [{"props": {"heroLife": before, "gravityFactor": 1.2}}]},
        {"name": "blueprintDrop", "lines": [{"chance": 0.2}, {"chance": 0}, {"chance": -0.1}]},
        {"name": "item", "lines": [{"moneyCost": n, "cellCost": n} for n in (100, 5, 15, 1, 0)]},
    ])
    destination = root / "percent-exports"
    destination.mkdir()

    def preview_and_export(draft, expected_counts, fixture=source):
        original = fixture.read_bytes()
        folders_before = set(destination.iterdir())
        preview = edit(fixture, draft, action="preview")
        assert preview["changed"] == expected_counts and preview["sourcePath"] == str(fixture), preview
        assert set(destination.iterdir()) == folders_before and fixture.read_bytes() == original
        exported = edit(fixture, draft, action="export", destination=str(destination))
        assert exported["changed"] == expected_counts and exported["sourcePath"] == str(fixture), exported
        folder = Path(exported["folder"])
        assert folder.parent == destination and set(destination.iterdir()) == folders_before | {folder}
        archive = (folder / "res.pak").read_bytes()
        _, _, offset, length = struct.unpack_from("<3sBII", archive)
        data = archive[offset:offset + length]
        assert archive == pak(data, 0) and fixture.read_bytes() == original
        return preview["examples"], {sheet["name"]: sheet["lines"] for sheet in json.loads(data)["sheets"]}

    assert {row["id"] for row in invoke("catalog", {"source": str(source)})["payload"]["rules"]} == {
        "health", "gravity", "shopPrices", "blueprintPrices", "blueprintDrops",
    }
    assert edit(source, {"enemyLife": "200%", "health": "150%"}, toggles={"openFountains": True}) == {
        "changes": {"health": 1.5},
    }
    examples, exported = preview_and_export(
        {"health": "200%", "gravity": "125%", "blueprintDrops": "150%", "shopPrices": "80%"},
        {"health": 1, "gravity": 1, "blueprintDrops": 1, "shopPrices": 3},
    )
    assert examples["health"] == {"before": str(before), "after": "18446744073709551618"}
    assert examples["shopPrices"] == {"before": "100", "after": "80"}
    assert examples["gravity"] == {"before": "1.2", "after": "1.5"}
    assert float(examples["blueprintDrops"]["before"]) == 0.2
    assert math.isclose(float(examples["blueprintDrops"]["after"]), 0.3, rel_tol=1e-15)
    assert exported["hero"][0]["props"] == {"heroLife": 18446744073709551618, "gravityFactor": 1.5}
    assert [row["moneyCost"] for row in exported["item"]] == [80, 4, 12, 1, 0]
    chance = [row["chance"] for row in exported["blueprintDrop"]]
    assert math.isclose(chance[0], float(examples["blueprintDrops"]["after"]), rel_tol=1e-15) and chance[1:] == [0, -0.1]

    examples, exported = preview_and_export({"blueprintDrops": "600%", "blueprintPrices": "50%"},
                                           {"blueprintDrops": 1, "blueprintPrices": 3})
    assert float(examples["blueprintDrops"]["after"]) == 1
    assert examples["blueprintPrices"] == {"before": "100", "after": "50"}
    assert [row["chance"] for row in exported["blueprintDrop"]] == [1, 0, -0.1]
    assert [row["cellCost"] for row in exported["item"]] == [50, 2, 8, 1, 0]

    examples, exported = preview_and_export({"shopPrices": "0%", "blueprintPrices": "1%", "blueprintDrops": "0%"},
                                           {"shopPrices": 4, "blueprintPrices": 3, "blueprintDrops": 1})
    assert examples["shopPrices"] == {"before": "100", "after": "0"}
    assert [row["moneyCost"] for row in exported["item"]] == [0, 0, 0, 0, 0]
    assert [row["cellCost"] for row in exported["item"]] == [1, 1, 1, 1, 0]
    assert [row["chance"] for row in exported["blueprintDrop"]] == [0, 0, -0.1]
    assert edit(source, {"blueprintPrices": "0%"}, action="export", destination=str(destination)) == {
        "invalidDraft": True,
    }

    zero = asset("percent-zero", [{"name": "blueprintDrop", "lines": [{"chance": 0}]}])
    assert invoke("catalog", {"source": str(zero)})["payload"]["rules"] == []
    assert edit(zero, {"blueprintDrops": "150%"}, action="preview") == {"changes": {}}
    assert len(list(destination.iterdir())) == 3

    # The five specialized rules above already prove their percentage-to-file behavior.
    # Exercise the other 23 through the same path, checking independently authored
    # field locations and results, not just the catalog's parser or a raw-factor export.
    effects = {
        "weaponDamage": (("weapon", 0, "strikeChain", 0, "power", 0), 25, 50),
        "criticalDamage": (("weapon", 0, "strikeChain", 0, "critMul"), 2, 4),
        "weaponAnimation": (("weapon", 0, "strikeChain", 0, "animSpd"), 1.25, 2.5),
        "attackRecovery": (("weapon", 0, "strikeChain", 0, "coolDown"), 0.25, 0.5),
        "skillCooldown": (("item", 0, "castCD"), 12, 24),
        "enemyLife": (("mob", 0, "life"), 200, 400),
        "enemyAttack": (("mob", 0, "skill", 0, "power"), 5, 10),
        "enemyAttackCooldown": (("mob", 0, "skill", 0, "coolDown"), 4, 8),
        "enemySpeed": (("mob", 0, "props", "moveSpeedMul"), 0.5, 1),
        "rally": (("hero", 0, "props", "rallyPerHit"), 0.2, 0.4),
        "hitProtection": (("hero", 0, "props", "onHitGlobalShield"), 5, 10),
        "flaskHealing": (("hero", 0, "skills", 1, "props", "power"), 0.6, 1),
        "runSpeed": (("hero", 0, "props", "runSpd"), 0.25, 0.5),
        "rollCooldown": (("hero", 0, "skills", 0, "cooldown"), 0.4, 0.8),
        "jumpStrength": (("hero", 0, "skills", 2, "props", "power"), 0.4, 0.8),
        "gold": (("difficulty", 0, "goldRatio"), 1, 2),
        "cells": (("difficulty", 0, "cellDropMultiplier"), 2, 4),
        "ammo": (("item", 0, "commonProps", "ammo"), 10, 20),
        "ammoRecovery": (("item", 0, "commonProps", "ammoRecoveryTick"), 2, 4),
        "mobDensity": (("level", 0, "mobDensity"), 3, 6),
        "eliteRoomChance": (("level", 0, "eliteRoomChance"), 0.3, 0.6),
        "timedDoors": (("level", 0, "props", "timedDoor"), 5, 10),
        "trapFrequency": (("level", 0, "props", "levelTrapFrequency"), 1.5, 3),
    }
    assert set(effects) | {"health", "gravity", "blueprintDrops", "shopPrices", "blueprintPrices"} == set(PERCENT_BOUNDS)
    counts = dict.fromkeys(effects, 1)
    counts.update(enemyAttack=2, enemyAttackCooldown=2, ammoRecovery=2)
    examples, exported = preview_and_export(dict.fromkeys(effects, "200%"), counts, fixture=full)
    assert set(examples) == set(effects)
    for name, (path, before, after) in effects.items():
        actual = exported
        for segment in path:
            actual = actual[segment]
        sample = examples[name]
        assert (Decimal(sample["before"]), Decimal(sample["after"])) == (Decimal(str(before)), Decimal(str(after))), name
        assert actual == after, (name, actual, after)
    assert exported["weapon"][0]["strikeChain"][0]["power"] == [50, 70, -1, -0.0]
    assert exported["mob"][0]["newSkill"] == [{"power": 16, "cooldown": 4}]
    assert exported["item"][0]["commonProps"]["ammoRecoveryStart"] == 6
    assert exported["item"][1] == {"group": 8, "castCD": 10}
    assert len(list(destination.iterdir())) == 4
    print("Dead Cells Workshop: 28 percentage bounds/defaults/round-trips and preview-to-archive effects")
