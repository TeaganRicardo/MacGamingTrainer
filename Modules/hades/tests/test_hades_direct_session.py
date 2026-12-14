"""Prove the Hades worker lease on an owned Rosetta peer without a debugger or installed game."""

import json
from pathlib import Path
import subprocess
import sys
import tempfile
from unittest.mock import patch

MGT_PLATFORM = "macos"
ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests"), str(Path(__file__).parent / "fixtures")]
import build_swift_worker
from build_inputs import runtime_source_files
from hades_direct import FIXTURES, prepare, run
from macos_fixture_policy import launch_fixture


def files(checkout, directory):
    for path in runtime_source_files(checkout, directory):
        yield FIXTURES / "OwnedDirect.swift" if path.name == "HadesWorkerRuntime.swift" else path


def main():
    with tempfile.TemporaryDirectory(prefix="h1-", dir="/tmp") as tmp:
        root = Path(tmp).resolve()
        target, helper = prepare(root)
        worker, cold = root / "worker", root / "cold"
        build_swift_worker.build_worker("hades", worker, optimize=False)
        with patch.object(build_swift_worker, "runtime_source_files", files):
            build_swift_worker.build_worker("hades", cold, optimize=False)
        subprocess.run(["swiftc", ROOT / "tests/fixtures/swift/BootstrapChild.swift", "-o", root / "Child"],
                       check=True, timeout=90)
        launch_fixture([sys.executable, __file__, "--owned", str(root), str(target), str(helper)],
                       journey="hades.direct_session", budgets={"hades.direct_session": 30}, check=True)


if __name__ == "__main__":
    if sys.argv[1:2] == ["--owned"]:
        directory, executable, library = map(Path, sys.argv[2:])
        print(json.dumps(run(directory, executable, library, directory / "cold", directory / "worker")))
    else:
        main()
