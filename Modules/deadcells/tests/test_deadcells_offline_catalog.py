"""Independent, generated CastleDB vectors for the Swift picker catalog."""

MGT_PLATFORM = "both"

import json
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import zlib

ROOT = Path(__file__).resolve().parents[3]
WORKER = ROOT / "Modules/deadcells/worker"
WORKSHOP = WORKER / "Workshop"
sys.path[:0] = [str(ROOT / "tests"), str(Path(__file__).with_name("fixtures"))]
from offline_contract import translations_mo  # noqa: E402
from offline_xctest import run_offline_xctest  # noqa: E402
from swiftpm_offline_fixture import build_offline_fixture  # noqa: E402

PROJECTION = r"""
import Foundation

func projection(_ catalog: DeadCellsLiveCatalog) throws -> Data {
    let witness = DeadCellsLiveCatalog.WardrobeWitness(generation: 42, outfitID: "Prisoner", headID: "BaseFlame")
    let noHead = DeadCellsLiveCatalog.WardrobeWitness(generation: 43, outfitID: "GuillainThief", headID: "BaseFlame")
    let otherHead = DeadCellsLiveCatalog.WardrobeWitness(generation: 44, outfitID: "Prisoner", headID: "FreeFlame")
    struct Projection: Encodable {
        let levels: [String: DeadCellsLiveCatalog.Level]
        let items: [String: DeadCellsLiveCatalog.Choice]
        let affixes: [String: DeadCellsLiveCatalog.Choice]
        let equipment: [DeadCellsLiveCatalog.Equipment]
        let mutations: [DeadCellsLiveCatalog.Mutation]
        let blueprintChoices: [DeadCellsLiveCatalog.Choice]
        let exits: [DeadCellsLiveCatalog.Choice]
        let paidExits: [DeadCellsLiveCatalog.Choice]
        let wardrobe: DeadCellsLiveCatalog.WardrobeSelection?
        let heads: DeadCellsLiveCatalog.WardrobeSelection?
        let paidHeads: DeadCellsLiveCatalog.WardrobeSelection?
        let otherWardrobe: DeadCellsLiveCatalog.WardrobeSelection?
        let noHead: DeadCellsLiveCatalog.WardrobeSelection?
        let noWitness: DeadCellsLiveCatalog.WardrobeSelection?
        let unknownLevel: [DeadCellsLiveCatalog.Choice]
        let ranged: [String]
        let legendary: [String]
    }
    return try JSONEncoder().encode(Projection(
        levels: catalog.levels, items: catalog.items, affixes: catalog.affixes, equipment: catalog.equipment,
        mutations: catalog.mutations, blueprintChoices: catalog.discoverableBlueprints,
        exits: catalog.exitChoices(from: "Hub", ownedDLC: []), paidExits: catalog.exitChoices(from: "Hub", ownedDLC: ["Paid"]),
        wardrobe: catalog.wardrobeChoices(witness: witness, ownedDLC: [], head: false),
        heads: catalog.wardrobeChoices(witness: witness, ownedDLC: [], head: true),
        paidHeads: catalog.wardrobeChoices(witness: witness, ownedDLC: ["Paid"], head: true),
        otherWardrobe: catalog.wardrobeChoices(witness: otherHead, ownedDLC: [], head: false),
        noHead: catalog.wardrobeChoices(witness: noHead, ownedDLC: [], head: true),
        noWitness: catalog.wardrobeChoices(witness: nil, ownedDLC: [], head: false),
        unknownLevel: catalog.exitChoices(from: "Unknown", ownedDLC: []),
        ranged: catalog.rangedWeapons.sorted(), legendary: catalog.legendaryCandidates.sorted()
    ))
}

"""

