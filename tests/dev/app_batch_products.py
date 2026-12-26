"""Exercise the App batch via the real planner and worker builder with a compiler spy."""
import json
import os
from collections import Counter
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory


def check_app_batch(native, root):
    root = Path(root)
    ids = json.loads((root / "app.json").read_text())["modules"]
    names = {i: json.loads((root / "Modules" / i / "module.json").read_text())["frontend"]["swiftModule"] for i in ids}
    with TemporaryDirectory(prefix="mgt app batch ") as tmp:
        scratch = Path(tmp)
        compiler = scratch / "compiler"
        compiler.write_text(f"#!{sys.executable}\n" + r'''
import fcntl, json, os, pathlib, sys, time
args = sys.argv[1:]
name = args[args.index("-module-name")+1]
target = args[args.index("-target")+1]
assert "-warnings-as-errors" in args and "-O" in args
worker = name == "MGTWorker"
jobs = 1 if worker else int(args[args.index("-j")+1])
assert ("-whole-module-optimization" in args) == worker
assert "-num-threads" not in args
if "-emit-module-path" in args:
    pathlib.Path(args[args.index("-emit-module-path")+1]).write_text(name)
if name == "MGTWorker":
    name = pathlib.Path(args[args.index("-o")+1]).name.split(".")[0]
    binding = next(pathlib.Path(s) for s in args if s.endswith("/WorkerBinding.swift"))
    assert 'gameID: "' + name[:-7] + '"' in binding.read_text()
elif name == "TrainerApp":
    libs = [pathlib.Path(s) for s in args if s.endswith(".a")]
    assert all(s.is_file() for s in libs)
    name += ":" + ",".join(s.read_text() for s in libs)
log = pathlib.Path(os.environ["CALL_LOG"])
def record(stage):
    with log.open("a+") as fp:
        fcntl.flock(fp, fcntl.LOCK_EX)
        print(json.dumps([stage, name, target, jobs]), file=fp, flush=True)

def wait_for(predicate):
    deadline = time.monotonic() + 10
    while True:
        with log.open() as fp:
            fcntl.flock(fp, fcntl.LOCK_SH)
            rows = [json.loads(line) for line in fp]
        if predicate({row[1] for row in rows if row[0] == "start"}):
            return
        assert time.monotonic() < deadline, (name, rows)
        time.sleep(0.01)

record("start")
if os.environ["SELECTION"] == "all" and os.environ["FIXTURE_CPU"] == "6" and json.loads(os.environ["GAME_NAMES"]):
    # The first Core and Worker compilers must really overlap (neither may
    # finish before the other starts). On six cores the Host's independent
    # games run in pairs, each with two jobs and two reserved Worker slots.
    # A single game reserves one slot and has the rest of the Host's jobs.
    games = json.loads(os.environ["GAME_NAMES"])
    host = 6 - min(2, len(games))
    if name == "TrainerCore" or worker:
        assert jobs == (1 if worker else host)
        wait_for(lambda started: "TrainerCore" in started and any(x.endswith("-worker") for x in started))
    elif name in games:
        assert jobs == (2 if len(games) > 1 else host)
        start = games.index(name) // 2 * 2
        wave = set(games[start:start+2])
        wait_for(lambda started: wave <= started)

if name == os.environ["FAIL_NAME"]:
    record("fail")
    sys.exit(23)
pathlib.Path(args[args.index("-o")+1]).write_text(name)
record("finish")
''')
        compiler.chmod(0o755)
        # Normalize the CPU in the synthetic selections: the hosted Mac is arm64;
        # the Linux machine running this compiler spy may be x86_64.
        script = r'''
set -euo pipefail
source "$ROOT/Tools/build_app_products.sh"
manifest_field() { "$BUILD_TOOL" manifest-field "$NORMALIZED_MANIFEST" "$1"; }
record_build_timing() { :; }
build_many() {
    printf '%s\n' "$MGT_APP_BUILD_BATCH_DIR" > "$OUTPUT/batch-dir"
    local count=0 selected
    for selected in "$@"; do
        BUILD_SELECTION="$selected"
        export SELECTION="$selected"
        count=$((count + 1))
        GENERATED_DIR="$OUTPUT/$count"
        mkdir "$GENERATED_DIR"
        NORMALIZED_MANIFEST="$GENERATED_DIR/selection.json"
        "$BUILD_TOOL" product-selection "$selected" > "$NORMALIZED_MANIFEST"
        MIN_MACOS="$(manifest_field frontend.minimumMacOS)"
        if [[ "$count" == "$#" ]]; then MIN_MACOS=98.0; fi
        "$PYTHON" -c 'import sys,json; p=sys.argv[1]; v=json.load(open(p)); v["frontend"].update(architectures=["arm64"],minimumMacOS=sys.argv[2]); open(p,"w").write(json.dumps(v))' "$NORMALIZED_MANIFEST" "$MIN_MACOS"
        ARCHITECTURES=(arm64)
        MODULE_IDS="$(manifest_field moduleIDs)"
        read -r -a GAME_IDS <<< "$MODULE_IDS"
        CONTENTS="$GENERATED_DIR/Contents" EXECUTABLE=Selected
        build_app_products
    done
}
with_app_build_batch build_many "$@"
'''
        def run_batch(output, selections, failure="", budget=6):
            output.mkdir(exist_ok=True)
            call_log = output / "compiler.jsonl"
            result = subprocess.run(
                ["bash", "-c", script, "exercise", *selections], cwd=root, capture_output=True, text=True,
                env={**os.environ, "ROOT": str(root), "MGT_BUILD_ROOT": str(root), "SDK": "/fixture-sdk",
                     "SWIFTC": str(compiler), "BUILD_TOOL": str(native), "OUTPUT": str(output),
                     "PYTHON": sys.executable, "BUILD_MODE": "release", "DEVELOPMENT_WORKER": "0",
                     "SWIFT_JOBS": str(budget), "FIXTURE_CPU": str(budget),
                     "CALL_LOG": str(call_log), "GAME_NAMES": json.dumps(list(names.values())),
                     "FAIL_NAME": failure}, timeout=90)
            assert (result.returncode != 0) == bool(failure), result
            assert not Path((output / "batch-dir").read_text().strip()).exists(), "batch artifacts escaped their invocation"
            events = [json.loads(row) for row in call_log.read_text().splitlines()]
            active = {}
            for stage, name, target, jobs in events:
                key = name, target
                if stage == "start":
                    assert key not in active
                    active[key] = jobs
                    assert sum(active.values()) <= budget, active
                else:
                    assert active.pop(key) == jobs
            assert not active, active
            failures = [name for stage, name, _, _ in events if stage == "fail"]
            assert failures == ([failure] if failure else []), failures
            return events

        if ids:
            events = run_batch(scratch, ["all", *ids, ":core", ids[0]])
            rows = [(name, target) for stage, name, target, _ in events if stage == "start"]
            # Same minimum => compile each Core/game/Worker once; Host gets its own
            # catalog/link for each selection. Different minimum => recompile all three.
            for target, selections in [("98.0", [[ids[0]]]), (json.loads((root / "app.json").read_text())["minimumMacOS"],
                                                          [ids, *([i] for i in ids), []])]:
                calls = Counter(name for name, triple in rows if triple == f"arm64-apple-macosx{target}")
                games = {i for selection in selections for i in selection}
                expected = Counter(["TrainerCore", *(names[i] for i in games), *(i + "-worker" for i in games)])
                expected.update("TrainerApp:" + ",".join(["TrainerCore", *(names[i] for i in selection)])
                                for selection in selections)
                assert calls == expected, (calls, expected)
            for index, selected in enumerate([ids, *([i] for i in ids), [], [ids[0]]], 1):
                contents = scratch / str(index) / "Contents"
                assert (contents / "MacOS/Selected").read_text() == "TrainerApp:" + ",".join(["TrainerCore", *(names[i] for i in selected)])
                assert sorted(p.read_text() for p in (contents / "Helpers").glob("*")) == sorted(i + "-worker" for i in selected)
        else:
            # The actual default product is now Core-only. Retain the
            # shared-Core batch reuse and deployment invalidation proof,
            # including both selectors, without inventing bundled games.
            events = run_batch(scratch, ["all", ":core", "all"])
            rows = [(name, target) for stage, name, target, _ in events if stage == "start"]
            minimum = json.loads((root / "app.json").read_text())["minimumMacOS"]
            assert Counter(rows) == Counter([
                ("TrainerCore", f"arm64-apple-macosx{minimum}"),
                *[("TrainerApp:TrainerCore", f"arm64-apple-macosx{minimum}")]*2,
                ("TrainerCore", "arm64-apple-macosx98.0"),
                ("TrainerApp:TrainerCore", "arm64-apple-macosx98.0"),
            ])
            for index in range(1, 4):
                contents = scratch / str(index) / "Contents"
                assert (contents / "MacOS/Selected").read_text() == "TrainerApp:TrainerCore"
                assert not list((contents / "Helpers").glob("*"))
        # The same entrypoint works when there is no spare CPU to overlap.
        serial = scratch / "serial"
        run_batch(serial, ["all"], budget=1)
        assert (serial / "1/Contents/MacOS/Selected").read_text() == (scratch / "1/Contents/MacOS/Selected").read_text()
        assert sorted(p.read_text() for p in (serial / "1/Contents/Helpers").glob("*")) == sorted(i + "-worker" for i in ids)

        # Failures must be observed after all already-started compilers have
        # ended: neither a Host failure nor a Worker failure may return success.
        failures = ("TrainerCore", names[ids[0]], ids[0] + "-worker") if ids else ("TrainerCore", "TrainerApp:TrainerCore")
        for failure in failures:
            output = scratch / ("failed-" + failure)
            events = run_batch(output, ["all"], failure)
            workers = {name for stage, name, _, _ in events if stage == "start" and name.endswith("-worker")}
            assert workers == {i + "-worker" for i in ids}, workers
            if not failure.endswith("-worker"):
                assert not (output / "1/Contents/MacOS/Selected").exists()
    print("native_app_batch_reuses_selected_products_ok")


if __name__ == "__main__":
    check_app_batch(Path(sys.argv[1]).resolve(), Path(__file__).resolve().parents[2])
