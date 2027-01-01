"""Check independent Core compilation and failure propagation with a compiler spy."""
import json
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory


def check_app_product(native, root):
    root = Path(root)
    with TemporaryDirectory(prefix="mgt app product ") as tmp:
        scratch = Path(tmp)
        compiler = scratch / "compiler"
        compiler.write_text(f"#!{sys.executable}\n" + r'''
import json, os, pathlib, sys
args = sys.argv[1:]
name = args[args.index("-module-name")+1]
target = args[args.index("-target")+1]
assert {"-strict-concurrency=targeted", "-warnings-as-errors", "-O"} <= set(args)
assert name in ("TrainerCore", "TrainerApp"), name
jobs = int(args[args.index("-j")+1])
assert jobs == int(os.environ["FIXTURE_CPU"])
assert "-whole-module-optimization" not in args and "-num-threads" not in args
assert not any(arg.endswith(".generated.swift") for arg in args)
if "-emit-module-path" in args:
    pathlib.Path(args[args.index("-emit-module-path")+1]).write_text(name)
if name == "TrainerApp":
    libs = [pathlib.Path(s) for s in args if s.endswith(".a")]
    assert libs and all(s.is_file() for s in libs)
    assert "-force_load" in args
    name += ":" + ",".join(s.read_text() for s in libs)
log = pathlib.Path(os.environ["CALL_LOG"])
def record(stage):
    with log.open("a+") as fp:
        print(json.dumps([stage, name, target, jobs]), file=fp, flush=True)

record("start")
if name == os.environ["FAIL_NAME"]:
    record("fail")
    sys.exit(23)
pathlib.Path(args[args.index("-o")+1]).write_text(name)
record("finish")
''')
        compiler.chmod(0o755)
        script = r'''
set -euo pipefail
source "$ROOT/Tools/build_app_products.sh"
manifest_field() { "$BUILD_TOOL" manifest-field "$NORMALIZED_MANIFEST" "$1"; }
record_build_timing() { :; }
BUILD_SELECTION=:core
GENERATED_DIR="$OUTPUT"
NORMALIZED_MANIFEST="$OUTPUT/selection.json"
"$BUILD_TOOL" product-selection "$BUILD_SELECTION" > "$NORMALIZED_MANIFEST"
MIN_MACOS="$(manifest_field frontend.minimumMacOS)"
ARCHITECTURES=(arm64)
CONTENTS="$GENERATED_DIR/Contents" EXECUTABLE=Selected
build_app_products
'''
        minimum = json.loads((root / "app.json").read_text())["minimumMacOS"]
        target = f"arm64-apple-macosx{minimum}"

        def run(name, budget=6, failure=""):
            output = scratch / name
            output.mkdir()
            call_log = output / "compiler.jsonl"
            result = subprocess.run(
                ["bash", "-c", script], cwd=root, capture_output=True, text=True,
                env={**os.environ, "ROOT": str(root), "MGT_BUILD_ROOT": str(root), "SDK": "/fixture-sdk",
                     "SWIFTC": str(compiler), "BUILD_TOOL": str(native), "OUTPUT": str(output),
                     "BUILD_MODE": "release", "SWIFT_JOBS": str(budget), "FIXTURE_CPU": str(budget),
                     "CALL_LOG": str(call_log), "FAIL_NAME": failure}, timeout=90)
            assert (result.returncode != 0) == bool(failure), result
            events = [json.loads(row) for row in call_log.read_text().splitlines()]
            expected = []
            for product in ("TrainerCore", "TrainerApp:TrainerCore"):
                expected.append(["start", product, target, budget])
                expected.append(["fail" if product == failure else "finish", product, target, budget])
                if product == failure:
                    break
            assert events == expected, events
            binary = output / "Contents/MacOS/Selected"
            if failure:
                assert not binary.exists()
            else:
                assert binary.read_text() == "TrainerApp:TrainerCore"
                assert not list((output / "Contents/Helpers").glob("*"))

        run("release")
        run("serial", budget=1)
        run("failed-core", failure="TrainerCore")
        run("failed-app", failure="TrainerApp:TrainerCore")
    print("native_app_independent_product_ok")


if __name__ == "__main__":
    check_app_product(Path(sys.argv[1]).resolve(), Path(__file__).resolve().parents[2])
