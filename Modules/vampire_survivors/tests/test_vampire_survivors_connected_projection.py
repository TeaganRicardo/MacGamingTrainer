# mgt-test: both
"""Verify connected WorkbenchState speed/multiplier readbacks obey Core's strict decode contract."""

from pathlib import Path
import subprocess
import sys
import tempfile

MODULE = Path(__file__).resolve().parents[1]
ROOT = MODULE.parents[1]
sys.path.insert(0, str(ROOT / "tests"))

from swift_build import build_probe  # noqa: E402


def main() -> None:
    runtime = ROOT / "Sources/Core/Runtime"
    sources = [
        runtime / "TrainerJSON.swift",
        runtime / "BackendWire.swift",
        runtime / "WorkbenchState.swift",
        MODULE / "worker/VampireSurvivorsCatalog.swift",
        MODULE / "worker/Live/VampireSurvivorsSettings.swift",
        MODULE / "tests/fixtures/ConnectedProjectionFixture.swift",
    ]
    flags = ["-parse-as-library"]
    if sys.platform == "linux":
        flags.extend(["-I", str(ROOT / "Native/LinuxWorker")])
    with tempfile.TemporaryDirectory(prefix="mgt-vs-connected-") as temp:
        binary = Path(temp) / "connected_projection"
        build_probe("vampire_survivors_connected_projection", harness_sources=sources,
                    output=binary, flags=flags)
        catalog = MODULE / "evidence/1.17.129-27500607/game_catalog.json"
        result = subprocess.run([str(binary), str(catalog)], check=True, capture_output=True, text=True, timeout=20)
        assert "vampire_survivors_connected_projection_ok" in result.stdout, result.stdout
        print(result.stdout, end="")


if __name__ == "__main__":
    main()
