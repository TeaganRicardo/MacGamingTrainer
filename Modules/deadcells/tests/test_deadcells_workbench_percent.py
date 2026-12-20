#!/usr/bin/env python3
"""Dead Cells structured numeric inputs: declared UI units and untouched legacy storage."""
import csv
from dataclasses import replace
from decimal import Decimal
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

MGT_PLATFORM = "both"
ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))
from macos_fixture_policy import FixtureWorker, launch_fixture
from numeric_catalog_fixtures import worker_preference_sources
from swift_test_compiler import SWIFT_CORE_MODULE, SwiftModule, compile_swift_test, harness_layout, portable_runtime_core_module

MODULE = ROOT / "Modules/deadcells"
FIXTURES = Path(__file__).with_name("fixtures")

HARNESS = r"""
import CoreFoundation
import Foundation
import TrainerCore
@testable import DeadCellsPercentFixture

@main struct CheckDeadCellsPercents {
    static func main() throws {
        let controls = [("movementSpeed", DeadCellsWorkbenchPercent.movement),
                        ("damageMultiplier", DeadCellsWorkbenchPercent.damage),
                        ("cellsMultiplier", DeadCellsWorkbenchPercent.cells)]
        let nativeChances: [String: NumericCatalogUnit] = [
            "equipmentDropChance": .nativeIntegerProbability, "extraFoodDropChance": .nativeIntegerProbability,
            "extraGemDropChance": .nativeIntegerProbability, "blueprintDropChance": .nativeIntegerProbability,
        ]
        let actualChances = Set(DeadCellsCheats.runSettings.map(\.id))
        precondition(actualChances == Set(nativeChances.keys),
                     "deadcells: occurrence inventory; expected \(nativeChances.keys.sorted()), got \(actualChances.sorted())")
        let percent = Dictionary(uniqueKeysWithValues: controls + [("gameSpeed", .wholeGameSpeed)])
        let host = DeadCellsCheats.catalog
        checkNumericCatalog("deadcells", host, percent: percent, other: nativeChances)
        let hostSettings = Set(host.definitions(ofKind: .value).map(\.id))
        let workerSettings = Set(DeadCellsPreferences.defaults.compactMap { key, raw -> String? in
            guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            return key
        })
        precondition(hostSettings == workerSettings,
                     "deadcells: numeric settings; Host \(hostSettings.sorted()), Worker \(workerSettings.sorted()).")
        var preferences = DeadCellsPreferences()
        for id in nativeChances.keys.sorted() {
            precondition(preferences.desired[id] as? Int == -1, "\(id): missing native default")
            _ = try preferences.set(["feature": id, "value": 0])
            precondition(preferences.desired[id] as? Int == 0, "\(id): zero was conflated with native")
            _ = try preferences.set(["feature": id, "value": -1])
            precondition(preferences.desired[id] as? Int == -1, "\(id): native was not restored")
        }
        let move = try DeadCellsWorkbenchPercent.movement.parse("150%")
        _ = try preferences.set(["feature": "movementSpeed", "value": move])
        precondition(preferences.desired["movementSpeed"] as? Double == 1.5)
        for (id, wrong) in [("movementSpeed", 150.0), ("cellsMultiplier", 1.5)] {
            do {
                _ = try preferences.set(["feature": id, "value": wrong])
                fatalError("deadcells: \(id) accepted \(wrong) in its stored units")
            } catch let error as WorkerFailure {
                precondition(error.code == "invalid_value")
            }
        }
        for (id, field) in controls {
            precondition(field.binding?.valueID == id && field.binding?.toggleID == nil)
        }
        for field in [DeadCellsWorkbenchPercent.movement, DeadCellsWorkbenchPercent.damage] {
            for (input, encoded) in [("25%", 0.25), ("", 1), ("125%", 1.25), ("300%", 3)] {
                let actual = try field.parse(input)
                precondition(actual == encoded)
                if !input.isEmpty { precondition(field.display(encoded) == input) }
            }
            for text in ["24%", "125.5%", "301%", "2×"] { precondition((try? field.parse(text)) == nil) }
            precondition(field.display(1.125) == "112.5%")
            precondition(field.display(2.675) == "267.5%")
        }
        let cells = DeadCellsWorkbenchPercent.cells
        for (input, encoded) in [("", 1), ("100%", 1), ("200%", 2), ("2000%", 20)] {
            let actual = try cells.parse(input)
            precondition(Int(exactly: actual) == encoded)
        }
        for text in ["99%", "150%", "2100%"] { precondition((try? cells.parse(text)) == nil) }
        var migrated = Dictionary(uniqueKeysWithValues: controls)
        migrated["gameSpeed"] = .wholeGameSpeed
        try checkWorkbenchMatrix("deadcells", fields: migrated)
        try checkHistoricalPercentPreferences()
        print("deadcells_workbench_percent_ok")
    }
}
"""

