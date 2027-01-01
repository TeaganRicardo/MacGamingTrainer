# mgt-test: both
"""Page readings, requests and receipts, checked against Core's own reply decoder."""

import json
from pathlib import Path
import subprocess
import sys
import tempfile

MODULE = Path(__file__).resolve().parents[1]
ROOT = MODULE.parents[1]
sys.path.insert(0, str(ROOT / "tests"))

from swift_build import build_probe  # noqa: E402


def command_list() -> str:
    names = [row["name"] for row in json.loads((MODULE / "commands.json").read_text(encoding="utf-8"))]
    cases = []
    for name in names:
        head, *rest = name.replace(".", "_").split("_")
        cases.append(f'    case {head}{"".join(part.capitalize() for part in rest)} = "{name}"')
    return "enum SelectedWorkerCommand: String {\n" + "\n".join(cases) + "\n}\n"


def main() -> None:
    runtime = ROOT / "Sources/Core/Runtime"
    live = MODULE / "worker/Live"
    flags = ["-parse-as-library"]
    if sys.platform == "linux":
        flags.extend(["-I", str(ROOT / "Native/LinuxWorker")])
    with tempfile.TemporaryDirectory(prefix="mgt-vs-connected-") as temp:
        commands = Path(temp) / "SelectedWorkerCommand.swift"
        commands.write_text(command_list(), encoding="utf-8")
        binary = Path(temp) / "connected_projection"
        build_probe("vampire_survivors_connected_projection", harness_sources=[
            *(runtime / f"{name}.swift" for name in ("TrainerJSON", "BackendWire", "WorkbenchState")),
            MODULE / "worker/VampireSurvivorsCatalog.swift",
            *(live / f"VampireSurvivors{name}.swift" for name in ("NativeStatus", "Settings", "Request", "Projection")),
            commands,
            MODULE / "tests/fixtures/ConnectedProjectionFixture.swift",
        ], output=binary, flags=flags)
        result = subprocess.run(
            [str(binary), str(MODULE / "evidence/1.17.129-27500607/game_catalog.json"), str(MODULE / "workbench.json")],
            capture_output=True, text=True, timeout=20)
        assert result.returncode == 0, result.stderr
        assert "vampire_survivors_connected_projection_ok" in result.stdout, result.stdout
        print(result.stdout, end="")


if __name__ == "__main__":
    main()
