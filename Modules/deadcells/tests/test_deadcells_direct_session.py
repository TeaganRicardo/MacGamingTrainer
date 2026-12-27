# mgt-test: macos
"""Reach an owned Rosetta process through the production Dead Cells Direct Swift worker path, without an installed game.

Also exercises the owner's hand-run test path (--direct-live-test) against the same
test-built production worker binary."""

import json
from pathlib import Path
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests"), str(Path(__file__).parent / "fixtures")]
import build_swift_worker  # noqa: E402
from deadcells_direct import prepare, run  # noqa: E402
from macos_fixture_policy import launch_fixture  # noqa: E402


def main():
    with tempfile.TemporaryDirectory(prefix="dc-", dir="/tmp") as tmp:
        root = Path(tmp).resolve()
        target = prepare(root)
        # Observe the actual Direct receipt at the pack boundary before its
        # public projection drops native-only fields. The test binary still
        # accepts only the production pack's declared commands.
        source = ROOT / "Modules/deadcells/worker/DeadCellsPackSession.swift"
        anchor = '        guard var next = reply.payload["live"] as? Fields else { return }'
        code = source.read_text()
        assert code.count(anchor) == 1
        observed = code.replace(anchor, anchor + r"""
        let path = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HOME"]!)
            .appendingPathComponent("direct-native-observations.jsonl")
        var evidence = try! JSONSerialization.data(withJSONObject: next)
        evidence.append(10)
        let output = try! FileHandle(forWritingTo: path)
        defer { try! output.close() }
        _ = try! output.seekToEnd()
        try! output.write(contentsOf: evidence)
""")
        build_swift_worker.build_worker("deadcells", root / "worker", optimize=False, direct=True,
                                        source_overrides={source.name: observed})
        launch_fixture([sys.executable, __file__, "--owned", str(root), str(target)],
                       journey="deadcells.direct_session", provisional=True, check=True)


if __name__ == "__main__":
    if sys.argv[1:2] == ["--owned"]:
        directory, executable = map(Path, sys.argv[2:])
        print(json.dumps(run(directory, executable, directory / "worker")))
    else:
        main()
