"""Check Core App batch reuse and failure propagation with a compiler spy."""
import json
import os
from collections import Counter
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory


def check_app_batch(native, root):
    root = Path(root)
    assert json.loads((root / "app.json").read_text())["modules"] == []
    with TemporaryDirectory(prefix="mgt app batch ") as tmp:
        scratch = Path(tmp)
        compiler = scratch / "compiler"
        compiler.write_text(f"#!{sys.executable}\n" + r'''
import fcntl, json, os, pathlib, sys
args = sys.argv[1:]
name = args[args.index("-module-name")+1]
target = args[args.index("-target")+1]
assert "-warnings-as-errors" in args and "-O" in args
assert name in ("TrainerCore", "TrainerApp"), name
jobs = int(args[args.index("-j")+1])
assert jobs == int(os.environ["FIXTURE_CPU"])
assert "-whole-module-optimization" not in args and "-num-threads" not in args
assert not any(arg.endswith(".generated.swift") for arg in args)
if "-emit-module-path" in args:
    pathlib.Path(args[args.index("-emit-module-path")+1]).write_text(name)
if name == "TrainerApp":
    libs = [pathlib.Path(s) for s in args if s.endswith(".a")]
    assert all(s.is_file() for s in libs)
    name += ":" + ",".join(s.read_text() for s in libs)
log = pathlib.Path(os.environ["CALL_LOG"])
def record(stage):
    with log.open("a+") as fp:
        fcntl.flock(fp, fcntl.LOCK_EX)
        print(json.dumps([stage, name, target, jobs]), file=fp, flush=True)

record("start")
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
        count=$((count + 1))
        GENERATED_DIR="$OUTPUT/$count"
        mkdir "$GENERATED_DIR"
        NORMALIZED_MANIFEST="$GENERATED_DIR/selection.json"
        "$BUILD_TOOL" product-selection "$selected" > "$NORMALIZED_MANIFEST"
        MIN_MACOS="$(manifest_field frontend.minimumMacOS)"
        if [[ "$count" == "$#" ]]; then MIN_MACOS=98.0; fi
        "$PYTHON" -c 'import sys,json; p=sys.argv[1]; v=json.load(open(p)); v["frontend"].update(architectures=["arm64"],minimumMacOS=sys.argv[2]); open(p,"w").write(json.dumps(v))' "$NORMALIZED_MANIFEST" "$MIN_MACOS"
        ARCHITECTURES=(arm64)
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
                     "CALL_LOG": str(call_log),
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

        # The Core is reused across both selectors but a deployment target
        # change must invalidate it. Each App still links independently.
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
        # Check the one-job compiler budget too.
        serial = scratch / "serial"
        run_batch(serial, ["all"], budget=1)
        assert (serial / "1/Contents/MacOS/Selected").read_text() == (scratch / "1/Contents/MacOS/Selected").read_text()
        assert not list((serial / "1/Contents/Helpers").glob("*"))
        for failure in ("TrainerCore", "TrainerApp:TrainerCore"):
            output = scratch / ("failed-" + failure)
            events = run_batch(output, ["all"], failure)
            started = [name for stage, name, _, _ in events if stage == "start"]
            if failure == "TrainerCore":
                assert started == ["TrainerCore"], started
            else:
                assert started == ["TrainerCore", "TrainerApp:TrainerCore"], started
            assert not (output / "1/Contents/MacOS/Selected").exists()
    print("native_app_batch_reuses_selected_products_ok")


if __name__ == "__main__":
    check_app_batch(Path(sys.argv[1]).resolve(), Path(__file__).resolve().parents[2])
