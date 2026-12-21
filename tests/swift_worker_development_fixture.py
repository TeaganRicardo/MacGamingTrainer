"""Exercise real incremental jobs and the executable they publish, without a Host or game."""

from concurrent.futures import ThreadPoolExecutor
import json
import os
from math import ceil
from pathlib import Path
from statistics import median
import sys
from tempfile import TemporaryDirectory
from unittest.mock import patch
from time import perf_counter

from portable_worker_fixture import worker_exchange
from reference_module_project import MODULE_ID, create_swift_project, tool
from headless_backend_fixture import journeys as headless_journeys
from reference_save_conformance import check_reopen

MGT_PLATFORM = "both"
BUILDER = "build_swift_worker.py"


def with_gold_increment(source: str, amount: int) -> str:
    anchor = "gold = Int(amount)"
    assert source.count(anchor) == 1
    return source.replace(anchor, f"{anchor} + {amount}")


def with_reply_probe(source: str, value: int) -> str:
    """Add a defaulted reply parameter so both Worker callers must rebuild."""
    start = source.index("private enum BackendResultKey: String, CodingKey {")
    end = source.index("/// Shared Core Save reply shape.", start)
    result = source[start:end]
    label = f"workerBuildProbe{value}"
    edits = (
        ("targetScope, result, state, error", "targetScope, result, state, error, workerBuildProbe"),
        ("    let outcome: Outcome", "    let outcome: Outcome\n    let workerBuildProbe: Int"),
        ("         state: BackendFields? = nil, outcome: Outcome) {",
         f"         state: BackendFields? = nil, outcome: Outcome, {label}: Int = {value}) {{"),
        ("        self.outcome = outcome", f"        self.outcome = outcome\n        self.workerBuildProbe = {label}"),
        ("        let fields = try decoder.container(keyedBy: Keys.self)",
         "        let fields = try decoder.container(keyedBy: Keys.self)\n"
         "        workerBuildProbe = try fields.decode(Int.self, forKey: .workerBuildProbe)"),
        ("        try fields.encode(id, forKey: .id)",
         "        try fields.encode(id, forKey: .id)\n"
         "        try fields.encode(workerBuildProbe, forKey: .workerBuildProbe)"),
    )
    for before, after in edits:
        assert result.count(before) == 1, before
        result = result.replace(before, after)
    return source[:start] + result + source[end:]


def build(project, *options):
    output = project / "reference-worker"
    result = tool(project, BUILDER, MODULE_ID, "--development", "--output", output, *options)
    report = json.loads(result.stdout)
    assert report["worker"] == str(output)
    report["compiled"] = {Path(name).name for name in report["compiled"]}
    print(report["action"], sorted(report["compiled"]), "link:", report["linked"], flush=True)
    return report


def exercise(project, binary="reference-worker"):
    module = project / "Modules" / MODULE_ID
    edit = {"id": "3", "command": "set_gold", "params": {"value": 17}}
    with TemporaryDirectory() as home:
        replies = worker_exchange(project / binary, module / "module.json", Path(home), [
            {"id": "1", "command": "hello"}, {"id": "2", "command": "connect"},
            edit, edit, dict(edit, params={"value": 18}), {"id": "4", "command": "status"},
        ])
    assert len(replies) == 6 and replies[2] == replies[3]
    assert replies[4]["error"]["code"] == "duplicate_conflict"
    assert replies[0]["gameID"] == MODULE_ID
    return replies


def check_mid_build_edits(project):
    # Run the actual driver, then edit only the disposable checkout before
    # the builder can accept a no-op or link and publish changed objects.
    probe = project / "Tools/edit_after_compile.py"
    probe.write_text('''
from pathlib import Path
import runpy
import sys
import swift_worker_development as dev

edit = Path(sys.argv.pop(1))
compile_objects = dev.compile_objects

def compile_then_edit(command):
    compiled = compile_objects(command)
    if edit.suffix == ".swift":
        assert not compiled
        source = edit.read_text()
        anchor = "gold = Int(amount)"
        assert source.count(anchor) == 1
        edit.write_text(source.replace(anchor, anchor + " + 1"))
    else:
        assert compiled
        with edit.open("a") as header:
            print("// changed after compilation", file=header)
    return compiled

dev.compile_objects = compile_then_edit
runpy.run_module("build_swift_worker", run_name="__main__")
''')
    output = project / "reference-worker"
    good = output.read_bytes()
    adapter = project / "Modules" / MODULE_ID / "worker/ReferenceWorker.swift"
    header = project / "Native" / (
        "LinuxWorker/LinuxWorker.h" if sys.platform == "linux" else "CommandMailbox/SwiftClient/MailboxClient.h"
    )
    for path in (adapter, header):
        result = tool(project, probe.name, path, MODULE_ID, "--development", "--output", output, check=False)
        assert result.returncode and "Worker inputs changed during the build" in result.stderr, result
        assert not (project / ".build/swift-worker" / MODULE_ID / "build.json").exists()
        assert output.read_bytes() == good and exercise(project)[-1]["result"]["gold"] == 17
    assert build(project)["action"] == "cold"
    assert exercise(project)[-1]["result"]["gold"] == 18


