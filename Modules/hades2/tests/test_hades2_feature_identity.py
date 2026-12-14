
import shutil
import subprocess
import tempfile
from pathlib import Path
import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tests"))
from swift_test_compiler import SwiftModule, compile_swift_test

ROOT = Path(__file__).resolve().parents[3]
swiftc = shutil.which("swiftc")
if not swiftc:
    raise SystemExit("swiftc required for Hades II feature identity test")

harness = r'''
import Foundation

let durableShortcutFeatures = Set(ShortcutAction.allCases.compactMap(\.featureKey))
precondition(durableShortcutFeatures == Set(Hades2FeatureKey.allCases))

precondition(ShortcutAction.invincibility.featureKey == .invincibility)
precondition(ShortcutAction.infiniteHealth.featureKey == .infiniteHealth)
precondition(ShortcutAction.boonRarityEnabled.featureKey == .boonRarityEnabled)
precondition(ShortcutAction.forceEnableRerolls.featureKey == .forceEnableRerolls)
precondition(ShortcutAction.moneyMultiplierEnabled.featureKey == .moneyMultiplierEnabled)
precondition(ShortcutAction.resourceMultiplierEnabled.featureKey == .resourceMultiplierEnabled)
precondition(ShortcutAction(rawValue: "forceLegendary") == nil)
precondition(ShortcutAction(rawValue: "forceDuo") == nil)
precondition(ShortcutAction.spawnOlympian.featureKey == nil)
precondition(ShortcutAction.disableAll.featureKey == nil)

let patch = Hades2StatePatch([
    "desiredFeatures": [
        "invincibility": true,
        "gardenQoL": false,
        "damageEnabled": true,
        "infiniteMoney": false,
        "unknownFeature": true,
    ],
    "activeFeatures": [
        "invincibility": true,
        "gameSpeed": true,
    ],
])
precondition(patch.desiredFeatures?[.invincibility] == true)
precondition(patch.desiredFeatures?[.infiniteMoney] == false)
precondition(patch.desiredFeatures?.count == 2)
precondition(patch.activeFeatures?["invincibility"] == true)
precondition(patch.activeFeatures?["gameSpeed"] == true)

let featureErrorPatch = Hades2StatePatch([
    "featureErrors": ["invincibility": "runtime failed"],
])
precondition(featureErrorPatch.featureErrors.isPresent)
precondition(featureErrorPatch.featureErrors.value?["invincibility"] == "runtime failed")

let sparsePatch = Hades2StatePatch([:])
precondition(!sparsePatch.featureErrors.isPresent)

let explicitClearPatch = Hades2StatePatch([
    "featureErrors": [String: String](),
])
precondition(explicitClearPatch.featureErrors.isPresent)
precondition(explicitClearPatch.featureErrors.value?.isEmpty == true)

print("hades2_feature_identity_ok")
'''

with tempfile.TemporaryDirectory(prefix="mgt-feature-identity-") as td:
    main = Path(td) / "main.swift"
    main.write_text(harness, encoding="utf-8")
    binary = Path(td) / "feature-identity-test"
    # Portable: the Linux lane has no SwiftUI/AppKit, so this compiles only these
    # Foundation-level files.
    compile_swift_test(
        modules=[
            SwiftModule("TrainerCore", [
                ROOT / "Sources/Core/UI/Components/TrainerProfileSelection.swift",
                ROOT / "Sources/Core/Runtime/TrainerJSON.swift", ROOT / "Sources/Core/Runtime/BackendWire.swift",
            ]),
            SwiftModule("Hades2", [
                ROOT / "Modules/hades2/frontend/Generated/Hades2Feature.generated.swift",
                ROOT / "Modules/hades2/frontend/Hades2Types.swift",
                ROOT / "Modules/hades2/frontend/Hades2BackendState.swift",
            ], dependencies=("TrainerCore",)),
        ],
        harness_sources=[main], output=binary, flags=(), swiftc=swiftc, cwd=ROOT,
    )
    subprocess.run([str(binary)], check=True)
