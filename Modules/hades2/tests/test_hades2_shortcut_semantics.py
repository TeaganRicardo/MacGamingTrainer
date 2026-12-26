# mgt-test: both
"""Hades II portable shortcut, migration and workbench navigation contracts."""


import json
import re
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
FIXTURES = Path(__file__).with_name("fixtures")
sys.path.insert(0, str(ROOT / "tests"))
from offline_xctest import run_offline_xctest
from swift_fixture_layout import SWIFT_CORE_MODULE, SwiftModule, portable_runtime_core_module


MAIN = (Path(__file__).parent / "fixtures/Hades2ShortcutTests.swift").read_text(encoding="utf-8")


def navigation_inputs(directory):
    trainer_host = (ROOT / "Sources/Core/Host/TrainerHost.swift").read_text()
    assert "TrainerWorkbenchSearchField(" in trainer_host
    assert "resultsPresented" not in trainer_host
    labels = {}
    for language in ("zh-CN", "en"):
        path = ROOT / f"Modules/hades2/frontend/Presentation/Localization/hades2.{language}.json"
        entries = json.loads(path.read_text())["entries"]
        for key, value in entries.items():
            labels.setdefault(key, []).append(value)
        host = (ROOT / f"Resources/Localization/{language}.lproj/Host.strings").read_text()
        for key, value in re.findall(r'^"([^"]+)"\s*=\s*"((?:\\.|[^"\\])*)";', host, re.M):
            labels.setdefault(key, []).append(json.loads('"' + value + '"'))

    input_path = directory / "navigation-labels.json"
    input_path.write_text(json.dumps(labels, ensure_ascii=False), encoding="utf-8")

    workbench_view = (ROOT / "Modules/hades2/frontend/Views/Hades2RoomsSection.swift").read_text()
    assert "specialSearch" not in workbench_view
    assert "inline: true" in workbench_view
    return input_path


with tempfile.TemporaryDirectory(prefix="mgt-hades2-portable-controls-") as temporary:
    directory = Path(temporary)
    main = directory / "main.swift"
    main.write_text(MAIN)
    labels = navigation_inputs(directory)
    # Foundation-only product code for the Linux lane.
    run_offline_xctest("hades2_shortcut_semantics",
        modules=[
            SwiftModule(SWIFT_CORE_MODULE, [
                ROOT / "Sources/Core/Input/HotkeyChord.swift",
                ROOT / "Sources/Core/Input/TrainerShortcutStore.swift",
                ROOT / "Sources/Core/UI/TrainerSemanticIcon.swift",
                ROOT / "Sources/Core/Cheats/TrainerCheatDefinition.swift",
                ROOT / "Sources/Core/UI/TrainerWorkbenchSearch.swift",
            ]),
            SwiftModule("Hades2", [
                ROOT / "Modules/hades2/frontend/Generated/Hades2Feature.generated.swift",
                ROOT / "Modules/hades2/frontend/Hades2Types.swift",
                ROOT / "Modules/hades2/frontend/Hades2Cheats.swift",
                ROOT / "Modules/hades2/frontend/Services/Hades2WorkbenchNavigation.swift",
                ROOT / "Modules/hades2/frontend/Services/Hades2ShortcutStore.swift",
            ], (SWIFT_CORE_MODULE,)),
        ],
        test_sources=[
            ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
            FIXTURES / "ShortcutSemantics.swift",
            FIXTURES / "InvincibilityShortcutMigration.swift",
            FIXTURES / "WorkbenchNavigation.swift",
            main,
        ],
        methods=["testShortcuts", "testInvincibilityMigration", "testNavigation"],
        inputs={"LABELS": labels}, cwd=ROOT,
    )

    # The installed pack's own store, behind the App's start-up preparation.
    installed = directory / "installed.swift"
    installed.write_text("""import XCTest
final class FixtureContracts: XCTestCase {
    func testInstalledAliases() { installedShortcutAliases() }
}
""")
    run_offline_xctest("hades2_installed_shortcuts",
        modules=[SwiftModule(SWIFT_CORE_MODULE, (*portable_runtime_core_module(ROOT).sources,
            ROOT / "Sources/Core/Input/HotkeyChord.swift",
            ROOT / "Sources/Core/Input/TrainerShortcutStore.swift",
            ROOT / "Sources/Core/Pack/TrainerPackShortcuts.swift",
        ))],
        test_sources=[
            ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
            ROOT / "Sources/ProductMigrations.swift",
            FIXTURES / "DeclaredHades2Shortcuts.swift",
            FIXTURES / "InstalledShortcutAliases.swift",
            installed,
        ],
        methods=["testInstalledAliases"], inputs={"WORKBENCH": ROOT / "Modules/hades2/workbench.json"}, cwd=ROOT,
    )
