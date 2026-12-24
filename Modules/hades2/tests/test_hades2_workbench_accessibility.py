# mgt-test: macos
"""Verify target-aware buttons in the mounted workbench, without a game process."""
import os
from pathlib import Path
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))
from macos_fixture_policy import launch_fixture
from swiftpm_offline_fixture import build_offline_fixture


def main():
    with tempfile.TemporaryDirectory(prefix="mgt-hades2-accessibility-") as directory:
        temp = Path(directory)
        for lang in ("en", "zh-CN"):
            target = temp / f"{lang}.lproj"
            target.mkdir()
            (target / "Host.strings").write_bytes((ROOT / "Resources/Localization" / target.name / "Host.strings").read_bytes())
        binary = temp / "fixture"
        build_offline_fixture("hades2_workbench_accessibility", games=("hades2",), output=binary, cwd=ROOT,
            harness_sources=[
                ROOT / "tests/fixtures/swift/TrainerBackendFixture.swift",
                ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
                ROOT / "tests/fixtures/swift/NativeAccessibility.swift",
                Path(__file__).with_name("fixtures") / "Hades2WorkbenchAccessibility.swift",
            ])
        home = temp / "home"
        home.mkdir()
        result = launch_fixture([str(binary), str(temp)], cwd=ROOT,
            env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home), MGT_MODULE_RESOURCES_ROOT=str(temp)),
            journey="hades2.workbench_accessibility", budgets={}, provisional=True,
            text=True, capture_output=True)
        if result.returncode or "hades2_workbench_accessibility_ok" not in result.stdout:
            raise SystemExit(result.stdout + "\n" + result.stderr)
        print(result.stdout.strip())


if __name__ == "__main__":
    main()
