#!/bin/bash
# Run manually after integration; does not add a CI discovery entry.
set -euo pipefail
if [ "$#" -lt 2 ] || [ "$#" -gt 3 ] || { [ "$#" -eq 3 ] && [ "$3" != --developer-modes ]; }; then
  echo "usage: $0 BASELINE_CHECKOUT OUTPUT_DIRECTORY [--developer-modes]" >&2; exit 2
fi
DEVELOPER_MODES="${3:-}"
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
# Native paths must not need the old orchestration files, even for imports.
rm -f "$ROOT/Tools/validate_game_module.py" "$ROOT/Tools/generate_game_binding.py" \
   "$ROOT/Tools/clean_signing_metadata.py" "$ROOT/Tools/package_app.py"
SOURCES=()
for source in "$ROOT"/Tools/BuildSupport/*.swift; do [[ "$source" == */main.swift ]] || SOURCES+=("$source"); done
xcrun swiftc "${SOURCES[@]}" "$ROOT/tests/dev/PackagingCompare.swift" -o "$SCRATCH/compare"
xcrun swiftc "$ROOT"/Tools/BuildSupport/*.swift -o "$SCRATCH/build-tool"
SDK="$(xcrun --sdk macosx --show-sdk-version)"
# Deny interpreter execution, including absolute paths and shebang interpreters.
PROFILE='(version 1)(allow default)(deny process-exec (regex #".*/[Pp]ython([0-9]+([.][0-9]+)*)?$"))'
# macOS cannot nest SwiftPM's manifest/plugin or swiftc's macro-plugin sandbox
# inside this acceptance sandbox. Disable those inner sandboxes only here; the
# outer interpreter denial still applies to every subprocess. Production is unchanged.
mkdir "$SCRATCH/bin"
cat >"$SCRATCH/bin/xcrun" <<'EOF'
#!/bin/bash
if [[ "$#" -eq 2 && "$1" == --find && "$2" == swiftc ]]; then
  printf '%s\n' "$(dirname "$0")/swiftc"
  exit 0
fi
if [ "$#" -ge 2 ] && [ "$1" = swift ] && [ "$2" = build ]; then
  shift 2
  exec /usr/bin/xcrun swift build --disable-sandbox -Xswiftc -disable-sandbox "$@"
fi
exec /usr/bin/xcrun "$@"
EOF
cat >"$SCRATCH/bin/swiftc" <<'EOF'
#!/bin/bash
set -euo pipefail
# Typecheck may emit library interfaces, but must never compile a linked product.
if [[ "${MGT_TYPECHECK_RECEIPT:-}" ]]; then
mode=""
for argument in "$@"; do
  case "$argument" in
    -typecheck|-emit-module) mode="$argument" ;;
    -o|-emit-library|-emit-executable|-emit-object|-c|-static)
      echo "Unexpected link/object output during typecheck: $argument" >&2; exit 2 ;;
  esac
done
[[ -n "$mode" ]] || { echo "Compiler did not request typecheck or module interface" >&2; exit 2; }
printf '%s\n' "$mode" >> "$MGT_TYPECHECK_RECEIPT"
fi
exec "$(/usr/bin/xcrun --find swiftc)" -disable-sandbox "$@"
EOF
cat >"$SCRATCH/bin/codesign" <<'EOF'
#!/bin/bash
if [[ "${MGT_TYPECHECK_RECEIPT:-}" ]]; then
  echo "Unexpected codesign during typecheck" >&2; exit 2
fi
exec /usr/bin/codesign "$@"
EOF
chmod +x "$SCRATCH/bin/xcrun" "$SCRATCH/bin/swiftc" "$SCRATCH/bin/codesign"
CANDIDATE_PATH="$SCRATCH/bin:$PATH"
/usr/bin/python3 -c 'print("PASS Python starts outside acceptance sandbox")' >"$OUTPUT/python-denial.log" 2>&1
if PATH="$CANDIDATE_PATH" LC_ALL=C sandbox-exec -p "$PROFILE" /usr/bin/python3 -c 'raise SystemExit(0)' >>"$OUTPUT/python-denial.log" 2>&1; then
  echo "Python denial control did not reject execution" >&2; exit 1
fi
if ! grep -q 'execvp().*python3.*Operation not permitted' "$OUTPUT/python-denial.log"; then
  cat "$OUTPUT/python-denial.log" >&2; exit 1
