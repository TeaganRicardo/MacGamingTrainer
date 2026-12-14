#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
MODULE_VALIDATOR="${ROOT}/Tools/validate_game_module.py"
BINDING_GENERATOR="${ROOT}/Tools/generate_game_binding.py"

for tool in xcrun xcode-select codesign plutil grep find uname curl shasum tar file sysctl; do
    command -v "$tool" >/dev/null 2>&1 || { echo "Missing required tool: $tool" >&2; exit 1; }
done

SDK="$(xcrun --sdk macosx --show-sdk-path)"
# Export SDKROOT so swiftc's clang linker resolves SDKSettings.json and links
# against the active macOS SDK instead of falling back to the deployment target.
export SDKROOT="$SDK"
SWIFTC="$(xcrun --find swiftc)"
# Without -j the Swift driver runs one compile job at a time.
SWIFT_JOBS="$(sysctl -n hw.activecpu)"
CLANG="$(xcrun --find clang 2>/dev/null || true)"
[[ -n "$CLANG" ]] || { echo "Xcode developer tools must provide clang." >&2; exit 1; }
[[ -x "$MODULE_VALIDATOR" && -x "$BINDING_GENERATOR" ]] || { echo "Missing game module build tools under Tools/." >&2; exit 1; }
PYTHON_RUNTIME_MANIFEST="${ROOT}/Tools/python_runtime.json"
[[ -f "$PYTHON_RUNTIME_MANIFEST" ]] || { echo "Missing pinned Python runtime manifest: $PYTHON_RUNTIME_MANIFEST" >&2; exit 1; }
CLEAN_SIGNING_METADATA="${ROOT}/Tools/clean_signing_metadata.py"
PACKAGE_APP="${ROOT}/Tools/package_app.py"
[[ -f "$CLEAN_SIGNING_METADATA" && -f "$PACKAGE_APP" ]] || { echo "Missing packaging tools under Tools/." >&2; exit 1; }

# --typecheck uses the same product metadata and Swift compiler preflight as
# the distributable build, but never downloads/copies bundled Python, emits a
# binary, signs, or publishes a package. It is not release verification.
BUILD_MODE=full
if [[ "${1:-}" == "--typecheck" ]]; then
    BUILD_MODE=typecheck
    shift
fi
DEVELOPMENT_WORKER=0
SWIFT_WORKER=""
WORKER_ARGS=()
if [[ "${1:-}" == "--development-worker" ]]; then
    DEVELOPMENT_WORKER=1
    shift
elif [[ "${1:-}" == "--swift-worker" ]]; then
    [[ -n "${2:-}" && "$2" != -* ]] || { echo "--swift-worker requires a module ID." >&2; exit 2; }
    SWIFT_WORKER="$2"
    WORKER_ARGS=(--swift-worker "$SWIFT_WORKER")
    shift 2
