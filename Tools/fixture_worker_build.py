"""Build disposable test Workers with the same native compiler as the product."""

from __future__ import annotations

import os
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
BUILD_TOOL = ROOT / "Tools/BuildSupport/run.sh"
WORKER_SCRATCH_ENV = "MGT_FIXTURE_WORKER_CACHE_DIR"


def build_fixture_worker(
    root: Path, game_id: str, output: Path, *, optimize: bool = True, scratch: Path | None = None,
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
    subprocess.run(["bash", BUILD_TOOL, "build-fixture-worker", root, game_id, output.absolute(),
                    "release" if optimize else "debug", scratch.absolute()], env=env, check=True)


def stage_worker_runtime(root: Path, selection: str, resources: Path, *, plan: Path | None = None) -> None:
    result = subprocess.run(["bash", BUILD_TOOL, "stage-fixture-runtime", root, selection, resources,
                             *([plan] if plan is not None else [])], capture_output=True, text=True)
    if result.returncode:
        raise AssertionError(result.stdout + result.stderr)