ARCHIVE_HARNESS = PROJECTION + r"""
let input = URL(fileURLWithPath: CommandLine.arguments[1])
do {
    let catalog: DeadCellsLiveCatalog
    if input.pathExtension == "pak" {
        catalog = try .read(input)
    } else {
        let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: input)) as! [String: Any]
        catalog = DeadCellsLiveCatalog(rows: raw["rows"] as! DeadCellsLiveCatalog.Rows,
                                       names: raw["names"] as! DeadCellsLiveCatalog.Languages)
    }
    FileHandle.standardOutput.write(try projection(catalog))
} catch {
    FileHandle.standardOutput.write(try JSONEncoder().encode(["error": String(describing: error)]))
}
"""


NATIVE_CASES = PROJECTION + r"""
import XCTest

final class FixtureContracts: XCTestCase {
    private func checkCatalog(_ name: String, choiceList: String) throws {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["MGT_XCTEST_DIRECTORY"])
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        let source = directory.appendingPathComponent(name + ".json")
        let before = try Data(contentsOf: source)
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: before) as? [String: Any])
        let rows = try XCTUnwrap(raw["rows"] as? DeadCellsLiveCatalog.Rows)
        let names = try XCTUnwrap(raw["names"] as? DeadCellsLiveCatalog.Languages)
        let result = try projection(DeadCellsLiveCatalog(rows: rows, names: names))
        let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: result) as? [String: Any])
        let choices = try XCTUnwrap(envelope[choiceList] as? [[String: Any]])
        let ids = try choices.map { try XCTUnwrap($0["id"] as? String) }
        let gold = try JSONDecoder().decode([String: [String]].self,
            from: Data(contentsOf: directory.appendingPathComponent("expected.json")))
        XCTAssertEqual(ids, try XCTUnwrap(gold[name]), name)
        XCTAssertEqual(try Data(contentsOf: source), before, name)
        try result.write(to: directory.appendingPathComponent(name + ".result.json"))
    }

    func testDecodedPickerCatalog() throws { try checkCatalog("tables", choiceList: "exits") }

    func testBlueprintEligibility() throws {
        try checkCatalog("pinned", choiceList: "blueprintChoices")
        try checkCatalog("restricted", choiceList: "blueprintChoices")
    }
}
"""


def item(id, group, name=None, tags=(), **fields):
    return dict(id=id, group=group, name=name or id, tags=[{"tag": tag} for tag in tags], **fields)


def blueprint(id, **fields):
    return {"id": id, "group": 4, "droppable": True, "cellCost": 20, **fields}


def drop(id, rarity="Rare", min_difficulty=0):
    return {"item": id, "rarity": rarity, "minDifficulty": min_difficulty}


def skin(id, head=True, default=False, incompatible=()):
    return dict(item=id, group=1, head=head, onlyDefaultHead=default,
                incompatibleHeads=[{"head": value} for value in incompatible])