fi
# Build selection is explicit and independent from MGT_GAME_ID, which is a
# runtime environment value for the backend worker. A bare build is the product.
BUILD_SELECTION="${1:-all}"
[[ "$BUILD_SELECTION" != "--all" ]] || BUILD_SELECTION="all"
if [[ $# -gt 1 || "$BUILD_SELECTION" == --* ]]; then
    echo "Usage: ./build.sh [--typecheck] [--development-worker|--swift-worker ID] [--all|game-id]" >&2
    exit 2
fi

BUILD_STARTED_SECONDS=$SECONDS
PHASE_STARTED_SECONDS=$SECONDS
record_build_timing() {
    local elapsed=$((SECONDS - PHASE_STARTED_SECONDS))
    printf 'MGT_BUILD_TIMING mode=%s selection=%s phase=%s seconds=%d total=%d\n' \
        "$BUILD_MODE" "$BUILD_SELECTION" "$1" "$elapsed" "$((SECONDS - BUILD_STARTED_SECONDS))"
    PHASE_STARTED_SECONDS=$SECONDS
}

GENERATED_DIR="$(mktemp -d "${TMPDIR:-/tmp}/mgt-build.XXXXXX")"
trap 'rm -rf "$GENERATED_DIR"' EXIT
# Cached compiler invocations use the generated Swift directory as their cwd.
GENERATED_DIR="$(cd "$GENERATED_DIR" && pwd -P)"

python_runtime_field() {
    plutil -extract "$1" raw -o - "$PYTHON_RUNTIME_MANIFEST"
}

prepare_python_runtime() (
    set -e
    # Subshell scope keeps temporary visible to the EXIT trap after function return.
    temporary=""
    trap 'if [[ -n "$temporary" ]]; then rm -f "$temporary"; fi' EXIT
    local arch="$1"
    local destination="$GENERATED_DIR/python-runtime/$arch"
    local runtime="$destination/python"
    if [[ -x "$runtime/bin/python3" ]]; then
        printf '%s\n' "$runtime"
        return
    fi

    local version release url sha cache_root archive actual runtime_arches
    version="$(python_runtime_field version)"
    release="$(python_runtime_field release)"
    url="$(python_runtime_field "distributions.$arch.url")"
    sha="$(python_runtime_field "distributions.$arch.sha256")"
    [[ -n "$version" && -n "$release" && -n "$url" && "$sha" =~ ^[0-9a-f]{64}$ ]] || {
        echo "Invalid Python runtime declaration for $arch." >&2
        exit 1
    }

    cache_root="${MGT_PYTHON_RUNTIME_CACHE_DIR:-${HOME:-${TMPDIR:-/tmp}}/Library/Caches/MacGamingTrainer/python-runtime}"
    mkdir -p "$cache_root"
    archive="$cache_root/cpython-${version}+${release}-${arch}-apple-darwin-install_only.tar.gz"
    if [[ ! -f "$archive" ]] || ! printf '%s  %s\n' "$sha" "$archive" | shasum -a 256 -c - >/dev/null 2>&1; then
        temporary="$(mktemp "$archive.tmp.XXXXXX")"
        curl -fL --retry 3 --retry-delay 1 -o "$temporary" "$url"
        printf '%s  %s\n' "$sha" "$temporary" | shasum -a 256 -c - >/dev/null
        mv "$temporary" "$archive"
    fi

    mkdir -p "$destination"
    tar -xzf "$archive" -C "$destination"
    [[ -x "$runtime/bin/python3" ]] || {
        echo "Pinned Python runtime is missing bin/python3 for $arch." >&2
        exit 1
    }
    if [[ "$arch" == "$(uname -m)" ]]; then
        actual="$("$runtime/bin/python3" -c 'import platform; print(platform.python_version())')"
        [[ "$actual" == "$version" ]] || {
            echo "Pinned Python runtime version mismatch for $arch: expected $version, got $actual." >&2
            exit 1
        }
    elif [[ "$(uname -s)" == "Darwin" ]]; then
        # The archive checksum above authenticates the pinned runtime version.
        # A cross-architecture macOS build host cannot execute the target
        # interpreter, so validate the Mach-O architecture without launching it.
        # Portable non-Darwin bootstrap tests rely on the same per-arch checksum.
        runtime_arches="$(xcrun lipo -archs "$runtime/bin/python3")" || {
            echo "Pinned Python runtime is not a valid Mach-O executable for $arch." >&2
            exit 1
        }
        case " $runtime_arches " in
            *" $arch "*) ;;
            *)
                echo "Pinned Python runtime architecture mismatch for $arch: got $runtime_arches." >&2
                exit 1
                ;;
        esac
    fi
    printf '%s\n' "$runtime"
)

HOST_ARCH="$(uname -m)"
case "$HOST_ARCH" in
    arm64|x86_64) ;;
    *) echo "Unsupported build-host architecture for bundled Python: $HOST_ARCH" >&2; exit 1 ;;
