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
        worker, unavailable, variant = root / "worker", root / "unavailable", root / "variant"
        build_swift_worker.build_worker("hades", worker, optimize=False)
        # The same worker on a Mac without Rosetta's debugserver.
        missing = root / "RosettaDebugserver.swift"
        source = (ROOT / "Sources/Backend/Direct/RosettaDebugserver.swift").read_text()
        installed = "/Library/Apple/usr/libexec/oah/debugserver"
        assert source.count(installed) == 1
        missing.write_text(source.replace(installed, str(root / "debugserver")))
        # The same worker with Core's other plan choices: images named by their
        # file, a boundary found from an export, and the process's first thread.
        alternative = root / "HadesDirect.swift"
        source = (ROOT / "Modules/hades/worker/HadesDirect.swift").read_text()
        image = f'.file("{target.name}")'
        for old, new in (("Identity(image: .main,", f"Identity(image: {image},"),
                         ("boundary: .executable(rva: update.rva + boundaryOffset)",
                          f"boundary: .export(updateSymbol, image: {image}, offset: boundaryOffset)"),
                         ('thread: .named("MainThread")', "thread: .first"),
                         ("arguments: [.image(.main),", f"arguments: [.image({image}),")):
            assert source.count(old) == 1, old
            source = source.replace(old, new)
        alternative.write_text(source)

        def substitute(replacement):
            def files(checkout, directory):
                for path in runtime_source_files(checkout, directory):
                    yield replacement if path.name == replacement.name else path
            return patch.object(build_swift_worker, "runtime_source_files", files)

        with substitute(missing):
            build_swift_worker.build_worker("hades", unavailable, optimize=False)
        with substitute(alternative):
            build_swift_worker.build_worker("hades", variant, optimize=False)
        launch_fixture([sys.executable, __file__, "--owned", str(root), str(target)],
                       journey="hades.direct_session", budgets={"hades.direct_session": 90}, check=True)


if __name__ == "__main__":
    if sys.argv[1:2] == ["--owned"]:
        directory, executable = map(Path, sys.argv[2:])
        print(json.dumps(run(directory, executable, directory / "worker", directory / "unavailable",
                             variant=directory / "variant")))
    else:
        main()