names = {
    "en": {"Crossbow": "{Sonic@item} Crossbow", "Affix": "{Deals@color}  ::+power::% ::status:: ::unknown::"},
    "zh-CN": {"Crossbow": "音速弩", "Affix": "伤害 ::+power::％ ::status:: ::unknown::", "Free": "免费出口"},
}
rows = {
    "level": [
        {"id": "Hub", "name": "Home", "nextLevels": [{"level": i} for i in ("Paid", "Free", "Free", "Absent")]},
        {"id": "Free", "name": "Free"}, {"id": "Paid", "name": "Paid Exit", "dlc": "Paid"},
    ],
    "item": [
        item("SonicCrossbow", 5, "Crossbow", tags=("Ranged",), droppable=True),
        item("Reload", 5, tags=("DualWeaponOffhand",), droppable=True),
        item("Turret", 3, tags=("Ranged", "NoAffix"), droppable=True),
        item("Fixed", 4, commonProps={"legendaryForm": "fixedVariant"}),
        item("Rusty", 4, tags=("RustyItem",)),
        item("Poison", 12, tier1="Tactical"), item("PoisonDepleted", 12),
        item("Retired", 12, tags=("Deprecated",)),
        item("Prisoner", 13), item("GuillainThief", 13, droppable=True, cellCost=1),
        item("PrisonerCrossbowMan", 13, droppable=True, cellCost=1),
        item("PrisonerKamikaze", 13, dlc="Paid", droppable=True, cellCost=1),
        item("OldOutfit", 13, tags=("Deprecated",)),
        item("BaseFlame", 14), item("FreeFlame", 14), item("ForbiddenFlame", 14),
        item("PremiumFlame", 14, dlc="Paid"), item("OldFlame", 14, tags=("Deprecated",)),
        {**blueprint(id="IceShield"), "name": "Ice Shield"},
        {**blueprint(id="Whip", dlc="Paid"), "name": "Paid Whip"},
        {**blueprint(id="Misericord", commonProps={"reqItem": True}), "name": "Gated"},
        {**blueprint(id="Tombstone"), "name": "Always"},
        {**blueprint(id="MoneyShooter"), "name": "Hard drop"},
        {**blueprint(id="Unpinned"), "name": "Unknown"},
        {**blueprint(id="Anathema"), "name": "Inactive"},
        {**blueprint(id="SpikedBoots"), "name": "Wrong enemy"},
        {**blueprint(id="HeavyAxe", cellCost=0), "name": "Free weapon"},
        {**blueprint(id="OilSword", tags=[{"tag": "NeedManualUnlock"}]), "name": "Manual"},
    ],
    "affix": [
        {"id": "AffixA", "group": 2, "desc": "Affix", "props": {"power": [0.25, 0.5], "status": "Wet"}},
        {"id": "AffixB", "group": 4, "desc": "Untranslated ::power::", "props": {"power": True}},
        {"id": "Excluded", "group": 5, "desc": "Wrong group"},
    ],
    "skin": [skin("Prisoner", incompatible=("ForbiddenFlame",)), skin("GuillainThief", head=False, default=True),
             skin("PrisonerKamikaze"), skin("OldOutfit")],
    "customHead": [{"item": id} for id in ("BaseFlame", "PremiumFlame", "ForbiddenFlame", "FreeFlame", "OldFlame")],
    "blueprintDrop": [{"id": "Rare", "chance": 0.004}, {"id": "Always", "chance": 1}],
    "mob": [
        {"active": True, "group": 0, "blueprints": [
            *(drop(id) for id in ("GuillainThief", "PrisonerCrossbowMan", "PrisonerKamikaze", "IceShield", "Whip",
                                   "Misericord", "Unpinned", "HeavyAxe", "OilSword")),
            drop("Tombstone", "Always"), drop("MoneyShooter", min_difficulty=1),
        ]},
        {"active": False, "group": 0, "blueprints": [drop("Anathema")]},
        {"active": True, "group": 4, "blueprints": [drop("SpikedBoots")]},
    ],
}


def archive(rows, names, version=0, corrupted_mo=False):
    prefix = "<QII" if version else "<III"
    payload = bytearray()

    def entry(name, data):
        name = name.encode()
        record = bytes((len(name),)) + name + bytes((2 if version else 0,))
        record += struct.pack(prefix, len(payload), len(data), zlib.adler32(data))
        payload.extend(data)
        return record

    database = json.dumps({"sheets": [{"name": sheet, "lines": values} for sheet, values in rows.items()]}).encode()
    header = b"\0\1" + struct.pack("<I", 2) + entry("data.cdb", database)
    header += b"\x04lang\1" + struct.pack("<I", 2)
    header += entry("main.en.mo", b"bad" if corrupted_mo else translations_mo(names["en"], "<"))
    header += entry("main.zh.mo", translations_mo(names["zh-CN"], ">")) + b"DATA"
    directory = (bytes(64) if version else b"") + header
    return struct.pack("<3sBII", b"PAK", version, 12 + len(directory), len(payload)) + directory + payload


def ids(choices):
    return [row["id"] for row in choices]


