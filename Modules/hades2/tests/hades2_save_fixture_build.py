"""Build the shipping Hades II offline Save stack without any live worker commands."""
from pathlib import Path
from tempfile import TemporaryDirectory

from swift_test_compiler import compile_swift_test


MODULE = Path(__file__).resolve().parents[1]
ROOT = MODULE.parents[1]


def compile_save_fixture(output, harness, *, jsonl=False, history_visits=False):
    backend = ROOT / "Sources/Backend"
    runtime = ROOT / "Sources/Core/Runtime"
    worker = MODULE / "worker"
    harness_sources = [
        *(runtime / f"{name}.swift" for name in ("TrainerJSON", "BackendWire", "TrainerTargetExecutable")),
        backend / "WorkerAdapter.swift", backend / "WorkerSave.swift",
        *(backend / "State" / f"{name}.swift" for name in (
            "BackendFiles", "BackendTargetProbe", "RuntimeRecovery", "SteamBundleInstall",
        )),
        *sorted((backend / "Save").glob("*.swift")),
        *(worker / f"{name}.swift" for name in (
            "Hades2Installation", "Hades2InstalledText", "Hades2TextIndex", "Hades2TextRendering",
        )),
        *sorted(worker.glob("Hades2Save*.swift")),
        *([backend / "WorkerMain.swift", backend / "WorkerRouter.swift"] if jsonl else []),
        *harness,
    ]
    if not history_visits:
        compile_swift_test(modules=[], flags=(), output=output, harness_sources=harness_sources)
        return
    # Count each physical pass through the production named-table loop without
    # adding a hook to shipped code. A moved loop must update the probe.
    source = worker / "Hades2SaveHistory.swift"
    anchor = '        for (key, value) in table.entries {\n'
    code = source.read_text()
    assert code.count(anchor) == 1, "Update the physical History visit probe"
    with TemporaryDirectory(prefix="mgt-hades2-history-visits-") as scratch:
        instrumented = Path(scratch) / source.name
        instrumented.write_text(code.replace(anchor, anchor + "            Hades2HistoryVisitProbe.named += 1\n"))
        harness_sources[harness_sources.index(source)] = instrumented
        compile_swift_test(modules=[], flags=("-D", "HADES2_HISTORY_VISITS"), output=output,
                           harness_sources=harness_sources)
