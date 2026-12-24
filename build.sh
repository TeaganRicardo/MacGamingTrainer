#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
MODULE_VALIDATOR="${ROOT}/Tools/validate_game_module.py"
BINDING_GENERATOR="${ROOT}/Tools/generate_game_binding.py"

for tool in xcrun codesign plutil grep find sysctl; do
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
CLEAN_SIGNING_METADATA="${ROOT}/Tools/clean_signing_metadata.py"
PACKAGE_APP="${ROOT}/Tools/package_app.py"

# --typecheck uses the same product metadata and Swift compiler preflight as
# the distributable build, but never emits a binary, signs, or publishes a
# package. It is not release verification.
# SwiftPM provides the normal distributable Host and Worker products.
BUILD_MODE=swiftpm
if [[ "${1:-}" == "--typecheck" ]]; then
    BUILD_MODE=typecheck
    shift
fi
DEVELOPMENT_WORKER=0
WORKER_ARGS=()
if [[ "${1:-}" == "--swiftpm" && "$BUILD_MODE" == "swiftpm" ]]; then
    # Retain the original explicit SwiftPM spelling for existing callers.
    shift
elif [[ "${1:-}" == "--direct" && "$BUILD_MODE" == "swiftpm" ]]; then
    BUILD_MODE=full
    shift
elif [[ "${1:-}" == "--development-worker" ]]; then
    # The development Host and disposable worker overrides retain their existing build path.
    [[ "$BUILD_MODE" == "typecheck" ]] || BUILD_MODE=full
    DEVELOPMENT_WORKER=1
    shift
elif [[ "${1:-}" == "--swift-worker" ]]; then
    [[ -n "${2:-}" && "$2" != -* ]] || { echo "--swift-worker requires a module ID." >&2; exit 2; }
    [[ "$BUILD_MODE" == "typecheck" ]] || BUILD_MODE=full
    WORKER_ARGS=(--swift-worker "$2")
    shift 2
