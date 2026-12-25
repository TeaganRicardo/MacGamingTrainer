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
import json, os, pathlib, sys
args = sys.argv[1:]
name = args[args.index("-module-name")+1]
assert "-warnings-as-errors" in args and "-O" in args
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
with open(os.environ["CALL_LOG"], "a") as fp:
    print(json.dumps([name, args[args.index("-target")+1]]), file=fp)
pathlib.Path(args[args.index("-o")+1]).write_text(name)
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
        call_log = scratch / "compiler.jsonl"
        subprocess.run(["bash", "-c", script, "exercise", "all", *ids, ":core", ids[0]], check=True, cwd=root,
                       env={**os.environ, "ROOT": str(root), "MGT_BUILD_ROOT": str(root), "SDK": "/fixture-sdk",
                            "SWIFTC": str(compiler), "BUILD_TOOL": str(native), "OUTPUT": str(scratch),
                            "PYTHON": sys.executable, "BUILD_MODE": "release", "DEVELOPMENT_WORKER": "0",
                            "SWIFT_JOBS": "8", "CALL_LOG": str(call_log),
                            "MGT_PARALLEL_SWIFT_WORKERS": "1"}, timeout=90)
        assert not Path((scratch / "batch-dir").read_text().strip()).exists(), "batch artifacts escaped their invocation"
        rows = [json.loads(row) for row in call_log.read_text().splitlines()]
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
    print("native_app_batch_reuses_selected_products_ok")


if __name__ == "__main__":
    check_app_batch(Path(sys.argv[1]).resolve(), Path(__file__).resolve().parents[2])