esac
if [[ "$BUILD_MODE" == "typecheck" ]]; then
    # The hosted workflow pins this interpreter to Tools/python_runtime.json.
    # A Swift-only preflight does not need a bundled cross-architecture runtime.
    PYTHON="$(command -v python3)" || { echo "Missing python3 for typecheck." >&2; exit 1; }
else
    HOST_PYTHON_ROOT="$(prepare_python_runtime "$HOST_ARCH")"
    PYTHON="$HOST_PYTHON_ROOT/bin/python3"
fi

NORMALIZED_MANIFEST="$GENERATED_DIR/module.normalized.json"
"$PYTHON" "$ROOT/Tools/product_support.py" "$BUILD_SELECTION" ${WORKER_ARGS[@]+"${WORKER_ARGS[@]}"} > "$NORMALIZED_MANIFEST"

manifest_field() {
    "$PYTHON" "$PACKAGE_APP" manifest-field "$NORMALIZED_MANIFEST" "$1"
}

read -r -a GAME_IDS <<< "$(manifest_field moduleIDs)"
PYTHON_MODULES_RAW="$(manifest_field pythonModuleIDs)"
SELECTION_ID="$(manifest_field id)"
ACTIVE_GAME_ID="$SELECTION_ID"
GAME_SELECTION_CSV="$(IFS=,; echo "${GAME_IDS[*]}")"
ARCHITECTURES_RAW="$(manifest_field frontend.architectures)"
MIN_MACOS="$(manifest_field frontend.minimumMacOS)"
APP_BUNDLE_ID="$(manifest_field app.bundleIdentifier)"
APP_NAME="$(manifest_field app.displayName)"
EXECUTABLE="$(manifest_field app.executable)"
REQUIRES_LLDB="$(manifest_field buildRequirements.lldbPython)"
REQUIRES_DEBUGGER_ENTITLEMENT="$(manifest_field buildRequirements.debuggerEntitlement)"
ENTITLEMENTS_REL="$(manifest_field buildRequirements.entitlements)"