fi
printf '%s\n' 'PASS outer sandbox denied Python; SwiftPM and compiler inner sandboxes disabled only in acceptance wrapper' >>"$OUTPUT/python-denial.log"
if [[ "$DEVELOPER_MODES" == --developer-modes ]]; then
  # This opt-in manual matrix complements (not expands) the routine CI lanes.
  # Use the Reference module as a genuine package-free/module-only project.
  export_reference() {
    local source="$1" target="$2"
    mkdir -p "$target/Modules"
    for name in Sources Tools Native Resources; do cp -R "$source/$name" "$target/$name"; done
    cp -R "$source/ContractFixtures/reference_module" "$target/Modules/reference_fixture"
    cp "$source/Info.plist" "$source/build.sh" "$target/"
    if [[ -f "$source/AppIcon.icns" ]]; then cp "$source/AppIcon.icns" "$target/"; fi
    [[ ! -e "$target/Package.swift" && ! -e "$target/app.json" ]]
  }
  reference="$SCRATCH/module-only"
  baseline_reference="$SCRATCH/baseline-module-only"
  export_reference "$ROOT" "$reference"
  export_reference "$BASELINE" "$baseline_reference"

  typecheck() {
    local label="$1" source="$2"; shift 2
    local receipt="$OUTPUT/$label-compiler.txt" dist="$SCRATCH/$label-dist"
    : > "$receipt"
    (cd "$source"; PATH="$CANDIDATE_PATH" MGT_BUILD_TOOL="$SCRATCH/build-tool" \
      MGT_TYPECHECK_RECEIPT="$receipt" MGT_BUILD_OUTPUT_DIR="$dist" \
      sandbox-exec -p "$PROFILE" ./build.sh --typecheck "$@") >"$OUTPUT/$label-build.log" 2>&1
    grep -Fx -- '-typecheck' "$receipt" >/dev/null
    grep -Fx -- '-emit-module' "$receipt" >/dev/null
    [[ ! -e "$dist" && ! -e "$source/.build/development-host" ]]
    printf 'PASS %s: actual compiler preflight, no linked or published App\n' "$label"
  }
  typecheck typecheck-all "$ROOT" --all
  typecheck typecheck-core "$ROOT" --core-only
  typecheck typecheck-development "$reference" --development-worker reference_fixture
  typecheck typecheck-worker "$ROOT" --swift-worker hades hades

  # Wrong asserted Workers and incompatible flag combinations must never be
  # treated as a successful build. The actual shell entry handles these.
  for invalid in missing core; do
    args=(--typecheck --swift-worker hades --core-only)
    [[ "$invalid" != missing ]] || args=(--typecheck --swift-worker absent --all)
    if (cd "$ROOT"; PATH="$CANDIDATE_PATH" MGT_BUILD_TOOL="$SCRATCH/build-tool" \
        sandbox-exec -p "$PROFILE" ./build.sh "${args[@]}") >"$OUTPUT/invalid-$invalid.log" 2>&1; then
      echo "Accepted invalid Worker assertion: $invalid" >&2; exit 1
    fi
    grep -F 'Swift worker is not in the selected App' "$OUTPUT/invalid-$invalid.log"
  done

  build_developer() {
    local label="$1" source="$2" old_source="$3" selection="$4"; shift 4
    local plan="$OUTPUT/$label-plan.json" dist="$SCRATCH/$label-dist" identity
    # DEVELOPMENT_WORKER intentionally publishes into its private location.
    if [[ "$1" == --development-worker ]]; then dist="$source/.build/development-host"; fi
    (cd "$source"; PATH="$CANDIDATE_PATH" MGT_BUILD_OUTPUT_DIR="$dist" \
      MGT_SWIFTPM_BATCH_SCRATCH_DIR="$SCRATCH/dev-objects" \
      sandbox-exec -p "$PROFILE" ./build.sh "$@") >"$OUTPUT/$label-build.log" 2>&1
    (cd "$source"; MGT_BUILD_ROOT="$source" "$SCRATCH/build-tool" product-selection "$selection") > "$plan"
    identity="$(/usr/bin/plutil -extract id raw -o - "$plan")"
    (cd "$source"; MGT_BUILD_ROOT="$source" PATH="$CANDIDATE_PATH" \
      sandbox-exec -p "$PROFILE" "$SCRATCH/build-tool" verify-module-build "$identity" --manifest "$plan" \
      --dist-dir "$dist" --archive "$OUTPUT/$label.zip" --linked-sdk "$SDK" \
      --verify-host-selection --probe-local-swift-workers --require-python-free --require-lldb-free) >"$OUTPUT/$label-native-verify.log" 2>&1
    (cd "$old_source"; python3 Tools/verify_module_build.py "$selection" --dist-dir "$dist" \
      --archive "$OUTPUT/$label-python.zip" --linked-sdk "$SDK" --require-python-free --require-lldb-free \
      --verify-host-selection --probe-local-swift-workers) >"$OUTPUT/$label-python-verify.log" 2>&1
    shasum -a 256 "$OUTPUT/$label.zip"
  }
  build_developer direct-all "$ROOT" "$BASELINE" all --direct --all
  build_developer direct-core "$ROOT" "$BASELINE" :core --direct --core-only
  build_developer swiftpm-core "$ROOT" "$BASELINE" :core --swiftpm --core-only
  build_developer development-reference "$reference" "$baseline_reference" reference_fixture --development-worker reference_fixture
  build_developer explicit-worker "$ROOT" "$BASELINE" hades --swift-worker hades hades
  printf 'PASS developer mode matrix with native and independent archive verification; Python execution denied\n'
  exit 0
fi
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
