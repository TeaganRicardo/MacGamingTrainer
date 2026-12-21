"""Reach an owned Rosetta process through the shipping Dead Cells Direct Swift worker, without an installed game.

Also exercises the owner's hand-run test path (--direct-live-test) against the same
shipping worker binary."""

import json
from pathlib import Path
import sys
import tempfile

MGT_PLATFORM = "macos"
ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests"), str(Path(__file__).parent / "fixtures")]
import build_swift_worker  # noqa: E402
from deadcells_direct import prepare, run  # noqa: E402
from macos_fixture_policy import launch_fixture  # noqa: E402


def main():
    with tempfile.TemporaryDirectory(prefix="dc-", dir="/tmp") as tmp:
        root = Path(tmp).resolve()
        target = prepare(root)
        build_swift_worker.build_worker("deadcells", root / "worker", optimize=False, direct=True)
        launch_fixture([sys.executable, __file__, "--owned", str(root), str(target)],
                       journey="deadcells.direct_session", provisional=True, check=True)


if __name__ == "__main__":
    if sys.argv[1:2] == ["--owned"]:
        directory, executable = map(Path, sys.argv[2:])
        print(json.dumps(run(directory, executable, directory / "worker")))
    else:
        main()
