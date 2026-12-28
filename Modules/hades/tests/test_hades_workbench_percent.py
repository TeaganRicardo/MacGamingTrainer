#!/usr/bin/env python3
"""Run the Hades I offline preference and workbench XCTest in the module CI lane."""

import json
import os
from pathlib import Path
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))
from offline_xctest import run_offline_xctest
from swift_fixture_layout import (
    SWIFT_CORE_MODULE,
    SwiftModule,
    generate_command_fixture,
    portable_linux_flags,
    portable_runtime_core_module,
)

HADES_PREFERENCE_METHODS = [
    "testPackReadingsFollowTheirOwnerNotDetachedPlaceholders",
    "testMetricGrantOnlyCoversProvenOwnerAndActualCoefficient",
    "testPackAcquisitionAndCurrentEffectsUseActualCatalogAndPhysicalInstance",
    "testPackNativeProbabilityAndWaitingAreDistinctReadbacks",
    "testPackRoomAndBoonControlsReturnExistingActionArguments",
    "testPackExitChoicesKeepPerDoorDefaultsAndOpaqueLease",
    "testPackOccurrenceRetainsAndCancelsTheExactReportedLease",
    "testNativeFloat32SpeedContinuesExactPercentageShortcuts",
    "testPackShortcutFeedbackUsesReceiptOwnerAndEffect",
    "testPackSuccessfulHubWarningUsesExactHeroAndOwnedEffect",
    "testPermanentResourceStateBelongsToTheLoadedSaveNotTheActiveHero",
    "testMetricLockReceiptsAndReleasePreserveTheConfiguredValue",
    "testOfflineCatalogAndLegacyPreferenceFactors",
    "testBilingualGlobalResourceSearchUsesActualDeclaredCatalog",
    "testReleasedShortcutSlotsConflictsAndPersistenceOnDeclaredPack",
    "testCommandFlags",
]

if __name__ == "__main__":
    module = ROOT / "Modules/hades"
    core = SwiftModule(
        SWIFT_CORE_MODULE,
        (
            *portable_runtime_core_module(ROOT).sources,
            ROOT / "Sources/Core/Input/HotkeyChord.swift",
            ROOT / "Sources/Core/Input/TrainerJSONNumericInput.swift",
            ROOT / "Sources/Core/Input/TrainerShortcutStore.swift",
            ROOT / "Sources/Core/Pack/TrainerPackSearchEntry.swift",
            ROOT / "Sources/Core/Pack/TrainerPackShortcuts.swift",
            ROOT / "Sources/Core/Runtime/TrainerTargetExecutable.swift",
            ROOT / "Sources/Core/Runtime/WorkbenchState.swift",
            ROOT / "Sources/Core/UI/TrainerWorkbenchSearch.swift",
        ),
    )
    os.environ["MGT_HADES_PACK_FIXTURE_ROOT"] = str(module)
    os.environ["MGT_WORKER_LOCALIZATION_FILES"] = json.dumps(
        [str(p) for p in sorted((module / "presentation/Localization").glob("*.json"))]
    )
    with tempfile.TemporaryDirectory(prefix="mgt-hades-workbench-percent-") as scratch:
        selected_command = generate_command_fixture(module, Path(scratch) / "commands")
        run_offline_xctest(
            "hades_workbench_percent",
            test_class="HadesPreferenceTests",
            methods=HADES_PREFERENCE_METHODS,
            modules=[core],
            test_sources=[
                ROOT / "Sources/Backend/State/BackendFiles.swift",
                ROOT / "Sources/Backend/State/LinuxSHA256.swift",
                ROOT / "Sources/Backend/State/OpaqueProfile.swift",
                ROOT / "Sources/Backend/State/ProfileStore.swift",
                ROOT / "Sources/Backend/State/VersionedDocumentStore.swift",
                ROOT / "Sources/Backend/WorkerAdapter.swift",
                ROOT / "tests/fixtures/PercentPathExpectations.swift",
                ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
                module / "worker/HadesCatalog.swift",
                module / "worker/HadesPackReadings.swift",
                module / "worker/HadesPreferences.swift",
                selected_command,
                Path(__file__).with_name("fixtures") / "HadesPreferenceTests.swift",
            ],
            support_flags=portable_linux_flags(ROOT),
            inputs={"ROOT": ROOT},
            cwd=ROOT,
        )