def check_offline_matrix():
    # Keep the two domains distinct. Do not infer a percent from an arbitrary JSON key.
    with (ROOT / "tests/fixtures/percent_migration_paths.tsv").open() as source:
        matrix = list(csv.DictReader(source, delimiter="\t"))
    keys = {(r["module"], r["surface"], r["id"]) for r in matrix}
    assert len(keys) == len(matrix), "duplicate percent matrix path"
    rows = [r for r in matrix if r["module"] == "deadcells"]
    data = ROOT / "Modules/deadcells/data"
    rules = json.loads((data / "workshop/rules.json").read_text(), parse_float=Decimal)
    observed = {r["name"]: (r["operation"], r["minimum"] * 100, r["maximum"] * 100)
                for r in rules if r["operation"] in {"scale", "chance", "discount"}}
    expected = {r["id"]: (r["meaning"], Decimal(r["minPercent"]), Decimal(r["maxPercent"]))
                for r in rows if r["surface"] == "workshop"}
    assert observed == expected, "Workshop percent IDs, operations or bounds changed"
    assert all(r["unit"] == "factor" and r["stepPercent"] == "-"
               and r["basis"] == "deadcells.workshop." + r["id"]
               for r in rows if r["surface"] == "workshop")
    settings = json.loads((data / "editor/settings_fields.json").read_text(), parse_float=Decimal)
    observed = {r["name"]: (r["minimum"] * 100, r["maximum"] * 100)
                for r in settings["assist"] if r["kind"] == "number"}
    for domain in ("assist", "assistCurrent"):
        expected = {r["id"]: (Decimal(r["minPercent"]), Decimal(r["maxPercent"]))
                    for r in rows if r["surface"] == domain}
        assert observed == expected, f"{domain}: review the classification or bounds of numeric Assist fields"
        assert all(r["unit"] == "factor" and r["meaning"] == "relativeScale"
                   and r["basis"] == r["id"] and r["stepPercent"] == "-"
                   for r in rows if r["surface"] == domain)


def check_native_offline_percent(directory):
    worker = directory / "offline-settings.py"
    shutil.copyfile(FIXTURES / "OfflineWorkbenchPercentPeer.py", worker)
    for language in ("en", "zh-CN"):
        lproj = f"{language}.lproj"
        (directory / lproj).mkdir()
        shutil.copyfile(ROOT / "Resources/Localization" / lproj / "Host.strings",
                        directory / lproj / "Host.strings")
    tables = directory / "Modules/deadcells"
    tables.mkdir(parents=True)
    for locale in (MODULE / "frontend/Presentation/Localization").glob("deadcells.*.json"):
        shutil.copyfile(locale, tables / locale.name)
    binary = compile_swift_test(
        modules=harness_layout(("deadcells",), directory / "generated"), output=directory / "offline-percent",
        cwd=ROOT, harness_sources=[
            ROOT / "tests/fixtures/swift/TrainerBackendFixture.swift",
            ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
            ROOT / "tests/fixtures/swift/NativeAccessibility.swift",
            ROOT / "tests/fixtures/swift/NativeSpeedDrag.swift",
            FIXTURES / "OfflineWorkbenchPercentJourney.swift",
        ],
    )
    home = directory / "home"
    home.mkdir()
    manifest = json.loads((MODULE / "module.json").read_bytes())
    result = launch_fixture(
        [str(binary), FixtureWorker(sys.executable), str(worker)], cwd=directory,
        env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home), MGT_MODULE_RESOURCES_ROOT=str(directory),
                 MGT_FIXTURE_HOST_PROTOCOL="6", MGT_FIXTURE_MODULE_PROTOCOL=str(manifest["protocolVersion"])),
        journey="deadcells.offline_workbench_percent", provisional=True, text=True, capture_output=True,
    )
    assert result.returncode == 0 and "deadcells_native_offline_numeric_no_write_ok" in result.stdout.splitlines(), (
        result.stdout, result.stderr, (directory / "numeric-requests.jsonl").read_text()
        if (directory / "numeric-requests.jsonl").exists() else "",
    )
    if os.environ.get("GITHUB_ACTIONS") == "true" and os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted":
        assert "deadcells_native_speed_preview_return_no_write_ok" in result.stdout.splitlines(), result.stdout
    print(result.stdout.strip())


if __name__ == "__main__":
    check_offline_matrix()
    frontend = MODULE / "frontend"
    core = portable_runtime_core_module()
    with tempfile.TemporaryDirectory(prefix="mgt-deadcells-workbench-percent-") as temp:
        directory = Path(temp)
        main = directory / "main.swift"
        main.write_text(HARNESS, encoding="utf-8")
        worker = worker_preference_sources("deadcells", "DeadCells", directory)
        worker.append(ROOT / "Sources/Backend/State/BackendFiles.swift")
        flags = ["-parse-as-library"]
        binary = compile_swift_test(
            modules=[
                replace(core, sources=core.sources + (
                    ROOT / "Sources/Core/Cheats/TrainerCheatDefinition.swift",
                    ROOT / "Sources/Core/UI/TrainerSemanticIcon.swift",
                )),
                SwiftModule("DeadCellsPercentFixture", (
                    frontend / "Generated/DeadCellsCommand.generated.swift", frontend / "DeadCellsCheats.swift",
                    frontend / "Sections/DeadCellsWorkbenchPercent.swift",
                ), (SWIFT_CORE_MODULE,)),
            ],
            harness_sources=[
                main, ROOT / "tests/fixtures/PercentPathExpectations.swift",
                ROOT / "tests/fixtures/swift/NumericCatalogCoverage.swift", *worker,
                FIXTURES / "OfflineWorkbenchPreferences.swift",
            ],
            output=directory / "test", cwd=ROOT, flags=flags,
        )
        subprocess.run([binary, ROOT / "tests/fixtures/percent_migration_paths.tsv"], check=True)
        if sys.platform == "darwin":
            check_native_offline_percent(directory)
