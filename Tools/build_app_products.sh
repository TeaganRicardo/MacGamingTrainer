#!/usr/bin/env bash
# Called by build.sh, or sourced by the CI step to bound reuse to one unmodified
# checkout. Do not restore compiled batch products from Actions cache.
with_app_build_batch() (
    MGT_APP_BUILD_BATCH_DIR="$(mktemp -d "${TMPDIR:-/tmp}/mgt-app-batch.XXXXXXXX")"
    export MGT_APP_BUILD_BATCH_DIR
    trap 'rm -rf "$MGT_APP_BUILD_BATCH_DIR"' EXIT
    "$@"
)

# Wait for every compiler (including its failure) before retiring its batch.
wait_for_app_compilers() {
    local failed=0 pid status
    for pid in "$@"; do
        wait "$pid" || {
            status=$?
            if ((failed == 0)); then failed="$status"; fi
        }
    done
    return "$failed"
}

# compile_swift_modules MODE ARCH [BINARY]
# typecheck: emit each library module's interface and typecheck the App.
# optimized: build each library module as a static archive and link the App.
compile_swift_modules() {
    local mode="$1" arch="$2" binary="${3:-}"
    local modules_root="${batch_products:-$GENERATED_DIR/swift-build}/$mode/$arch"
    local name role dependencies dependency file module_dir jobs
    local archives=() game_pids=()
    local game_count=0 game_jobs="$SWIFT_JOBS" game_slots=1 pending_games=0
    if [[ -n "$MODULE_IDS" ]]; then game_count=${#GAME_IDS[@]}; fi
    if [[ "$mode" == optimized ]] && ((game_count > 1 && SWIFT_JOBS >= 4)); then
        # Run independent modules in bounded waves; leave at least two jobs
        # per driver rather than serializing all games on a six-core runner.
        game_slots=$((game_count < SWIFT_JOBS / 2 ? game_count : SWIFT_JOBS / 2))
    elif ((game_count > 1 && SWIFT_JOBS >= 2 * game_count)); then
        game_slots="$game_count"
    fi
    game_jobs=$((SWIFT_JOBS / game_slots))

    while IFS=$'\t' read -r name role dependencies; do
        if [[ "$role" == "app" ]] || ((pending_games == game_slots)); then
            if ! wait_for_app_compilers ${game_pids[@]+"${game_pids[@]}"}; then
                echo "A game module failed Swift $mode for $arch." >&2
                return 1
            fi
            game_pids=()
            pending_games=0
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
        # The check emits a module interface or diagnostics only. A single
        # frontend can check all bodies without reloading every other source
        # once per primary file. Leave the shipping compile and link unchanged.
        if [[ "$mode" == "typecheck" ]]; then
            arguments+=(-whole-module-optimization)
        fi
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
        # Each checkout, compiler, SDK and set of flags has its own batch directory.
        # Only the selection-specific Host is always rebuilt.
        if [[ "$role" != app && -f "$module_dir/complete" ]]; then
            continue
        fi
        # TrainerCore has finished by the time its independent games start.
        if [[ "$role" == "game" ]] && ((game_slots > 1)); then
            ( "${command[@]}" && touch "$module_dir/complete" ) &
            game_pids+=("$!")
            pending_games=$((pending_games + 1))
        else
            "${command[@]}"
            if [[ "$role" != app ]]; then touch "$module_dir/complete"; fi
        fi
    done < "$SWIFT_MODULE_ORDER"
}

build_app_products() {
    local SWIFT_PACKAGE_NAME
    SWIFT_PACKAGE_NAME="$(manifest_field frontend.swift.packageName)"
    [[ -n "$SWIFT_PACKAGE_NAME" ]] || { echo "Missing Swift package name." >&2; return 1; }
    local GENERATED_SWIFT_DIR="$GENERATED_DIR/swift-generated"
    local SWIFT_SOURCE_LISTS="$GENERATED_DIR/swift-sources" SWIFT_MODULE_ORDER="$GENERATED_DIR/swift-modules.tsv"
    "$BUILD_TOOL" prepare-swift-inputs "$NORMALIZED_MANIFEST" "$ROOT" "$GENERATED_SWIFT_DIR" "$SWIFT_SOURCE_LISTS" > "$SWIFT_MODULE_ORDER"
    grep -q "enum TrainerGameCatalog" "$GENERATED_SWIFT_DIR"/*/TrainerGameCatalog.generated.swift || {
        echo "Generated game catalog is invalid." >&2; return 1;
    }
    record_build_timing "product-frontend-inputs"

    local arch
    local batch_products=
    if [[ "$BUILD_MODE" == typecheck ]]; then
        for arch in "${ARCHITECTURES[@]}"; do compile_swift_modules typecheck "$arch"; done
        "$BUILD_TOOL" build-swift-workers "$NORMALIZED_MANIFEST" "$CONTENTS" "$SWIFTC" --typecheck
        return
    fi
    if [[ -n "${MGT_APP_BUILD_BATCH_DIR:-}" ]]; then
        local recipe
        recipe="$(printf '%s\0' "$ROOT" "$SWIFTC" "$SDK" "$MIN_MACOS" "$SWIFT_PACKAGE_NAME" "$DEVELOPMENT_WORKER" | shasum -a 256)"
        batch_products="$MGT_APP_BUILD_BATCH_DIR/${recipe%% *}"
    fi
    # Host modules and Worker binaries have no compile-time dependency.
    # Spend at most two cores on independent single-threaded Worker frontends,
    # and leave the rest of the existing CPU budget for the Host compiler(s).
    local game_count=0
    if [[ -n "$MODULE_IDS" ]]; then game_count=${#GAME_IDS[@]}; fi
    local worker_jobs=$((SWIFT_JOBS / 2))
    if ((worker_jobs > 2)); then worker_jobs=2; fi
    if ((worker_jobs > game_count)); then worker_jobs="$game_count"; fi
    if ((worker_jobs > 0)); then
        ( build_app_worker_products "$worker_jobs" ) &
        local worker_pid=$!
        ( SWIFT_JOBS=$((SWIFT_JOBS - worker_jobs)); build_app_host_products ) &
        local host_pid=$!
        wait_for_app_compilers "$host_pid" "$worker_pid"
    else
        build_app_host_products
        build_app_worker_products 1
    fi
}

build_app_host_products() {
    local started=$SECONDS arch binary
    mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources"
    local binaries=()
    for arch in "${ARCHITECTURES[@]}"; do
        binary="$GENERATED_DIR/$EXECUTABLE.$arch"
        compile_swift_modules optimized "$arch" "$binary"
        binaries+=("$binary")
    done
    local destination="$CONTENTS/MacOS/$EXECUTABLE"
    if [[ ${#binaries[@]} == 1 ]]; then
        cp "${binaries[0]}" "$destination"
    else
        xcrun lipo -create "${binaries[@]}" -output "$destination"
    fi
    chmod 755 "$destination"
    printf 'MGT_BUILD_COMPILE_TIMING selection=%s product=host jobs=%d seconds=%d\n' \
        "$BUILD_SELECTION" "$SWIFT_JOBS" "$((SECONDS - started))"
}

build_app_worker_products() {
    local started=$SECONDS jobs="$1"
    MGT_APP_WORKER_BATCH="${batch_products:+$batch_products/workers}" \
        "$BUILD_TOOL" build-swift-workers "$NORMALIZED_MANIFEST" "$CONTENTS" "$SWIFTC" --jobs "$jobs"
    printf 'MGT_BUILD_COMPILE_TIMING selection=%s product=workers jobs=%d seconds=%d\n' \
        "$BUILD_SELECTION" "$jobs" "$((SECONDS - started))"
}