def run(project, repeats):
    module = create_swift_project(project)
    output = project / "reference-worker"
    adapter = module / "worker/ReferenceWorker.swift"
    original = adapter.read_text()
    extra = module / "worker/ToDelete.swift"
    extra.write_text("enum Removed {}\n")
    cold = build(project)
    assert cold["action"] == "cold" and extra.name in cold["compiled"]
    cache = Path(cold["cache"])
    generated = cache / "WorkerBinding.swift"
    stamp = generated.stat().st_mtime_ns
    original_stat = output.stat()
    expected = exercise(project)
    assert expected[-1]["result"]["gold"] == 17
    # Exercise the CLI with the existing clean Reference artifact, before any edits.
    headless_journeys(project.parent, "--implementation", "swift", "--worker", str(output))
    check_reopen(project, output)
    start = perf_counter()
    tool(project, BUILDER, MODULE_ID, "--output", project / "optimized")
    print(f"clean optimized build: {perf_counter() - start:.3f}s")
    assert exercise(project, "optimized") == expected

    # Neither an App edit nor an unrelated worker should enter this build.
    (project / "Sources/App.swift").write_text("#error(\"Host compiled\")")
    other = project / "Modules/other/worker"
    other.mkdir(parents=True)
    (other / "Unused.swift").write_text("#error(\"sibling compiled\")")
    noop = build(project)
    assert noop["action"] == "no-op" and not noop["compiled"] and not noop["linked"]
    assert output.stat().st_ino == original_stat.st_ino
    output.unlink()
    assert build(project)["action"] == "relink" and exercise(project) == expected
    samples = []
    for n in range(1, repeats + 1):
        adapter.write_text(with_gold_increment(original, n))
        edit = build(project)
        assert edit["action"] == "incremental" and edit["compiled"] == {adapter.name}
        assert exercise(project)[-1]["result"]["gold"] == 17 + n
        samples.append(edit)
    assert generated.stat().st_mtime_ns == stamp
    for field in ("compile_seconds", "runnable_seconds"):
        values = sorted(sample[field] for sample in samples)
        print(f"warm {field} n={repeats} p50={median(values):.3f} p95={values[ceil(.95 * repeats) - 1]:.3f}")

    # A new default parameter changes the shared ABI. Its caller must recompile.
    wire = project / "Sources/Core/Runtime/BackendWire.swift"
    wire.write_text(with_reply_probe(wire.read_text(), 1))
    assert {wire.name, "WorkerRouter.swift"} <= build(project)["compiled"]
    assert all(row["workerBuildProbe"] == 1 for row in exercise(project))

    manifest = module / "module.json"
    spec = json.loads(manifest.read_text())
    spec["displayName"] = "Changed Fixture"
    manifest.write_text(json.dumps(spec))
    assert generated.name in build(project)["compiled"]
    assert "Changed Fixture" in json.dumps(exercise(project)[0])
    contract = module / "commands.json"
    rows = json.loads(contract.read_text())
    next(row for row in rows if row["name"] == "status")["timeoutSeconds"] = 7.5
    contract.write_text(json.dumps(rows))
    assert generated.name in build(project)["compiled"]
    assert "case .status: return 7.5" in generated.read_text()

    extra.unlink()
    deleted = build(project)
    assert deleted["action"] == "cold" and extra.name not in deleted["compiled"]
    assert not (cache / "objects/ToDelete.o").exists()
    good = output.read_bytes()
    adapter.write_text('#error("intentional failure")')
    failed = tool(project, BUILDER, MODULE_ID, "--development", "--output", output, check=False)
    assert failed.returncode and "intentional failure" in failed.stderr
    assert output.read_bytes() == good and exercise(project)[-1]["result"]["gold"] == 17 + repeats
    adapter.write_text(original)
    assert build(project)["action"] == "cold"
    assert exercise(project)[-1]["result"]["gold"] == 17

    # Same timestamp, different bytes: the driver's timestamp check alone would skip it.
    stamp = adapter.stat().st_mtime_ns
    adapter.write_text(with_gold_increment(original, 9))
    os.utime(adapter, ns=(stamp, stamp))
    assert build(project)["compiled"] == {adapter.name}
    assert exercise(project)[-1]["result"]["gold"] == 26
    with patch.dict(os.environ, CPATH=str(project / "Native")):
        assert build(project)["action"] == "cold"
        assert build(project)["action"] == "no-op"

    # Distinct checkouts use distinct driver records, even for the same module.
    second = project.parent / "other checkout"
    create_swift_project(second)
    with ThreadPoolExecutor(max_workers=2) as pool:
        a = pool.submit(build, project, "--clean")
        b = pool.submit(build, second)
        assert a.result()["action"] == b.result()["action"] == "cold"
        assert a.result()["cache"] != b.result()["cache"]
    assert exercise(second) == expected and exercise(project)[-1]["workerBuildProbe"] == 1
    check_mid_build_edits(second)


if __name__ == "__main__":
    with TemporaryDirectory(prefix="mgt-swift-worker-") as root:
        run(Path(root).resolve() / "project", 20 if "--benchmark" in sys.argv else 1)
