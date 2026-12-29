"""Exercise real incremental jobs and the executable they publish, without a Host or game."""

from concurrent.futures import ThreadPoolExecutor
import io
import json
import os
import shlex
import shutil
import subprocess
from math import ceil
from pathlib import Path
import plistlib
from statistics import median
import sys
from tempfile import TemporaryDirectory
from unittest.mock import patch
from time import perf_counter

from portable_worker_fixture import worker_exchange
from reference_module_project import MODULE_ID, create_swift_project
from headless_backend_fixture import journeys as headless_journeys
from reference_save_conformance import check_reopen
from Tools.headless_worker import stage_worker_localizations

MGT_PLATFORM = "both"


def native_tool(project, command, output, *arguments, check=True):
    modes = {"build-development-worker": ["--development"], "build-swift-worker": []}
    result = subprocess.run(
        ["bash", project / "Tools/build_swift_worker.sh", MODULE_ID, "--output", output, *modes[command], *arguments],
        cwd=project, text=True, capture_output=True,
    )
    if check and result.returncode:
        raise AssertionError(result.stdout + result.stderr)
    return result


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
    result = native_tool(project, "build-development-worker", output, *options)
    report = json.loads(result.stdout)
    # Foundation can shorten /private/var to /var once the file exists.
    assert Path(report["worker"]).samefile(output), (report["worker"], output)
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
    # Use the actual Swift compiler and edit the disposable checkout after its
    # parseable compilation jobs exit, before the native builder can publish.
    tools = project / "compiler-probe"
    tools.mkdir()
    compiler = tools / "swiftc"
    real = shlex.quote(shutil.which("swiftc"))
    compiler.write_text(f"""#!/bin/sh
if [ -n "${{MGT_TEST_EDIT_FILE:-}}" ]; then
    for arg in "$@"; do
        if [ "$arg" = "-parseable-output" ]; then
            printf '%s\\n' "$@" > "$MGT_TEST_JOB_LOG.args"
            {real} "$@" 2>"$MGT_TEST_JOB_LOG"
            status=$?
            cat "$MGT_TEST_JOB_LOG" >&2
            if [ "$status" -eq 0 ]; then
                cp "$MGT_TEST_EDIT_BYTES" "$MGT_TEST_EDIT_FILE" || exit 1
            fi
            exit "$status"
        fi
    done
fi
exec {real} "$@"
""")
    compiler.chmod(0o755)
    output = project / "reference-worker"
    adapter = project / "Modules" / MODULE_ID / "worker/ReferenceWorker.swift"
    header = project / "Native" / (
        "LinuxWorker/LinuxWorker.h" if sys.platform == "linux" else "CommandMailbox/SwiftClient/MailboxClient.h"
    )
    replacement = tools / "replacement"
    jobs = tools / "jobs"
    with patch.dict(os.environ, PATH=str(tools) + os.pathsep + os.environ["PATH"]):
        assert build(project)["action"] == "cold"
        good = output.read_bytes()
        for path, contents in ((adapter, with_gold_increment(adapter.read_text(), 1)),
                               (header, header.read_text() + "\n// changed after compilation\n")):
            replacement.write_text(contents)
            with patch.dict(os.environ, MGT_TEST_EDIT_FILE=str(path), MGT_TEST_EDIT_BYTES=str(replacement), MGT_TEST_JOB_LOG=str(jobs)):
                result = native_tool(project, "build-development-worker", output, check=False)
            assert result.returncode and "Worker inputs changed during the build" in result.stderr, result
            assert {"-strict-concurrency=targeted", "-warnings-as-errors"} <= set(
                jobs.with_suffix(".args").read_text().splitlines())
            messages = io.BytesIO(jobs.read_bytes())
            compiled = []
            for line in messages:
                if line.strip().isdigit():
                    job = json.loads(messages.read(int(line)))
                    if job["kind"] == "began" and job["name"] == "compile":
                        compiled += job["inputs"]
            assert bool(compiled) == (path == header), compiled
            assert not (project / ".build/swift-worker" / MODULE_ID / "build.json").exists()
            assert output.read_bytes() == good and exercise(project)[-1]["result"]["gold"] == 17
        assert build(project)["action"] == "cold"
        assert exercise(project)[-1]["result"]["gold"] == 18
        resource = project / "Modules" / MODULE_ID / "resources/Localization/reference_fixture.en.json"
        original = resource.read_bytes()
        replacement.write_bytes(original + b"\n")
        candidate = project / "interrupted-snapshot" / "worker"
        with patch.dict(os.environ, MGT_TEST_EDIT_FILE=str(resource), MGT_TEST_EDIT_BYTES=str(replacement),
                        MGT_TEST_JOB_LOG=str(jobs)):
            result = native_tool(project, "build-development-worker", candidate, "--snapshot-runtime", check=False)
        assert result.returncode and "Worker inputs changed during the build" in result.stderr
        assert not candidate.exists() and not (candidate.parent / "runtime").exists()
        assert exercise(project)[-1]["result"]["gold"] == 18
        resource.write_bytes(original)


