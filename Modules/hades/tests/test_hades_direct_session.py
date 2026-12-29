# mgt-test: macos
"""Connect the Hades worker to an owned Rosetta process through Direct, without LLDB or an installed game."""

import json
from pathlib import Path
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests"), str(Path(__file__).parent / "fixtures")]
import build_swift_worker
from fixture_worker_build import build_fixture_worker
from hades_direct import prepare, run
from macos_fixture_policy import launch_fixture


def main():
    with tempfile.TemporaryDirectory(prefix="h1-", dir="/tmp") as tmp:
        root = Path(tmp).resolve()
        target, _ = prepare(root, process_name="mgt-h1-peer")
        worker, unavailable, variant = root / "worker", root / "unavailable", root / "variant"
        build_fixture_worker(ROOT, "hades", worker, optimize=False)
        # The same worker on a Mac without Rosetta's debugserver.
        source = (ROOT / "Sources/Backend/Direct/RosettaDebugserver.swift").read_text()
        installed = "/Library/Apple/usr/libexec/oah/debugserver"
        assert source.count(installed) == 1
        missing_source = source.replace(installed, "debugserver")
        # The same worker with Core's other plan choices: images named by their
        # file, a boundary found from an export, and the process's first thread.
        source = (ROOT / "Modules/hades/worker/HadesDirect.swift").read_text()
        image = f'.file("{target.name}")'
        for old, new in (("guard let update = table.symbols[updateSymbol] else",
                          "guard table.symbols[updateSymbol] != nil else"),
                         ("Identity(image: .main,", f"Identity(image: {image},"),
                         ("boundary: .executable(rva: update.rva + boundaryOffset)",
                          f"boundary: .export(updateSymbol, image: {image}, offset: boundaryOffset)"),
                         ('thread: .named("MainThread")', "thread: .first"),
                         ("arguments: [.image(.main),", f"arguments: [.image({image}),")):
            assert source.count(old) == 1, old
            source = source.replace(old, new)
        build_swift_worker.build_worker(
            "hades", unavailable, optimize=False,
            source_overrides={"RosettaDebugserver.swift": missing_source},
        )
        # This variant also stages one competing journal reservation after
        # session-level admission, immediately before the real clock call.
        # No interleaving sleeps or production test hooks are needed.
        clock_source = (ROOT / "Modules/hades/worker/HadesResidentMailbox.swift").read_text()
        clock_call = "        return try HadesMailboxClock.currentSpeed(on: lease, endpoint: endpoint, lifetime: lifetime, journal: journal)"
        assert clock_source.count(clock_call) == 1
        clock_source = clock_source.replace(clock_call, '''        if FileManager.default.fileExists(atPath: "clock-journal-race") {
            let competing = RuntimeRecoveryJournal(path: journal.path, codec: journal.codec)
            _ = try competing.begin(lifetime, method: "fixture_clock_race")
            try Data(contentsOf: journal.path).write(to: journal.path.appendingPathExtension("fixture-before"))
        }
''' + clock_call)
        build_swift_worker.build_worker(
            "hades", variant, optimize=False,
            source_overrides={"HadesDirect.swift": source, "HadesResidentMailbox.swift": clock_source},
        )
        launch_fixture([sys.executable, __file__, "--owned", str(root), str(target)],
                       journey="hades.direct_session", budgets={"hades.direct_session": 90}, check=True)


if __name__ == "__main__":
    if sys.argv[1:2] == ["--owned"]:
        directory, executable = map(Path, sys.argv[2:])
        print(json.dumps(run(directory, executable, directory / "worker", directory / "unavailable",
                             variant=directory / "variant")))
    else:
        main()
