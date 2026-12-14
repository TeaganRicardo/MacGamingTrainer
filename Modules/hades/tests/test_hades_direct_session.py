"""Connect the Hades worker to an owned Rosetta process through Direct, without LLDB or an installed game."""

import json
from pathlib import Path
import sys
import tempfile
from unittest.mock import patch

MGT_PLATFORM = "macos"
ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests"), str(Path(__file__).parent / "fixtures")]
import build_swift_worker
from build_inputs import runtime_source_files
from hades_direct import prepare, run
from macos_fixture_policy import launch_fixture


def main():
    with tempfile.TemporaryDirectory(prefix="h1-", dir="/tmp") as tmp:
        root = Path(tmp).resolve()
        target, _ = prepare(root)
        worker, unavailable = root / "worker", root / "unavailable"
        build_swift_worker.build_worker("hades", worker, optimize=False)
        # The same worker on a Mac without Rosetta's debugserver.
        missing = root / "HadesDebugserver.swift"
        source = (ROOT / "Modules/hades/worker/HadesDebugserver.swift").read_text()
        installed = "/Library/Apple/usr/libexec/oah/debugserver"
        assert source.count(installed) == 1
        missing.write_text(source.replace(installed, str(root / "debugserver")))

        def files(checkout, directory):
            for path in runtime_source_files(checkout, directory):
                yield missing if path.name == missing.name else path

        with patch.object(build_swift_worker, "runtime_source_files", files):
            build_swift_worker.build_worker("hades", unavailable, optimize=False)
        launch_fixture([sys.executable, __file__, "--owned", str(root), str(target)],
                       journey="hades.direct_session", budgets={"hades.direct_session": 90}, check=True)


if __name__ == "__main__":
    if sys.argv[1:2] == ["--owned"]:
        directory, executable = map(Path, sys.argv[2:])
        print(json.dumps(run(directory, executable, directory / "worker", directory / "unavailable")))
    else:
        main()