def check_runtime_snapshots(project):
    module = project / "Modules" / MODULE_ID
    manifest = module / "module.json"
    original = manifest.read_bytes()
    spec = json.loads(original)
    sources = {"module.json": manifest, **{
        item["destination"]: module / item["source"] for item in spec["appResources"]
    }}
    first = project / "first-snapshot" / "worker"
    second = project / "second-snapshot" / "worker"
    native_tool(project, "build-development-worker", first, "--snapshot-runtime")
    first_files = {name: path.read_bytes() for name, path in sources.items()}
    first_binary = first.read_bytes()
    for name, contents in first_files.items():
        assert (first.parent / "runtime" / name).read_bytes() == contents
    spec["displayName"] = "Second Snapshot"
    manifest.write_text(json.dumps(spec))
    localization = sources["reference_fixture.en.json"]
    locale = localization.read_bytes()
    localization.write_bytes(locale + b"\n")
    native_tool(project, "build-development-worker", second, "--snapshot-runtime")
    assert first.read_bytes() == first_binary
    for name, contents in first_files.items():
        assert (first.parent / "runtime" / name).read_bytes() == contents
        assert (second.parent / "runtime" / name).read_bytes() == sources[name].read_bytes()
    for binary, title in ((first, json.loads(original)["displayName"]), (second, spec["displayName"])):
        with TemporaryDirectory() as home:
            reply, = worker_exchange(binary, binary.parent / "runtime/module.json", Path(home),
                                     [{"id": "hello", "command": "hello"}])
        assert title in json.dumps(reply)
    failed = native_tool(project, "build-development-worker", first, "--snapshot-runtime", check=False)
    assert failed.returncode and "Runtime snapshot already exists" in failed.stderr
    assert first.read_bytes() == first_binary
    for name, contents in first_files.items():
        assert (first.parent / "runtime" / name).read_bytes() == contents
    manifest.write_bytes(original)
    localization.write_bytes(locale)
    print("native_incremental_snapshot_isolation_ok", flush=True)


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
    stage_worker_localizations(module / "module.json", module)
    check_reopen(project, output)
    start = perf_counter()
    native_tool(project, "build-swift-worker", project / "optimized")
    print(f"clean optimized build: {perf_counter() - start:.3f}s")
    assert exercise(project, "optimized") == expected

    # Neither an App edit, an App release nor an unrelated worker should enter this build.
    (project / "Sources/App.swift").write_text("#error(\"Host compiled\")")
    product = plistlib.loads((project / "Info.plist").read_bytes())
    (project / "Info.plist").write_bytes(plistlib.dumps({**product, "CFBundleShortVersionString": "987.6.5"}))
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
    failed = native_tool(project, "build-development-worker", output, check=False)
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
    check_runtime_snapshots(second)


if __name__ == "__main__":
    with TemporaryDirectory(prefix="mgt-swift-worker-") as root:
        run(Path(root).resolve() / "project", 20 if "--benchmark" in sys.argv else 1)
