#!/bin/bash
# Run manually after integration; does not add a CI discovery entry.
set -euo pipefail
if [ "$#" -ne 2 ]; then echo "usage: $0 BASELINE_CHECKOUT OUTPUT_DIRECTORY" >&2; exit 2; fi
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
BASELINE="$(cd "$1" && pwd)"
mkdir -p "$2"; OUTPUT="$(cd "$2" && pwd)"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/mgt-no-python.XXXXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT
# Use committed input exports, avoiding any hidden warm build graph.
mkdir "$SCRATCH/candidate" "$SCRATCH/baseline"
git -C "$ROOT" archive HEAD | tar -x -C "$SCRATCH/candidate"
git -C "$BASELINE" archive HEAD | tar -x -C "$SCRATCH/baseline"
ROOT="$SCRATCH/candidate"; BASELINE="$SCRATCH/baseline"
# The default path must not need the old orchestration files, even for imports.
rm "$ROOT/Tools/validate_game_module.py" "$ROOT/Tools/generate_game_binding.py" \
   "$ROOT/Tools/clean_signing_metadata.py" "$ROOT/Tools/package_app.py"
SOURCES=()
for source in "$ROOT"/Tools/BuildSupport/*.swift; do [[ "$source" == */main.swift ]] || SOURCES+=("$source"); done
xcrun swiftc "${SOURCES[@]}" "$ROOT/tests/dev/PackagingCompare.swift" -o "$SCRATCH/compare"
xcrun swiftc "$ROOT"/Tools/BuildSupport/*.swift -o "$SCRATCH/build-tool"
SDK="$(xcrun --sdk macosx --show-sdk-version)"
# Deny interpreter execution, including absolute paths and shebang interpreters.
PROFILE='(version 1)(allow default)(deny process-exec (regex #".*/[Pp]ython([0-9]+([.][0-9]+)*)?$"))'
if sandbox-exec -p "$PROFILE" /usr/bin/python3 -c 'raise SystemExit(0)' >"$OUTPUT/python-denial.log" 2>&1; then
  echo "Python denial control did not reject execution" >&2; exit 1
fi
for id in all hades hades2 deadcells dave_the_diver; do
  selection_args=(); [[ "$id" == all ]] || selection_args=("$id")
  (cd "$BASELINE"; MGT_SWIFTPM_BATCH_SCRATCH_DIR="$SCRATCH/baseline-objects" ./build.sh "${selection_args[@]}") >"$OUTPUT/$id-baseline-build.log" 2>&1
  (cd "$ROOT"; MGT_SWIFTPM_BATCH_SCRATCH_DIR="$SCRATCH/candidate-objects" sandbox-exec -p "$PROFILE" ./build.sh "${selection_args[@]}") >"$OUTPUT/$id-candidate-build.log" 2>&1
  name="$(cd "$ROOT"; "$SCRATCH/build-tool" product-selection "$id" | /usr/bin/plutil -extract app.displayName raw -o - -)"
  for kind in baseline candidate; do
    source="$ROOT"; [[ "$kind" != baseline ]] || source="$BASELINE"
    (cd "$source"; MGT_BUILD_ROOT="$source" sandbox-exec -p "$PROFILE" "$SCRATCH/build-tool" verify-module-build "$id" --archive "$OUTPUT/$id-$kind.zip" --linked-sdk "$SDK" --require-python-free --require-lldb-free --verify-host-selection --probe-local-swift-workers) >"$OUTPUT/$id-$kind-verify.log" 2>&1
  done
  # The unchanged Python validator must independently accept the same candidate App.
  (cd "$BASELINE"; python3 Tools/verify_module_build.py "$id" --dist-dir "$ROOT/dist" --archive "$OUTPUT/$id-candidate-python.zip" --linked-sdk "$SDK" --require-python-free --require-lldb-free --verify-host-selection --probe-local-swift-workers) >"$OUTPUT/$id-candidate-python-verify.log" 2>&1
  "$SCRATCH/compare" "$BASELINE/dist/$name.app" "$ROOT/dist/$name.app" | tee "$OUTPUT/$id-compare.log"
done
printf 'PASS five package selections without Python; fresh ZIPs, signatures, both validators, 24 Worker hello/EOF checks\n'
