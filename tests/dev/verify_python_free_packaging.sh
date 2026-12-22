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
# macOS cannot apply SwiftPM's inner manifest/plugin sandbox to an already
# sandboxed process. Suppress it in this harness only; the outer interpreter
# denial still applies to SwiftPM and every subprocess. Production is unchanged.
mkdir "$SCRATCH/bin"
cat >"$SCRATCH/bin/xcrun" <<'EOF'
#!/bin/bash
if [ "$#" -ge 2 ] && [ "$1" = swift ] && [ "$2" = build ]; then
  shift 2
  exec /usr/bin/xcrun swift build --disable-sandbox "$@"
fi
exec /usr/bin/xcrun "$@"
EOF
chmod +x "$SCRATCH/bin/xcrun"
CANDIDATE_PATH="$SCRATCH/bin:$PATH"
/usr/bin/python3 -c 'print("PASS Python starts outside acceptance sandbox")' >"$OUTPUT/python-denial.log" 2>&1
if PATH="$CANDIDATE_PATH" LC_ALL=C sandbox-exec -p "$PROFILE" /usr/bin/python3 -c 'raise SystemExit(0)' >>"$OUTPUT/python-denial.log" 2>&1; then
  echo "Python denial control did not reject execution" >&2; exit 1
fi
if ! grep -q 'execvp().*python3.*Operation not permitted' "$OUTPUT/python-denial.log"; then
  cat "$OUTPUT/python-denial.log" >&2; exit 1
fi
printf '%s\n' 'PASS outer sandbox denied Python; SwiftPM inner sandbox disabled only in acceptance wrapper' >>"$OUTPUT/python-denial.log"
for id in all hades hades2 deadcells dave_the_diver; do
  build_command=(./build.sh); [[ "$id" == all ]] || build_command+=("$id")
  (cd "$BASELINE"; MGT_SWIFTPM_BATCH_SCRATCH_DIR="$SCRATCH/baseline-objects" "${build_command[@]}") >"$OUTPUT/$id-baseline-build.log" 2>&1
  (cd "$ROOT"; PATH="$CANDIDATE_PATH" MGT_SWIFTPM_BATCH_SCRATCH_DIR="$SCRATCH/candidate-objects" sandbox-exec -p "$PROFILE" "${build_command[@]}") >"$OUTPUT/$id-candidate-build.log" 2>&1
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
