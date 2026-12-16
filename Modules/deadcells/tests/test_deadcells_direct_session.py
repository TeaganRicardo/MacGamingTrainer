"""Reach an owned Rosetta process through the Dead Cells Direct route, without the overlay or an installed game.

The shipping worker has no live route yet (#1359, #1513). This test builds the
same worker sources with DeadCellsDirectRoute supplied, as the switch will. It
also runs the owner's hand-run test path (--direct-live-test), which needs no wiring."""

import json
from pathlib import Path
import sys
import tempfile
from unittest.mock import patch

MGT_PLATFORM = "macos"
ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests"), str(Path(__file__).parent / "fixtures")]
import build_swift_worker  # noqa: E402
from build_inputs import runtime_source_files  # noqa: E402
from deadcells_direct import prepare, run  # noqa: E402
from macos_fixture_policy import launch_fixture  # noqa: E402

UNWIRED = "try self.init(dataDirectory: dataDirectory, live: nil)"
WIRED = "try self.init(dataDirectory: dataDirectory, live: DeadCellsDirectRoute(dataDirectory: dataDirectory))"


def main():
    with tempfile.TemporaryDirectory(prefix="dc-", dir="/tmp") as tmp:
        root = Path(tmp).resolve()
        target = prepare(root)
        wired = root / "DeadCellsWorker.swift"
        source = (ROOT / "Modules/deadcells/worker/DeadCellsWorker.swift").read_text()
        assert source.count(UNWIRED) == 1
        wired.write_text(source.replace(UNWIRED, WIRED))

        def files(checkout, directory):
            for path in runtime_source_files(checkout, directory):
                yield wired if path.name == wired.name else path

        with patch.object(build_swift_worker, "runtime_source_files", files):
            build_swift_worker.build_worker("deadcells", root / "worker", optimize=False)
        launch_fixture([sys.executable, __file__, "--owned", str(root), str(target)],
                       journey="deadcells.direct_session", provisional=True, check=True)


if __name__ == "__main__":
    if sys.argv[1:2] == ["--owned"]:
        directory, executable = map(Path, sys.argv[2:])
        print(json.dumps(run(directory, executable, directory / "worker")))
    else:
        main()