fi
# Build selection is explicit and independent from MGT_GAME_ID, which is a
# runtime environment value for the backend worker. A bare build is the product.
BUILD_SELECTION="${1:-all}"
[[ "$BUILD_SELECTION" != "--all" ]] || BUILD_SELECTION="all"
[[ "$BUILD_SELECTION" != "--core-only" ]] || BUILD_SELECTION=":core"
if [[ $# -gt 1 || "$BUILD_SELECTION" == --* ]]; then
    echo "Usage: ./build.sh [--typecheck] [--development-worker|--swift-worker ID] [--all|--core-only|game-id]" >&2
    echo "       ./build.sh --swiftpm|--direct [--all|--core-only|game-id]" >&2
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

# The distributable SwiftPM path bootstraps its host tooling with the selected
# Swift compiler. Explicit direct/typecheck/development paths retain their
# existing tooling until their separate migration.
export MGT_BUILD_ROOT="$ROOT"
if [[ "$BUILD_MODE" == "swiftpm" ]]; then
    if [[ -n "${MGT_BUILD_TOOL:-}" ]]; then
        BUILD_TOOL="$MGT_BUILD_TOOL"
        [[ -x "$BUILD_TOOL" ]] || { echo "Missing prebuilt packaging tool: $BUILD_TOOL" >&2; exit 1; }
    else
        BUILD_TOOL="$GENERATED_DIR/mgt-build-tool"
        bash "$ROOT/Tools/BuildSupport/compile.sh" "$BUILD_TOOL"
    fi
else
    [[ -x "$MODULE_VALIDATOR" && -x "$BINDING_GENERATOR" ]] || { echo "Missing game module build tools under Tools/." >&2; exit 1; }
    [[ -f "$CLEAN_SIGNING_METADATA" && -f "$PACKAGE_APP" ]] || { echo "Missing packaging tools under Tools/." >&2; exit 1; }
    PYTHON="$(command -v python3)" || { echo "Missing python3 for explicit developer build tools." >&2; exit 1; }
    "$PYTHON" -c 'import sys; sys.exit(sys.version_info < (3, 9))' || {
        echo "Python 3.9 or newer is required for explicit developer build tools." >&2; exit 1
    }
fi

build_tool() {
    local command="$1" legacy="$2"
    shift 2
    if [[ "$BUILD_MODE" == "swiftpm" ]]; then
        "$BUILD_TOOL" "$command" "$@"
    else
        "$PYTHON" "$legacy" "$@"
    fi
}
package_helper() {
    if [[ "$BUILD_MODE" == "swiftpm" ]]; then
        "$BUILD_TOOL" "$@"
    else
        "$PYTHON" "$PACKAGE_APP" "$@"
    fi
}

NORMALIZED_MANIFEST="$GENERATED_DIR/module.normalized.json"
build_tool product-selection "$ROOT/Tools/product_support.py" "$BUILD_SELECTION" ${WORKER_ARGS[@]+"${WORKER_ARGS[@]}"} > "$NORMALIZED_MANIFEST"

manifest_field() {
    package_helper manifest-field "$NORMALIZED_MANIFEST" "$1"
}

MODULE_IDS="$(manifest_field moduleIDs)"
if [[ "$(manifest_field swiftWorkerIDs)" != "$MODULE_IDS" ||
      -n "$(manifest_field pythonModuleIDs)" ]]; then
    echo "The App build requires a Swift worker for every selected module and cannot package Python or LLDB." >&2
    exit 1
fi
read -r -a GAME_IDS <<< "$MODULE_IDS"
SELECTION_ID="$(manifest_field id)"
ACTIVE_GAME_ID="$SELECTION_ID"
GAME_SELECTION_CSV="${MODULE_IDS// /,}"
ARCHITECTURES_RAW="$(manifest_field frontend.architectures)"
MIN_MACOS="$(manifest_field frontend.minimumMacOS)"
APP_BUNDLE_ID="$(manifest_field app.bundleIdentifier)"
APP_NAME="$(manifest_field app.displayName)"
EXECUTABLE="$(manifest_field app.executable)"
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
done
record_build_timing "runtime-bootstrap"

DIST="${GENERATED_DIR}/dist"
PUBLISH_DIST="${MGT_BUILD_OUTPUT_DIR:-${ROOT}/dist}"
if [[ "$DEVELOPMENT_WORKER" == 1 ]]; then
    PUBLISH_DIST="$ROOT/.build/development-host"
fi
APP="${DIST}/${APP_NAME}.app"
PUBLISH_APP="${PUBLISH_DIST}/${APP_NAME}.app"
CONTENTS="${APP}/Contents"
BACKEND="${CONTENTS}/Resources/Backend"
MODULES="${CONTENTS}/Resources/Modules"

# The App, Core and each selected game compile as separate Swift modules of one
# package. Each module sees only the swiftmodules of its declared dependencies,
# so Core cannot import a game and a game cannot import another game.
SWIFT_PACKAGE_NAME="$(manifest_field frontend.swift.packageName)"
[[ -n "$SWIFT_PACKAGE_NAME" ]] || { echo "Missing Swift package name." >&2; exit 1; }
GENERATED_SWIFT_DIR="$GENERATED_DIR/swift-generated"
SWIFT_SOURCE_LISTS="$GENERATED_DIR/swift-sources"
SWIFT_MODULE_ORDER="$GENERATED_DIR/swift-modules.tsv"
SWIFT_BUILD_DIR="$GENERATED_DIR/swift-build"
# SwiftPM generates its own bindings and tracks their inputs in the package graph.
if [[ "$BUILD_MODE" != "swiftpm" ]]; then
    "$PYTHON" "$BINDING_GENERATOR" "$GAME_SELECTION_CSV" --module-sources "$GENERATED_SWIFT_DIR"
    package_helper prepare-swift-inputs "$NORMALIZED_MANIFEST" "$ROOT" "$GENERATED_SWIFT_DIR" "$SWIFT_SOURCE_LISTS" > "$SWIFT_MODULE_ORDER"
    grep -q "enum TrainerGameCatalog" "$GENERATED_SWIFT_DIR"/*/TrainerGameCatalog.generated.swift || {
        echo "Generated game catalog is invalid." >&2; exit 1;
    }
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
        # The optimized compiler also enforces the semantic frontend gate.
        arguments+=(-strict-concurrency=targeted -warnings-as-errors)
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
        # TrainerCore has finished by the time its independent games start.
        if [[ "$role" == "game" && "$parallel_games" == 1 ]]; then
            "${command[@]}" &
            game_pids+=("$!")
        else
            "${command[@]}"
        fi
    done < "$SWIFT_MODULE_ORDER"
}

# The explicit direct builds retain their Swift compiler preflight.
if [[ "$BUILD_MODE" == "typecheck" ]]; then
    for arch in "${ARCHITECTURES[@]}"; do
        compile_swift_modules typecheck "$arch"
    done
fi
if [[ "$BUILD_MODE" == "typecheck" || "$BUILD_MODE" == "full" ]]; then
    package_helper build-swift-workers "$NORMALIZED_MANIFEST" "$CONTENTS" "$SWIFTC" --typecheck
    record_build_timing "swift-typecheck"
fi

if [[ "$BUILD_MODE" == "typecheck" ]]; then
    printf 'Validated Swift product catalog and typechecked %s for %s (%s).\n' \
        "$APP_NAME" "$BUILD_SELECTION" "${ARCHITECTURES[*]}"
    exit 0
fi

mkdir -p "${CONTENTS}/MacOS" "${CONTENTS}/Resources"
if [[ "$BUILD_MODE" == "swiftpm" ]]; then
    package_helper build-swiftpm-products "$NORMALIZED_MANIFEST" "$CONTENTS"
else
    ARCH_BINARIES=()
    for arch in "${ARCHITECTURES[@]}"; do
        binary="$GENERATED_DIR/$EXECUTABLE.$arch"
        compile_swift_modules optimized "$arch" "$binary"
        ARCH_BINARIES+=("$binary")
    done
fi

record_build_timing "swift-optimized-frontend"

cp "$ROOT/Info.plist" "${CONTENTS}/Info.plist"

# The product purple is the application accent color. AppKit resolves popup
# indicators, menu selection, focus rings and other native accent chrome from
# NSAccentColorName, so a native control redrawn outside a SwiftUI update (for
# example after a system appearance change) keeps the product accent instead of
# falling back to the system blue.
ASSET_CATALOG="$GENERATED_DIR/Assets.xcassets"
package_helper stage-source-tree "$ROOT" "$ROOT/Resources/Assets.xcassets" "$ASSET_CATALOG"
ACCENT_COLOR_NAME="AccentColor"
[[ -f "${ASSET_CATALOG}/${ACCENT_COLOR_NAME}.colorset/Contents.json" ]] || {
    echo "Missing application accent color: ${ASSET_CATALOG}/${ACCENT_COLOR_NAME}.colorset" >&2; exit 1;
}
ACTOOL="$(xcrun --find actool 2>/dev/null || true)"
[[ -n "$ACTOOL" ]] || { echo "Xcode developer tools must provide actool." >&2; exit 1; }
ASSET_INFO_PLIST="$GENERATED_DIR/asset-catalog-info.plist"
build_tool asset-catalog "$ROOT/Tools/app_asset_catalog.py" "$ACTOOL" "$ASSET_CATALOG" \
    "${CONTENTS}/Resources" "$ASSET_INFO_PLIST" "$SDK" "$MIN_MACOS" "$ACCENT_COLOR_NAME"

HAS_ICON=0
if [[ -f "$ROOT/AppIcon.icns" ]]; then
    cp "$ROOT/AppIcon.icns" "${CONTENTS}/Resources/AppIcon.icns"
    HAS_ICON=1
fi
# Capture the checkout used for this package before the optimized build. The
# resulting Info.plist is signed with the App and is never resolved at runtime.
package_helper patch-info-plist "${CONTENTS}/Info.plist" "$APP_BUNDLE_ID" "$APP_NAME" "$MIN_MACOS" "$HAS_ICON" "$ASSET_INFO_PLIST" "${ARCHITECTURES[@]}" \
    --source-root "$ROOT" --selection-manifest "$NORMALIZED_MANIFEST"

record_build_timing "package-runtime"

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

if [[ "$BUILD_MODE" == "full" ]]; then
    assemble_executable "${CONTENTS}/MacOS/${EXECUTABLE}" "${ARCH_BINARIES[@]}"
    package_helper build-swift-workers "$NORMALIZED_MANIFEST" "$CONTENTS" "$SWIFTC"
fi
record_build_timing "swift-optimized"

# Stage the selected backend and module resources from the same runtime plan.
package_helper stage-runtime "$NORMALIZED_MANIFEST" "$ROOT" "${CONTENTS}/Resources"
if [[ -z "$MODULE_IDS" ]]; then mkdir -p "$MODULES" "$CONTENTS/Helpers"; fi

TIME_WARP_ROOT="$ROOT/Native/ProcessTimeWarp"
NATIVE_SIGN_LIST="$GENERATED_DIR/native-signing-paths"
build_tool build-native "$ROOT/Tools/build_module_native.py" "$NORMALIZED_MANIFEST" \
    "$TIME_WARP_ROOT" "$GENERATED_DIR" --process-time-warp \
    --output-dir "$BACKEND/core/native" \
    --defer-signing \
    --clang "$CLANG" --sdk "$SDK" --minimum-macos "$MIN_MACOS" \
    --architectures "${ARCHITECTURES[@]}" > "$NATIVE_SIGN_LIST"

for game_id in ${GAME_IDS[@]+"${GAME_IDS[@]}"}; do
    module_manifest="$GENERATED_DIR/$game_id.normalized.json"
    build_tool validate-module "$MODULE_VALIDATOR" "$game_id" --json > "$module_manifest"
    module_source_rel="$(package_helper manifest-field "$module_manifest" moduleDirectory)"
    build_tool build-native "$ROOT/Tools/build_module_native.py" "$module_manifest" \
        "$ROOT/$module_source_rel" "$GENERATED_DIR" \
        --output-dir "$MODULES/$game_id/native" \
        --process-time-warp-helper "$BACKEND/core/native/libMGTTimeWarp.dylib" \
        --defer-signing \
        --clang "$CLANG" --sdk "$SDK" \
        --minimum-macos "$MIN_MACOS" --architectures "${ARCHITECTURES[@]}" \
        >> "$NATIVE_SIGN_LIST"
done
package_helper write-game-modules "$NORMALIZED_MANIFEST" "${CONTENTS}/Resources/GAME_MODULES.json"

printf '%s\n' "$ACTIVE_GAME_ID" > "${CONTENTS}/Resources/ACTIVE_GAME_ID"
record_build_timing "backend-and-native"

if [[ -d "$BACKEND" ]]; then
    find "$BACKEND" -type f -exec chmod 644 {} +
fi
find "$MODULES" -type f -exec chmod 644 {} +
chmod 644 "${CONTENTS}/Info.plist"
plutil -lint "${CONTENTS}/Info.plist" >/dev/null

# Remove only the two attached-data classes that codesign rejects. Keep
# com.apple.provenance and file-provider provenance/fpfs attributes untouched.
build_tool clean-signing-metadata "$CLEAN_SIGNING_METADATA" "$APP" --staging-root "$DIST"

# Sign the declared native libraries after the single metadata pass.
while IFS= read -r native_code; do
    codesign --force --sign - --timestamp=none "$native_code"
    codesign --verify --strict "$native_code"
done < "$NATIVE_SIGN_LIST"
package_helper sign-swift-workers "$NORMALIZED_MANIFEST" "$CONTENTS"

if [[ -n "$ENTITLEMENTS_REL" ]]; then
    ENTITLEMENTS="$GENERATED_DIR/product-entitlements.plist"
    package_helper merge-entitlements "$NORMALIZED_MANIFEST" "$ROOT" "$ENTITLEMENTS"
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
if [[ "$BUILD_MODE" == "swiftpm" ]]; then
    "$BUILD_TOOL" verify-module-build "$SELECTION_ID" --manifest "$NORMALIZED_MANIFEST" --dist-dir "$DIST" >/dev/null
else
    "$PYTHON" "$ROOT/Tools/verify_module_build.py" "$BUILD_SELECTION" --dist-dir "$DIST" ${WORKER_ARGS[@]+"${WORKER_ARGS[@]}"} >/dev/null
fi
mkdir -p "$PUBLISH_DIST"
[[ ! -L "$PUBLISH_DIST" ]] || { echo "Build output dist must not be a symlink: $PUBLISH_DIST" >&2; exit 1; }
build_tool publish-app "$ROOT/Tools/publish_module_build.py" "$APP" "$PUBLISH_DIST" "$APP_NAME"
record_build_timing "sign-and-publish"

cat <<MSG
Built:
  $PUBLISH_APP
Game modules:
  ${MODULE_IDS:-Core only}
Architectures:
  ${ARCHITECTURES[*]}

Launch with Finder or:
  open "$PUBLISH_APP"
MSG
