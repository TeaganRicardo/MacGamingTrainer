"""Build disposable test Workers with the same native compiler as the product."""

from __future__ import annotations

from collections.abc import Mapping
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]
BUILD_TOOL = ROOT / "Tools/BuildSupport/run.sh"
WORKER_SCRATCH_ENV = "MGT_FIXTURE_WORKER_CACHE_DIR"


def build_fixture_worker(
    root: Path, game_id: str, output: Path, *, optimize: bool = True, scratch: Path | None = None,
    source_overrides: Mapping[str, str] | None = None,
) -> None:
    root = root.resolve()
    if scratch is None:
        scratch = Path(os.environ.get(WORKER_SCRATCH_ENV) or root / ".build/fixture-workers") / game_id
    env = os.environ.copy()
    if sys.platform == "darwin":
        sdk = env.get("SDKROOT") or env.get("MGT_SWIFT_TEST_WORKER_SDK", "")
        if not sdk or sdk.startswith("/Library/Developer/CommandLineTools/"):
            sdk = subprocess.check_output(["/usr/bin/xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
        env["SDKROOT"] = sdk
    command: list[str | Path] = [
        "bash", BUILD_TOOL, "build-fixture-worker", root, game_id, output.absolute(),
        "release" if optimize else "debug", scratch.absolute(),
    ]
    if not source_overrides:
        subprocess.run(command, env=env, check=True)
        return
    with TemporaryDirectory(prefix="mgt-fixture-worker-overrides-") as directory:
        for index, (name, content) in enumerate(sorted(source_overrides.items())):
            override = Path(directory) / f"override-{index}.swift"
            override.write_text(content, encoding="utf-8")
            command += ["--source-override", name, override]
        subprocess.run(command, env=env, check=True)
