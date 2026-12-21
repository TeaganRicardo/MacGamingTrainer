"""Hades II portable shortcut, migration and workbench navigation contracts."""

import json
import re
import subprocess
import sys
import tempfile
import traceback
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
FIXTURES = Path(__file__).with_name("fixtures")
sys.path.insert(0, str(ROOT / "tests"))
from swiftpm_offline_fixture import build_offline_fixture
from swift_fixture_layout import SWIFT_CORE_MODULE, SwiftModule


MAIN = """import Foundation

switch CommandLine.arguments[1] {
case "shortcuts":
    shortcutSemantics()
case "invincibility-migration":
    invincibilityShortcutMigration()
case "navigation":
    try workbenchNavigation(labelsURL: URL(fileURLWithPath: CommandLine.arguments[2]))
default:
    fatalError("unknown Hades II control fixture")
}
"""


def navigation(binary, directory):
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
    subprocess.run([binary, "navigation", input_path], check=True)

    workbench_view = (ROOT / "Modules/hades2/frontend/Views/Hades2RoomsSection.swift").read_text()
    assert "specialSearch" not in workbench_view
    assert "inline: true" in workbench_view


with tempfile.TemporaryDirectory(prefix="mgt-hades2-portable-controls-") as temporary:
    directory = Path(temporary)
    main = directory / "main.swift"
    main.write_text(MAIN)
    binary = directory / "hades2-portable-controls"
    # Foundation-only product code for the Linux lane.
    build_offline_fixture("hades2_shortcut_semantics",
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
        harness_sources=[
            ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
            FIXTURES / "ShortcutSemantics.swift",
            FIXTURES / "InvincibilityShortcutMigration.swift",
            FIXTURES / "WorkbenchNavigation.swift",
            main,
        ],
        output=binary, flags=(), cwd=ROOT,
    )
    failures = []
    for case in ("shortcuts", "invincibility-migration", "navigation"):
        try:
            if case == "navigation":
                navigation(binary, directory)
            else:
                subprocess.run([binary, case], check=True)
        except (AssertionError, subprocess.CalledProcessError):
            traceback.print_exc()
            failures.append(case)
    if failures:
        raise SystemExit("Failed Hades II portable controls: " + ", ".join(failures))
