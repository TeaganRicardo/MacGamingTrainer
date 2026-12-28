"""Build the shipping Hades II offline Save stack without any live worker commands."""
import sys
from pathlib import Path
from tempfile import TemporaryDirectory

from swiftpm_offline_fixture import build_offline_fixture


MODULE = Path(__file__).resolve().parents[1]
ROOT = MODULE.parents[1]


def compile_journey_worker(output):
    fixtures = MODULE / "tests/fixtures"
    compile_save_fixture(output, [fixtures / name for name in (
        "Hades2JourneyWorker.swift", "Hades2QuestRewardProbe.swift",
        "Hades2InvestigationProbe.swift", "Hades2HistoryVisitProbe.swift",
    )], jsonl=True, history_visits=True)


def compile_save_fixture(output, harness, *, jsonl=False, history_visits=False):
    backend = ROOT / "Sources/Backend"
    runtime = ROOT / "Sources/Core/Runtime"
    worker = MODULE / "worker"
    harness_sources = [
        *(runtime / f"{name}.swift" for name in ("TrainerJSON", "BackendWire", "TrainerTargetExecutable")),
        backend / "WorkerAdapter.swift", backend / "WorkerSave.swift",
        *(backend / "State" / f"{name}.swift" for name in (
            "BackendFiles", "AtomicFilePublication", "BackendTargetProbe", "RuntimeRecovery", "SteamBundleInstall", "WorkerLifecycle",
        )),
        ROOT / "Sources/Core/Save/TrainerSaveRequest.swift",
        *sorted((backend / "Save").glob("*.swift")),
        *(worker / f"{name}.swift" for name in (
            "Hades2Installation", "Hades2InstalledText", "Hades2TextIndex", "Hades2TextRendering",
        )),
        *sorted(worker.glob("Hades2Save*.swift")),
        *([backend / "WorkerMain.swift", backend / "WorkerRouter.swift"] if jsonl else []),
        *harness,
    ]
    flags = []
    if sys.platform == "linux":
        harness_sources.append(backend / "State/LinuxSHA256.swift")
        flags = ["-I", ROOT / "Native/LinuxWorker", "-I", ROOT / "tests/fixtures/linux_compression",
                 "-Xlinker", "-l:liblz4.so.1"]
    if not history_visits:
        build_offline_fixture("hades2_offline_save", modules=[], flags=flags, output=output, harness_sources=harness_sources)
        return
    with TemporaryDirectory(prefix="mgt-hades2-history-visits-") as scratch:
        instrument_history_visits(worker, Path(scratch), harness_sources)
        # Interrupt the real rollback immediately before the inverse target replacement.
        transaction = backend / "Save/SaveTransaction.swift"
        anchor = "        if baseline == nil { try move(name, holding) }"
        code = transaction.read_text()
        assert code.count(anchor) == 1
        intercepted = Path(scratch) / transaction.name
        intercepted.write_text(code.replace(anchor, "        try Hades2RollbackInterruption.beforeReplacement(targetPath)\n" + anchor))
        harness_sources[harness_sources.index(transaction)] = intercepted
        # Observe completed row projections only in the test build, not in the shipping API.
        scenes = worker / "Hades2SaveScenes.swift"
        anchor = "let key = match.key, status = match.status\n            let scene = String(decoding: key, as: UTF8.self)"
        code = scenes.read_text()
        assert code.count(anchor) == 1
        observed = Path(scratch) / scenes.name
        observed.write_text(code.replace(anchor, anchor + "\n            Hades2InvestigationRowProbe.projected?.append(scene)"))
        harness_sources[harness_sources.index(scenes)] = observed
        build_offline_fixture("hades2_history_visits", modules=[], private=True,
                              flags=[*flags, "-D", "HADES2_HISTORY_VISITS"], output=output,
                              harness_sources=harness_sources)


def instrument_history_visits(worker, scratch, sources):
    """Count actual Lua entries examined by the six measured Save operations."""
    loops = {
        "Hades2SaveHistory": (
            ('        for (key, value) in table.entries {', True),
            ('                    for (key, value) in entries {', False),
            ('            for (key, value) in stats.entries {', False),
            ('        for (key, run) in history.entries {', False),
        ),
        "Hades2SaveDocument": (
            ('            for _ in 0..<(array + hash) {', False),
            ('            for (key, value) in entries {', False),
            ('        for (i, entry) in entries.enumerated() {', False),
            ('        for (key, value) in entries {', False),
        ),
        "Hades2SaveAdvanced": (
            ('        for (i, entry) in entries.enumerated() {', False),
            ('        for entry in entries {', False),
            ('        for entry in entries where Key(entry.key) == key.lookup {', False),
        ),
        "Hades2SaveDetail": (('        for (index, entry) in owner.entries.enumerated() {', False),),
        "Hades2SaveCodec": (
            ('        for (key, _) in entries {', False),
        ),
    }
    for name, sites in loops.items():
        source = worker / (name + ".swift")
        code = source.read_text()
        for line, named in sites:
            anchor = "\n" + line + "\n"
            assert code.count(anchor) == 1, (source.name, line)
            indent = line[:len(line) - len(line.lstrip())] + "    "
            call = "Hades2HistoryVisitProbe.visit(isNamed: true)" if named else "Hades2HistoryVisitProbe.visit()"
            # In a filtered child lookup, count all candidates before testing the key.
            guard = ""
            emitted = line
            if " where Key(entry.key) == key.lookup " in line:
                emitted = "        for entry in entries {"
                guard = indent + "guard Key(entry.key) == key.lookup else { continue }\n"
            code = code.replace(anchor, "\n" + emitted + "\n" + indent + call + "\n" + guard)
        instrumented = scratch / source.name
        instrumented.write_text(code)
        sources[sources.index(source)] = instrumented
