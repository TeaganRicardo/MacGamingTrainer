"""Compare the native Hades II text snapshot with the optimized Python reader on private fixtures."""

import json
from pathlib import Path
import sys
import tempfile

MGT_PLATFORM = "macos"
ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Backend"), str(ROOT / "tests")]

from games.hades2 import catalog, config, localization
from macos_fixture_policy import launch_fixture
from swift_test_compiler import compile_swift_test

HARNESS = r'''
import Darwin
import Foundation

struct Projection: Encodable {
    let names: [String: String]
    let hover: [String: Hades2OfficialDescription?]
}

let game = URL(fileURLWithPath: CommandLine.arguments[1])
let content = game.appendingPathComponent("Contents/Resources/Content")
let text = Hades2InstalledText(game: game)
var results: [String: Projection] = [:]
for language in ["en", "zh-CN"] {
    let index = text.index(language: language)
    let ids = Set(index.descriptions.keys).union(index.inheritedFrom.keys)
    results[language] = Projection(names: index.displayNames,
        hover: Dictionary(uniqueKeysWithValues: ids.map { ($0, index.description(for: $0)) }))
}

let terms = URL(fileURLWithPath: CommandLine.arguments[2])
let catalog = Hades2CatalogLocalization(text: text, terminology: terms, displayName: CommandLine.arguments[3])
let requests = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[4])))
let projections = try (requests as! [[String: Any]]).map(catalog.localize)
let en = text.index(language: "en")
let zh = text.index(language: "zh-CN")
text.revalidate()
precondition(text.index(language: "en") === en && text.index(language: "zh-CN") === zh)
let name = content.appendingPathComponent("Game/Text/en/Names.sjson")
let localized = content.appendingPathComponent("Game/Text/zh-CN/extra/Names.sjson")
let readLabel: (String, String) -> String? = text.locationName
precondition(readLabel("Leaf", "en") == "Root" && readLabel("Leaf", "zh-CN") == "树根")

// A name-only edit changes neither file size nor its directory stamp.
let files = FileManager.default
let timestamp = try files.attributesOfItem(atPath: name.path)[.modificationDate]!
try Data(#"Id="Root" DisplayName="Moon""#.utf8).write(to: name)
try files.setAttributes([.modificationDate: timestamp], ofItemAtPath: name.path)
try files.removeItem(at: localized)
text.revalidate()
precondition(readLabel("Leaf", "en") == "Moon" && readLabel("Leaf", "zh-CN") == nil)
precondition(text.index(language: "en").description(for: "Leaf")?.text == "Moon: 7◷")
try Data(#"Id="Leaf" DisplayName="月亮""#.utf8).write(to: localized)
text.revalidate()
precondition(readLabel("Leaf", "zh-CN") == "月亮")
let garden = content.appendingPathComponent("Scripts/GardenData.lua")
let replacement = try String(contentsOf: garden, encoding: .utf8).replacingOccurrences(of: "7.0", with: "18")
try replacement.write(to: garden, atomically: true, encoding: .utf8)
precondition(text.index(language: "en").description(for: "Leaf")?.text == "Moon: 18◷")

if geteuid() != 0 {
    try files.setAttributes([.posixPermissions: 0], ofItemAtPath: name.path)
    text.revalidate()
    let missing = text.index(language: "en")
    precondition(missing.displayNames["Leaf"] == nil && text.index(language: "en") === missing)
    try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: name.path)
    precondition(readLabel("Leaf", "en") == "Moon")
}

let alternate = game.deletingLastPathComponent().appendingPathComponent("Other.app")
let other = Hades2InstalledText(game: alternate)
precondition(other.locationName("Leaf", "en") == nil)
try files.createDirectory(at: alternate, withIntermediateDirectories: true)
try Data(#"Id="Leaf" DisplayName="Elsewhere""#.utf8).write(to: alternate.appendingPathComponent("Extra.en.sjson"))
precondition(other.locationName("Leaf", "en") == "Elsewhere" && readLabel("Leaf", "en") == "Moon")
let labels = try JSONSerialization.jsonObject(with: JSONEncoder().encode(results))
FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: ["labels": labels, "catalog": projections]))
'''


