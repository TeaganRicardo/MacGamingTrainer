# mgt-test: macos
"""Reach an owned Rosetta process through the production Dead Cells Direct Swift worker path, without an installed game.

Also exercises the retained native diagnostic/revert path against the same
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


def instrumented_session(source: Path) -> str:
    # Capture the same admitted native receipt at the typed Pack boundary, not
    # a retired frontend dictionary. Reuse the scripted native evidence view.
    code = source.read_text()
    anchor = "    private func observe(_ reply: DeadCellsLiveState) {"
    assert code.count(anchor) == 1
    code = code.replace(anchor, r"""
    private func observe(_ reply: DeadCellsLiveState, preferencesPending: Bool = false) {
        var next: Fields = ["phase": reply.phase.rawValue, "rows": []]
        next["pid"] = reply.pid.map { Int($0) }
        if let presentation = reply.presentation, let pid = reply.pid {
            next = presentationEvidence(presentation, pid: pid)
            if preferencesPending { next["preferencesPending"] = true }
        }
        next["metricPreEntry"] = reply.preEntry?.reportValue.foundation
        let path = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HOME"]!)
            .appendingPathComponent("direct-native-observations.jsonl")
        var evidence = try! JSONSerialization.data(withJSONObject: next)
        evidence.append(10)
        let output = try! FileHandle(forWritingTo: path)
        defer { try! output.close() }
        _ = try! output.seekToEnd()
        try! output.write(contentsOf: evidence)
""")
    send = "            observe(reply)"
    assert code.count(send) == 1
    code = code.replace(send, """            observe(reply, preferencesPending: command == .state && params.isEmpty && prefs.preferencesPending)""")
    return code + "\n" + (Path(__file__).parent / "fixtures/ObservationProjection.swift").read_text()


def main():
    with tempfile.TemporaryDirectory(prefix="dc-", dir="/tmp") as tmp:
        root = Path(tmp).resolve()
        target = prepare(root)
        source = ROOT / "Modules/deadcells/worker/DeadCellsPackSession.swift"
        build_swift_worker.build_worker("deadcells", root / "worker", optimize=False, direct=True,
                                        source_overrides={source.name: instrumented_session(source)})
        launch_fixture([sys.executable, __file__, "--owned", str(root), str(target)],
                       journey="deadcells.direct_session", provisional=True, check=True)


if __name__ == "__main__":
    if sys.argv[1:2] == ["--owned"]:
        directory, executable = map(Path, sys.argv[2:])
        print(json.dumps(run(directory, executable, directory / "worker")))
    else:
        main()
