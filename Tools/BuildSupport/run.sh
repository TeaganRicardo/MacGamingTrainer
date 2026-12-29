#!/bin/bash
# Cache the canonical native build tool by source and toolchain identity.
set -euo pipefail
source_dir="$(cd "$(dirname "$0")" && pwd -P)"
root="$(cd "$source_dir/../.." && pwd -P)"
platform="$(uname -s)"
checksum() {
    if [[ "$platform" == Darwin ]]; then
        shasum -a 256 "$@"
    else
        sha256sum "$@"
    fi
}

identity() {
    if [[ "$platform" == Darwin ]]; then
        stat -L -f '%d:%i:%z:%m:%c' "$1"
    else
        stat -L -c '%d:%i:%s:%y:%z' "$1"
    fi
}

source_fingerprint() {
    local checkout="$1"
    (
        cd "$checkout" || exit
        # Paths are relative so an immutable compiler snapshot has the same
        # fingerprint as the checkout's resolved source bytes.
        checksum Tools/BuildSupport/compile.sh Tools/BuildSupport/run.sh Tools/BuildSupport/*.swift || exit
        if [[ "$platform" == Linux ]]; then
            checksum Tools/BuildSupport/LinuxDigest/*.h Tools/BuildSupport/LinuxDigest/module.modulemap || exit
        fi
    ) | checksum | cut -d' ' -f1
}

fingerprint() {
    local source_key="$1" compiler sdk sdk_build frontend
    if [[ "$platform" == Darwin ]]; then
        sdk="$(xcrun --sdk macosx --show-sdk-path)" || return
        # Match compile.sh before resolving the compiler. build.sh exports
        # this SDK explicitly while a direct invocation can leave it unset.
        local -x SDKROOT="$sdk"
        compiler="$(xcrun --find swiftc)" || return
        sdk_build="$(xcrun --sdk macosx --show-sdk-build-version)" || return
    else
        compiler="$(command -v swiftc)" || return
        sdk="${SDKROOT:-}"
        sdk_build=""
    fi
    frontend="${SWIFT_DRIVER_SWIFT_FRONTEND_EXEC:-$(dirname "$compiler")/swift-frontend}"
    {
        printf '%s\0' "$source_key" "$root" "$compiler" "$sdk" "$sdk_build" "$(uname -m)" "$frontend" \
            "${DEVELOPER_DIR:-}" "${TOOLCHAINS:-}" "${SDKROOT:-}" "${SWIFT_EXEC:-}" "${MACOSX_DEPLOYMENT_TARGET:-}" \
            "${CPATH:-}" "${C_INCLUDE_PATH:-}" "${CPLUS_INCLUDE_PATH:-}" "${LIBRARY_PATH:-}" \
            "${LD_LIBRARY_PATH:-}" "${DYLD_LIBRARY_PATH:-}" "$PATH"
        identity "$compiler" || return
        if [[ -e "$frontend" ]]; then identity "$frontend" || return; fi
        "$compiler" --version || return
    } | checksum | cut -d' ' -f1
}

source_key="$(source_fingerprint "$root")"
key="$(fingerprint "$source_key")"
cache="$root/.build/build-support-tool/$key"
tool="$cache/mgt-build-tool"
if [[ ! -x "$tool" ]]; then
    mkdir -p "$cache"
    scratch="$(mktemp -d "$cache/compile.XXXXXX")"
    trap 'rm -rf "$scratch"' EXIT
    snapshot="$scratch/source"
    snapshot_support="$snapshot/Tools/BuildSupport"
    mkdir -p "$snapshot_support"
    # Copy exact source bytes, resolving shared BindingGenerator symlinks.
    # A source edited and restored during compilation must not produce an
    # executable under the original fingerprint.
    cp -L "$source_dir/compile.sh" "$source_dir/run.sh" "$source_dir"/*.swift "$snapshot_support/"
    if [[ "$platform" == Linux ]]; then
        mkdir -p "$snapshot_support/LinuxDigest"
        cp -L "$source_dir"/LinuxDigest/*.h "$source_dir/LinuxDigest/module.modulemap" "$snapshot_support/LinuxDigest/"
    fi
    if [[ "$(source_fingerprint "$snapshot")" != "$source_key" ]]; then
        echo "Native build tool inputs changed while taking the compiler snapshot." >&2
        exit 1
    fi
    bash "$snapshot_support/compile.sh" "$scratch/mgt-build-tool" >&2
    current_source_key="$(source_fingerprint "$root")"
    if [[ "$(fingerprint "$current_source_key")" != "$key" ]]; then
        echo "Native build tool inputs changed during compilation." >&2
        exit 1
    fi
    # Never expose a partial executable; concurrent compilations publish only
    # successful artifacts under the same immutable input key.
    mv -f "$scratch/mgt-build-tool" "$tool"
    rm -rf "$scratch"
    trap - EXIT
fi
if [[ "${1:-}" == --tool-path ]]; then
    [[ $# -eq 1 ]] || { echo "Usage: $0 --tool-path" >&2; exit 2; }
    printf '%s\n' "$tool"
else
    exec "$tool" "$@"
fi