def verify(result):
    assert result["levels"]["Hub"]["exits"] == ["Paid", "Free", "Free", "Absent"]
    assert ids(result["exits"]) == ["Free"] and ids(result["paidExits"]) == ["Paid", "Free"]
    assert result["exits"][0] == {"id": "Free", "title": "Free", "names": {"en": "Free", "zh-CN": "免费出口"}}
    assert result["unknownLevel"] == []
    assert result["items"]["SonicCrossbow"] == {
        "id": "SonicCrossbow", "title": "Sonic Crossbow", "names": {"en": "Sonic Crossbow", "zh-CN": "音速弩"},
    }
    choices = [row["choice"] for row in result["equipment"]]
    assert ids(choices) == [
        "SonicCrossbow", "Turret", "IceShield", "Whip", "Misericord", "Tombstone", "MoneyShooter",
        "Unpinned", "Anathema", "SpikedBoots", "HeavyAxe", "OilSword",
    ]
    assert [row["category"] for row in choices[:2]] == ["weapon", "skill"]
    assert result["equipment"][3]["dlc"] == "Paid"
    mutations = result["mutations"]
    assert ids([row["choice"] for row in mutations]) == ["Poison", "PoisonDepleted", "Retired"]
    assert [row["canAdd"] for row in mutations] == [True, False, False]
    assert [row["choice"]["category"] for row in mutations] == ["tactical", "general", "general"]
    assert result["affixes"] == {
        "AffixA": {"id": "AffixA", "category": "common", "title": "Deals 25–50% Wet …",
                   "names": {"en": "Deals 25–50% Wet …", "zh-CN": "伤害 25–50％ Wet …"}},
        "AffixB": {"id": "AffixB", "category": "legendary", "title": "Untranslated …",
                   "names": {"en": "Untranslated …"}},
    }
    assert result["heads"]["generation"] == 42 and result["heads"]["currentID"] == "BaseFlame"
    assert result["heads"]["current"] == result["items"]["BaseFlame"]
    assert ids(result["heads"]["choices"]) == ["BaseFlame", "FreeFlame"]
    assert ids(result["paidHeads"]["choices"]) == ["BaseFlame", "PremiumFlame", "FreeFlame"]
    assert ids(result["wardrobe"]["choices"]) == ["Prisoner", "GuillainThief"]
    assert ids(result["otherWardrobe"]["choices"]) == ["Prisoner"]
    assert "noHead" not in result and "noWitness" not in result
    assert [(row["id"], row["category"]) for row in result["blueprintChoices"]] == [
        ("IceShield", "gear"), ("GuillainThief", "outfit"),
    ]
    assert result["ranged"] == ["SonicCrossbow"]
    assert result["legendary"] == [
        "Anathema", "HeavyAxe", "IceShield", "Misericord", "MoneyShooter", "OilSword", "SonicCrossbow",
        "SpikedBoots", "Tombstone", "Unpinned", "Whip",
    ]