def fixture(game):
    def write(path, text):
        target = game / "Contents/Resources" / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(text.encode() if isinstance(text, str) else text)

    write("Content/Game/Text/en/Names.sjson", 'Id="Root" DisplayName="Root"')
    write("Content/Game/Text/zh-CN/extra/Names.sjson", 'Id="Leaf" DisplayName="树根"')
    write("Content/Scripts/GardenData.lua", "\tSeeds = {\r\n\t\tX = {\n\t\t\tGrowTimeMax = 7.0,\n\t\t},\n\t}\n")
    write("Content/Game/Text/en/HelpText.sjson", r'''
Id="Leaf" OtherInheritFrom="wrong" InheritFrom={ "Root" }
Id="Root" Description="{$ResourceData.Root.Name}: {$GardenData.Seeds.X.GrowTimeMax}{!Icons.Clock}"
Id="Blank" InheritFrom="Root" Description=""
Id="Cycle1" InheritFrom="Cycle2"
Id="Cycle2" InheritFrom="Cycle1"
Id="Money" DisplayName="Cash"
Id="Keyword" DisplayName="{#Style}{!Icons.Omega_NoTooltip} moves"
Id="Objective_Action" DisplayName="{$Keywords.Money} {!Icons.Omega}{!Icons.ObjectiveSeparator} Down"
Id="Reward" SourceId="wrong" 显DisplayName="wrong" DisplayName="  Rock ！· Salt {#X{Nested}} "
    AltDescription="wrong" Description="{!Icons.Currency}{#Style}Cash {!Icons.Slash} {$Keywords.Keyword:P} {$Missing:P}more!\n\n\n\"hello\" \\n"
Id="WellShop" Description="Choose a shop option."
Id="SpellDrop" DisplayName="Character" Description="Not the choice."
Id="SpellDrop_Store" DisplayName="Reward" Description="Offer a new choice."
Id="Echo" DisplayName="Unrelated" Description="An unrelated trait."
Id="NPC_Echo_01" DisplayName="Echo owner"
Id="Broken" Description="{bad"
Id="Raw" Description="Real
multiline\tline."
''')
    write("Content/Text/CodexText.en.sjson", 'Id="Other" InheritFrom="Root" Description="Not help!"')
    write("Game/Text/zh-CN/ScreenText.sjson", 'Id="Card" Description="你的 {!Icons.Mana} 魔力 。" Id="Mana" DisplayName="魔力"')
    write("Game/Text/zh-CN/MiscText.sjson", '''
Id="SpellDrop_Store" DisplayName="奖励" Description="获得奖励。"
Id="Echo" DisplayName="无关" Id="NPC_Echo_01" DisplayName="回声"
Id="Card" DisplayName="卡牌" Id="WellShop" Description="选择商店选项。"
''')
    write("Game/Text/TraitText.en.sjson", b'\xef\xbb\xbfId="Escape" DisplayName="Ice\xffFire\rMoon"')
    write("Game/Text/Limits.en.sjson", 'Id="TooFar"' + "月" * 8192 + 'DisplayName="not a name"')


with tempfile.TemporaryDirectory(prefix="mgt-h2-worker-text-") as temporary:
    base = Path(temporary)
    game = base / "Fixture.app"
    fixture(game)
    expected = {}
    for lang in ("en", "zh-CN"):
        index = localization._installed_text(lang, game)
        ids = set(index.descriptions) | set(index.inherited_from)
        expected[lang] = {"names": index.display_names, "hover": {key: index.get(key) for key in ids}}
    requests = [
        {}, {"facilityChoices": [{"id": "well"}, {"id": "gift"}]},
        {"boons": [{"id": "SpellDrop", "group": "special", "sourceId": "Selene"}]},
        {"resources": [{"id": "Leaf", "count": 11}, {"id": "Money"}, {"id": "Card"}, {"id": "Unknown"}],
         "rewards": [
             {"id": "Offer", "kind": "trait", "trait": "Leaf", "displayId": "Reward", "group": "exact"},
             {"kind": "trait", "trait": "Root", "family": "arcana", "sourceId": "Card", "group": "exact"},
             {"kind": "trait", "trait": "Unknown", "sourceId": "Echo", "group": "exact", "family": "arcana"},
             {"kind": "trait", "trait": "Unknown", "group": "exact"},
             {"id": "FireBoost"}, {"id": "GemPointsBigDrop"}, None,
         ],
         "currentRunTraits": [{"name": "Leaf", "family": "temporary", "linkedTrait": "Card"},
                              {"name": "FamiliarFrogDamage", "family": "familiar", "sourceId": "Root"}],
         "warnings": ["fixture"], "warningArguments": {"fixture": []}},
    ]
    payload = base / "requests.json"
    payload.write_text(json.dumps(requests))
    projections = [catalog.localize_catalog(row, game) for row in requests]
    main = base / "main.swift"
    main.write_text(HARNESS)
    worker = ROOT / "Modules/hades2/worker"
    binary = base / "text"
    compile_swift_test(modules=[], flags=(), output=binary, harness_sources=[
        worker / "Hades2InstalledText.swift", worker / "Hades2TextIndex.swift", worker / "Hades2TextRendering.swift",
        worker / "Hades2CatalogRules.swift", worker / "Hades2CatalogLocalization.swift", main,
    ])
    command = [binary, game, config.supported_reference_path("ui_terminology.json"), config.DISPLAY_NAME, payload]
    actual = json.loads(launch_fixture(command, journey="hades2_worker_text", provisional=True,
                                       check=True, capture_output=True).stdout)
    assert actual["labels"] == expected, (actual["labels"], expected)
    assert actual["catalog"] == projections, (actual["catalog"], projections)
    print("Hades II Swift installed text: names, hover, catalog projection and source invalidation passed")
