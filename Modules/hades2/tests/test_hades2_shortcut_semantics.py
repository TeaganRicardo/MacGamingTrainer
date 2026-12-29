# mgt-test: macos
"""Hades II native shortcut, migration and workbench navigation contracts."""


from hades2_test_resources import localization_file
import json
import re
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
FIXTURES = Path(__file__).with_name("fixtures")
sys.path.insert(0, str(ROOT / "tests"))
from offline_xctest import run_offline_xctest


MAIN = (Path(__file__).parent / "fixtures/Hades2ShortcutTests.swift").read_text(encoding="utf-8")


def navigation_inputs(directory):
    trainer_host = (ROOT / "Sources/Core/Host/TrainerHost.swift").read_text()
    assert "TrainerWorkbenchSearchField(" in trainer_host
    assert "resultsPresented" not in trainer_host
    labels = {}
    for language in ("zh-CN", "en"):
        path = localization_file(language)
        entries = json.loads(path.read_text())["entries"]
        for key, value in entries.items():
            labels.setdefault(key, []).append(value)
        host = (ROOT / f"Resources/Localization/{language}.lproj/Host.strings").read_text()
        for key, value in re.findall(r'^"([^"]+)"\s*=\s*"((?:\\.|[^"\\])*)";', host, re.M):
            labels.setdefault(key, []).append(json.loads('"' + value + '"'))

    input_path = directory / "navigation-labels.json"
    input_path.write_text(json.dumps(labels, ensure_ascii=False), encoding="utf-8")

    return input_path


with tempfile.TemporaryDirectory(prefix="mgt-hades2-native-controls-") as temporary:
    directory = Path(temporary)
    main = directory / "main.swift"
    main.write_text(MAIN)
    labels = navigation_inputs(directory)
    run_offline_xctest("hades2_shortcut_semantics",
        core=True,
        test_sources=[
            ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
            ROOT / "Sources/ProductMigrations.swift",
            FIXTURES / "DeclaredHades2Shortcuts.swift",
            FIXTURES / "ShortcutSemantics.swift",
            FIXTURES / "InvincibilityShortcutMigration.swift",
            FIXTURES / "WorkbenchNavigation.swift",
            main,
        ],
        methods=["testShortcuts", "testInvincibilityMigration", "testNavigation"],
        inputs={"LABELS": labels, "WORKBENCH": ROOT / "Modules/hades2/workbench.json", "COMMANDS": ROOT / "Modules/hades2/commands.json"}, cwd=ROOT,
    )

    # The installed pack's own store, behind the App's start-up preparation.
    installed = directory / "installed.swift"
    installed.write_text("""import XCTest
final class FixtureContracts: XCTestCase {
    func testInstalledAliases() { installedShortcutAliases() }
}
""")
    run_offline_xctest("hades2_installed_shortcuts",
        core=True,
        test_sources=[
            ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
            ROOT / "Sources/ProductMigrations.swift",
            FIXTURES / "DeclaredHades2Shortcuts.swift",
            FIXTURES / "InstalledShortcutAliases.swift",
            installed,
        ],
        methods=["testInstalledAliases"], inputs={"WORKBENCH": ROOT / "Modules/hades2/workbench.json"}, cwd=ROOT,
    )