with tempfile.TemporaryDirectory(prefix="mgt-deadcells-catalog-") as path:
    work = Path(path)
    main = work / "main.swift"
    main.write_text(ARCHIVE_HARNESS)
    binary = work / "catalog"
    sources = [WORKSHOP / "DeadCellsLiveCatalog.swift"]
    sources += [WORKSHOP / name for name in (
        "DeadCellsCatalogArchive.swift", "DeadCellsLocalization.swift", "DeadCellsPak.swift",
        "CastleDatabase.swift", "WorkshopRule.swift",
    )]
    sources += [WORKER / "DeadCellsJSON.swift", ROOT / "Sources/Backend/State/BackendFiles.swift",
                ROOT / "Sources/Core/Runtime/TrainerJSON.swift"]
    flags = ("-I", ROOT / "Native/LinuxWorker") if sys.platform == "linux" else ()
    (work / "tables.json").write_text(json.dumps({"rows": rows, "names": names}))
    pinned_gear = [
        "Anathema", "BarrelLauncher", "CupidityDagger", "HeavyAxe", "IceShield", "Misericord",
        "MoneyShooter", "OilSword", "SpikedBoots", "Tombstone", "Whip",
    ]
    pinned_outfits = ["GuillainThief", "PrisonerCrossbowMan", "PrisonerKamikaze", "PrisonerSkeleton"]
    all_ids = pinned_gear + pinned_outfits + ["Unpinned"]
    full = {
        "item": [item(id, 13 if id in pinned_outfits else 4, droppable=True, cellCost=1) for id in reversed(all_ids)],
        "mob": [{"active": True, "group": 1, "blueprints": [drop(id) for id in reversed(all_ids)]}],
        "blueprintDrop": [{"id": "Rare", "chance": 0.004}],
        "skin": [skin(id) for id in reversed(pinned_outfits)],
    }
    (work / "pinned.json").write_text(json.dumps({"rows": full, "names": {}}))
    # Alter eligible rows one condition at a time. In particular, a paid
    # enemy cannot supply a stock item and an outfit needs its own skin row.
    denied = {"BarrelLauncher", "CupidityDagger", "OilSword", "PrisonerSkeleton", "PrisonerCrossbowMan"}
    for row in full["item"]:
        if row["id"] == "CupidityDagger":
            row["tags"] = [{"tag": "AutoUnlocked"}]
        if row["id"] == "PrisonerSkeleton":
            row["tags"] = [{"tag": "NeedManualUnlock"}]
        if row["id"] == "OilSword":
            row["group"] = 13
    full["skin"] = [row for row in full["skin"] if row["item"] != "PrisonerCrossbowMan"]
    enemy = full["mob"][0]
    enemy["blueprints"] = [row for row in enemy["blueprints"] if row["item"] != "BarrelLauncher"]
    full["mob"].append({**enemy, "dlc": "Paid", "blueprints": [drop("BarrelLauncher")]})
    (work / "restricted.json").write_text(json.dumps({"rows": full, "names": {}}))
    expected = {
        "tables": ["Free"], "pinned": pinned_gear + pinned_outfits,
        "restricted": [i for i in pinned_gear + pinned_outfits if i not in denied],
    }
    (work / "expected.json").write_text(json.dumps(expected))
    tests = work / "PickerCatalogTests.swift"
    tests.write_text(NATIVE_CASES)
    run_offline_xctest("deadcells_decoded_picker_catalog", methods=["testDecodedPickerCatalog", "testBlueprintEligibility"],
                      test_sources=[WORKSHOP / "DeadCellsLiveCatalog.swift", tests], inputs={"DIRECTORY": work})

    direct = json.loads((work / "tables.result.json").read_bytes())
    verify(direct)
    for name in ("pinned", "restricted"):
        result = json.loads((work / f"{name}.result.json").read_bytes())
        assert ids(result["blueprintChoices"]) == expected[name]

    # Keep the independently generated PAK reads, original 15-second process
    # bound, and input-byte checks on the separate archive executable.
    build_offline_fixture("deadcells_offline_catalog", modules=[], flags=flags, harness_sources=[main, *sources], output=binary)

    def read(name, data):
        file = work / name
        file.write_bytes(data)
        reply = subprocess.run([binary, file], check=True, capture_output=True, timeout=15)
        assert file.read_bytes() == data
        return json.loads(reply.stdout)

    for version in (0, 1):
        result = read(f"v{version}.pak", archive(rows, names, version))
        verify(result)
        assert result == direct
    bad = archive(rows, names, corrupted_mo=True)
    assert read("bad-mo.pak", bad) == {"error": "Invalid game localization catalog."}
    checked = archive(rows, names)
    corrupted = checked[:-1] + bytes((checked[-1] ^ 1,))
    assert read("invalid-catalog.pak", corrupted) == {"error": "Game asset lang/main.zh.mo failed its checksum."}
print("Dead Cells offline catalog: independent picker, rarity and localization vectors passed")