[[ -n "$APP_NAME" && "$APP_NAME" != *'/'* ]] || { echo "Invalid app display name from module manifest." >&2; exit 1; }
[[ -n "$APP_BUNDLE_ID" ]] || { echo "Missing app bundle identifier." >&2; exit 1; }
read -r -a ARCHITECTURES <<< "$ARCHITECTURES_RAW"
[[ ${#ARCHITECTURES[@]} -gt 0 ]] || { echo "No frontend architecture selected." >&2; exit 1; }
for arch in "${ARCHITECTURES[@]}"; do
    case "$arch" in
        arm64|x86_64) ;;
        *) echo "Unsupported frontend architecture: $arch" >&2; exit 1 ;;
    esac
    if [[ "$BUILD_MODE" == "full" && -n "$PYTHON_MODULES_RAW" ]]; then
        prepare_python_runtime "$arch" >/dev/null
    fi
done
record_build_timing "runtime-bootstrap"

DIST="${GENERATED_DIR}/dist"
PUBLISH_DIST="${MGT_BUILD_OUTPUT_DIR:-${ROOT}/dist}"
if [[ "$DEVELOPMENT_WORKER" == 1 ]]; then
    PUBLISH_DIST="$ROOT/.build/development-host"
fi
SWIFT_WORKER="$(manifest_field swiftWorker)"
if [[ -n "$SWIFT_WORKER" ]]; then
    WORKER_ARGS=(--swift-worker "$SWIFT_WORKER")
fi
APP="${DIST}/${APP_NAME}.app"
PUBLISH_APP="${PUBLISH_DIST}/${APP_NAME}.app"
CONTENTS="${APP}/Contents"
BACKEND="${CONTENTS}/Resources/Backend"
MODULES="${CONTENTS}/Resources/Modules"

if [[ "$BUILD_MODE" == "full" && "$REQUIRES_LLDB" == "1" ]]; then
    LLDB="$(xcrun --find lldb 2>/dev/null || true)"
    [[ -n "$LLDB" ]] || { echo "The active game module requires LLDB." >&2; exit 1; }
    if ! /usr/bin/xcrun python3 -c 'import subprocess,sys; p=subprocess.check_output(["/usr/bin/xcrun","lldb","-P"], text=True).strip(); assert p; sys.path.insert(0,p); import lldb; assert lldb.SBDebugger' >/dev/null 2>&1; then
        DEVELOPER_PATH="$(xcode-select -p 2>/dev/null || true)"
        echo "The active game module requires LLDB Python, but the selected developer environment cannot load it." >&2
        echo "Selected developer directory: ${DEVELOPER_PATH:-unknown}" >&2
        if [[ "$DEVELOPER_PATH" == *"CommandLineTools"* ]]; then
            echo "The selected module requires LLDB Python from a full Xcode installation; Command Line Tools alone are insufficient on this machine." >&2
        fi
        echo "Select full Xcode with: sudo xcode-select -s /Applications/Xcode.app/Contents/Developer" >&2
        echo "Then verify: xcrun lldb -P" >&2
        exit 1
    fi
fi

# The App, Core and each selected game compile as separate Swift modules of one
# package. Each module sees only the swiftmodules of its declared dependencies,
# so Core cannot import a game and a game cannot import another game.
SWIFT_PACKAGE_NAME="$(manifest_field frontend.swift.packageName)"
[[ -n "$SWIFT_PACKAGE_NAME" ]] || { echo "Missing Swift package name." >&2; exit 1; }
GENERATED_SWIFT_DIR="$GENERATED_DIR/swift-generated"
SWIFT_SOURCE_LISTS="$GENERATED_DIR/swift-sources"
SWIFT_MODULE_ORDER="$GENERATED_DIR/swift-modules.tsv"
SWIFT_BUILD_DIR="$GENERATED_DIR/swift-build"
"$PYTHON" "$BINDING_GENERATOR" "$GAME_SELECTION_CSV" --module-sources "$GENERATED_SWIFT_DIR" ${WORKER_ARGS[@]+"${WORKER_ARGS[@]}"}
"$PYTHON" "$PACKAGE_APP" prepare-swift-inputs "$NORMALIZED_MANIFEST" "$ROOT" "$GENERATED_SWIFT_DIR" "$SWIFT_SOURCE_LISTS" > "$SWIFT_MODULE_ORDER"
grep -q "enum TrainerGameCatalog" "$GENERATED_SWIFT_DIR"/*/TrainerGameCatalog.generated.swift || {
    echo "Generated game catalog is invalid." >&2; exit 1;
}

if [[ -n "${MGT_BUILD_SWIFT_CACHE_DIR:-}" ]]; then
    MGT_SWIFT_BUILD_COMPILER_VERSION="$("$SWIFTC" --version 2>&1)"
    MGT_SWIFT_BUILD_SDK_VERSION="$(xcrun --sdk macosx --show-sdk-build-version)"
    export MGT_SWIFT_BUILD_COMPILER_VERSION MGT_SWIFT_BUILD_SDK_VERSION
fi

record_build_timing "product-frontend-inputs"

# compile_swift_modules MODE ARCH [BINARY]
# typecheck: emit each library module's interface and typecheck the App.
# optimized: build each library module as a static archive and link the App.
compile_swift_modules() {
    local mode="$1" arch="$2" binary="${3:-}"
    local modules_root="$SWIFT_BUILD_DIR/$mode/$arch"
    local name role dependencies dependency file module_dir jobs pid
    local archives=() game_pids=()
    local game_count=${#GAME_IDS[@]} game_jobs="$SWIFT_JOBS"
    local parallel_games=0
    # Keep compilers serial if a split would leave any of them with one job.
    if ((game_count > 1 && SWIFT_JOBS >= 2 * game_count)); then
        parallel_games=1
        game_jobs=$((SWIFT_JOBS / game_count))
    fi

    while IFS=$'\t' read -r name role dependencies; do
        if [[ "$role" == "app" ]]; then
            # Reap every game compiler before linking, including after a failure.
            local failed=0
            for pid in ${game_pids[@]+"${game_pids[@]}"}; do
                wait "$pid" || failed=1
            done
            if ((failed)); then
                echo "A game module failed Swift $mode for $arch." >&2
                return 1
            fi
        fi
        jobs="$SWIFT_JOBS"
        if [[ "$role" == "game" ]]; then
            jobs="$game_jobs"
        fi
        module_dir="$modules_root/$name"
        mkdir -p "$module_dir"
        local arguments=(
            -parse-as-library
            -target "${arch}-apple-macosx${MIN_MACOS}"
            -sdk "$SDK"
            -module-name "$name"
            -package-name "$SWIFT_PACKAGE_NAME"
            -j "$jobs"
        )
        if [[ "$DEVELOPMENT_WORKER" == 1 ]]; then
            arguments+=(-D MGT_DEVELOPMENT_WORKER)
        fi
        if [[ "$mode" == "typecheck" ]]; then
            arguments+=(-strict-concurrency=targeted -warnings-as-errors)
        fi
        local search_paths=()
        IFS=',' read -r -a search_paths <<< "$dependencies"
        for dependency in ${search_paths[@]+"${search_paths[@]}"}; do
            arguments+=(-I "$modules_root/$dependency")
        done
        local sources=()
        while IFS= read -r file; do sources+=("$file"); done < "$SWIFT_SOURCE_LISTS/$name.txt"
        local command=()
        if [[ "$role" == "app" && "$mode" == "typecheck" ]]; then
            command=("$SWIFTC" -typecheck "${arguments[@]}" "${sources[@]}")
        elif [[ "$role" == "app" ]]; then
            command=("$SWIFTC" -O "${arguments[@]}"
                -framework SwiftUI -framework AppKit -framework Carbon
                "${sources[@]}" ${archives[@]+"${archives[@]}"} -o "$binary")
        elif [[ "$mode" == "typecheck" ]]; then
            command=("$SWIFTC" -emit-module -emit-module-path "$module_dir/$name.swiftmodule"
                "${arguments[@]}" "${sources[@]}")
        else
            command=("$SWIFTC" -O -emit-module -emit-module-path "$module_dir/$name.swiftmodule"
                -emit-library -static -o "$module_dir/lib$name.a"
                "${arguments[@]}" "${sources[@]}")
            # Load every object so runtime conformance lookup sees the whole module.
            archives+=(-Xlinker -force_load -Xlinker "$module_dir/lib$name.a")
        fi
        if [[ "$role" != "app" && -n "${MGT_BUILD_SWIFT_CACHE_DIR:-}" ]]; then
            command=("$PYTHON" "$ROOT/Tools/swift_build_cache.py" "$name" "$mode"
                "$module_dir" "$GENERATED_SWIFT_DIR" "${#sources[@]}" "${command[@]}")
        fi
        # TrainerCore has finished by the time its independent games start.
        if [[ "$role" == "game" && "$parallel_games" == 1 ]]; then
            "${command[@]}" &
            game_pids+=("$!")
        else
            "${command[@]}"
        fi
    done < "$SWIFT_MODULE_ORDER"
}

compile_worker() {
    local arch="$1"
    shift
    "$PYTHON" "$ROOT/Tools/build_swift_worker.py" "$SWIFT_WORKER" --compiler "$SWIFTC" \
        --target "$arch-apple-macosx$MIN_MACOS" --output "$GENERATED_DIR/worker.$arch" "$@"
}

# Compiler preflight is shared by normal builds and the lightweight PR path.
for arch in "${ARCHITECTURES[@]}"; do
    # Semantic preflight catches cross-file access/type errors before the
    # optimized compiler path, where SwiftUI failures can otherwise crash with
    # an unhelpful constraint-solver stack dump.
    compile_swift_modules typecheck "$arch"
    if [[ -n "$SWIFT_WORKER" ]]; then
        compile_worker "$arch" --typecheck
    fi
done
record_build_timing "swift-typecheck"

if [[ "$BUILD_MODE" == "typecheck" ]]; then
    printf 'Validated Swift product catalog and typechecked %s for %s (%s).\n' \
        "$APP_NAME" "$BUILD_SELECTION" "${ARCHITECTURES[*]}"
    exit 0
fi

rm -rf "$APP"
mkdir -p "${CONTENTS}/MacOS" "${CONTENTS}/Resources"
cp "$ROOT/Info.plist" "${CONTENTS}/Info.plist"

PYTHON_RESOURCES="${CONTENTS}/Resources/Python"
if [[ -n "$PYTHON_MODULES_RAW" ]]; then
    mkdir -p "$PYTHON_RESOURCES"
    for arch in "${ARCHITECTURES[@]}"; do
        runtime_root="$GENERATED_DIR/python-runtime/$arch/python"
        destination="$PYTHON_RESOURCES/$arch"
        mkdir -p "$destination"
        cp -R "$runtime_root/." "$destination/"
    done
    "$PYTHON" "$PACKAGE_APP" write-runtime-metadata "$PYTHON_RUNTIME_MANIFEST" "$PYTHON_RESOURCES/runtime.json" "${ARCHITECTURES[@]}"
fi

# The product purple is the application accent color. AppKit resolves popup
# indicators, menu selection, focus rings and other native accent chrome from
# NSAccentColorName, so a native control redrawn outside a SwiftUI update (for
# example after a system appearance change) keeps the product accent instead of
# falling back to the system blue.
ASSET_CATALOG="$GENERATED_DIR/Assets.xcassets"
"$PYTHON" "$PACKAGE_APP" stage-source-tree "$ROOT" "$ROOT/Resources/Assets.xcassets" "$ASSET_CATALOG"
ACCENT_COLOR_NAME="AccentColor"
[[ -f "${ASSET_CATALOG}/${ACCENT_COLOR_NAME}.colorset/Contents.json" ]] || {
    echo "Missing application accent color: ${ASSET_CATALOG}/${ACCENT_COLOR_NAME}.colorset" >&2; exit 1;
}
ACTOOL="$(xcrun --find actool 2>/dev/null || true)"
[[ -n "$ACTOOL" ]] || { echo "Xcode developer tools must provide actool." >&2; exit 1; }
ASSET_INFO_PLIST="$GENERATED_DIR/asset-catalog-info.plist"
"$ACTOOL" "$ASSET_CATALOG" \
    --compile "${CONTENTS}/Resources" \
    --platform macosx \
    --minimum-deployment-target "$MIN_MACOS" \
    --accent-color "$ACCENT_COLOR_NAME" \
    --output-partial-info-plist "$ASSET_INFO_PLIST" \
    --errors --warnings --output-format human-readable-text
[[ -f "${CONTENTS}/Resources/Assets.car" ]] || { echo "Asset catalog compilation produced no Assets.car." >&2; exit 1; }
[[ "$(plutil -extract NSAccentColorName raw -o - "$ASSET_INFO_PLIST" 2>/dev/null || true)" == "$ACCENT_COLOR_NAME" ]] || {
    echo "Asset catalog compilation did not declare the application accent color." >&2; exit 1;
}

record_build_timing "package-runtime"

ARCH_BINARIES=()
WORKER_BINARIES=()
for arch in "${ARCHITECTURES[@]}"; do
    binary="$GENERATED_DIR/$EXECUTABLE.$arch"
    compile_swift_modules optimized "$arch" "$binary"
    ARCH_BINARIES+=("$binary")
    if [[ -n "$SWIFT_WORKER" ]]; then
        compile_worker "$arch"
        WORKER_BINARIES+=("$GENERATED_DIR/worker.$arch")
    fi
done

assemble_executable() {
    local destination="$1"
    shift
    if [[ $# -eq 1 ]]; then
        cp "$1" "$destination"
    else
        xcrun lipo -create "$@" -output "$destination"
    fi
    chmod 755 "$destination"
}

assemble_executable "${CONTENTS}/MacOS/${EXECUTABLE}" "${ARCH_BINARIES[@]}"
if [[ -n "$SWIFT_WORKER" ]]; then
    mkdir -p "$CONTENTS/Helpers"
    WORKER_PATH="$CONTENTS/Helpers/$SWIFT_WORKER-worker"
    assemble_executable "$WORKER_PATH" "${WORKER_BINARIES[@]}"
fi
record_build_timing "swift-optimized"

# Stage the selected backend and module resources from the same runtime plan.
"$PYTHON" "$PACKAGE_APP" stage-runtime "$NORMALIZED_MANIFEST" "$ROOT" "${CONTENTS}/Resources"

if [[ -n "$PYTHON_MODULES_RAW" ]]; then
    read -r -a PYTHON_IDS <<< "$PYTHON_MODULES_RAW"
    # Construct the packaged adapter with the pinned application Python.
    # HOME is isolated so build verification cannot touch developer or runner state.
    BACKEND_SMOKE_HOME="$GENERATED_DIR/backend-smoke-home"
    mkdir -p "$BACKEND_SMOKE_HOME"
    # Discard archive and build-tool caches before profiling the selected adapters.
    find "$PYTHON_RESOURCES" -name '__pycache__' -type d -prune -exec rm -rf {} +
    HOME="$BACKEND_SMOKE_HOME" CFFIXED_USER_HOME="$BACKEND_SMOKE_HOME" \
        "$PYTHON" "$PACKAGE_APP" smoke-adapters --precompile "$BACKEND" "$REQUIRES_LLDB" "${PYTHON_IDS[@]}"
fi

TIME_WARP_ROOT="$ROOT/Native/ProcessTimeWarp"
NATIVE_SIGN_LIST="$GENERATED_DIR/native-signing-paths"
"$PYTHON" "$ROOT/Tools/build_module_native.py" "$NORMALIZED_MANIFEST" \
    "$TIME_WARP_ROOT" "$GENERATED_DIR" --process-time-warp \
    --output-dir "$BACKEND/core/native" \
    --defer-signing \
    --clang "$CLANG" --sdk "$SDK" --minimum-macos "$MIN_MACOS" \
    --architectures "${ARCHITECTURES[@]}" > "$NATIVE_SIGN_LIST"
if [[ -n "$SWIFT_WORKER" ]]; then
    printf '%s\n' "$WORKER_PATH" >> "$NATIVE_SIGN_LIST"
fi

for game_id in "${GAME_IDS[@]}"; do
    module_manifest="$GENERATED_DIR/$game_id.normalized.json"
    "$PYTHON" "$MODULE_VALIDATOR" "$game_id" --json > "$module_manifest"
    module_source_rel="$("$PYTHON" "$PACKAGE_APP" manifest-field "$module_manifest" moduleDirectory)"
    "$PYTHON" "$ROOT/Tools/build_module_native.py" "$module_manifest" \
        "$ROOT/$module_source_rel" "$GENERATED_DIR" \
        --output-dir "$MODULES/$game_id/native" \
        --process-time-warp-helper "$BACKEND/core/native/libMGTTimeWarp.dylib" \
        --defer-signing \
        --clang "$CLANG" --sdk "$SDK" \
        --minimum-macos "$MIN_MACOS" --architectures "${ARCHITECTURES[@]}" \
        >> "$NATIVE_SIGN_LIST"
done
"$PYTHON" "$PACKAGE_APP" write-game-modules "$NORMALIZED_MANIFEST" "${CONTENTS}/Resources/GAME_MODULES.json"

printf '%s\n' "$ACTIVE_GAME_ID" > "${CONTENTS}/Resources/ACTIVE_GAME_ID"
record_build_timing "backend-and-native"

HAS_ICON=0
if [[ -f "$ROOT/AppIcon.icns" ]]; then
    cp "$ROOT/AppIcon.icns" "${CONTENTS}/Resources/AppIcon.icns"
    HAS_ICON=1
fi

"$PYTHON" "$PACKAGE_APP" patch-info-plist "${CONTENTS}/Info.plist" "$APP_BUNDLE_ID" "$APP_NAME" "$MIN_MACOS" "$HAS_ICON" "$ASSET_INFO_PLIST" "${ARCHITECTURES[@]}"

if [[ -d "$BACKEND" ]]; then
    find "$BACKEND" -type f -exec chmod 644 {} +
fi
find "$MODULES" -type f -exec chmod 644 {} +
chmod 644 "${CONTENTS}/Info.plist"
plutil -lint "${CONTENTS}/Info.plist" >/dev/null

# Remove only the two attached-data classes that codesign rejects. Keep
# com.apple.provenance and file-provider provenance/fpfs attributes untouched.
"$PYTHON" "$CLEAN_SIGNING_METADATA" "$APP" --staging-root "$DIST"

# Sign the declared native libraries after the single metadata pass.
while IFS= read -r native_code; do
    codesign --force --sign - --timestamp=none "$native_code"
    codesign --verify --strict "$native_code"
done < "$NATIVE_SIGN_LIST"

if [[ -n "$PYTHON_MODULES_RAW" ]]; then
    # The bundled runtime contains nested Mach-O interpreters, libpython and extension
    # modules. Sign nested code before signing the outer app bundle.
    while IFS= read -r runtime_code; do
        if file "$runtime_code" | grep -q 'Mach-O'; then
            codesign --force --sign - --timestamp=none "$runtime_code"
        fi
    done < <(find "$PYTHON_RESOURCES" -type f \( -perm -0100 -o -name '*.so' -o -name '*.dylib' \) | sort)
fi

if [[ -n "$ENTITLEMENTS_REL" ]]; then
    ENTITLEMENTS="$GENERATED_DIR/product-entitlements.plist"
    "$PYTHON" "$PACKAGE_APP" merge-entitlements "$NORMALIZED_MANIFEST" "$ROOT" "$ENTITLEMENTS"
    codesign --force --sign - --entitlements "$ENTITLEMENTS" --timestamp=none "$APP"
else
    codesign --force --sign - --timestamp=none "$APP"
fi
codesign --verify --deep --strict "$APP"

if [[ "$REQUIRES_DEBUGGER_ENTITLEMENT" == "1" ]]; then
    SIGN_INFO="$(codesign -d --entitlements :- "$APP" 2>&1 || true)"
    if ! printf '%s' "$SIGN_INFO" | grep -q 'com.apple.security.cs.debugger'; then
        echo "The active game module requires com.apple.security.cs.debugger, but the built app does not have it." >&2
        exit 1
    fi
fi

# Validate the complete candidate while the previous published App is still
# untouched. Publication performs its own copied-bundle signature and identity
# checks before swapping the candidate into place.
"$PYTHON" "$ROOT/Tools/verify_module_build.py" "$BUILD_SELECTION" --dist-dir "$DIST" ${WORKER_ARGS[@]+"${WORKER_ARGS[@]}"} >/dev/null
mkdir -p "$PUBLISH_DIST"
[[ ! -L "$PUBLISH_DIST" ]] || { echo "Build output dist must not be a symlink: $PUBLISH_DIST" >&2; exit 1; }
"$PYTHON" "$ROOT/Tools/publish_module_build.py" "$APP" "$PUBLISH_DIST" "$APP_NAME"
record_build_timing "sign-and-publish"

cat <<MSG
Built:
  $PUBLISH_APP
Game modules:
  ${GAME_IDS[*]}
Architectures:
  ${ARCHITECTURES[*]}

Launch with Finder or:
  open "$PUBLISH_APP"
MSG
