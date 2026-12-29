#!/usr/bin/env bash
# Python test programs remain independent; the CI plan does not execute them.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
compile_discovery() {
    swiftc "$root/Tools/test_platform.swift" -o "$1"
}
if [[ "${1:-}" == --compile ]]; then
    [[ $# -eq 2 ]] || { echo "usage: test_platform.sh --compile OUTPUT" >&2; exit 2; }
    compile_discovery "$2"
    exit 0
fi
# CI compiles this same discovery source once for its isolated test job.
# Always pass the requesting checkout so fixtures and grouped lanes inspect
# their own Git index, manifests and source rather than the compiler checkout.
if [[ -n "${MGT_TEST_PLATFORM_TOOL:-}" ]]; then
    exec "$MGT_TEST_PLATFORM_TOOL" "$root" "$@"
fi
# The Swift driver treats an owner such as @native as a response file.
# Pass the original arguments directly to the compiled tool on local runs too.
scratch="$(mktemp -d "${TMPDIR:-/tmp}/mgt-discovery.XXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
compile_discovery "$scratch/test-platform"
"$scratch/test-platform" "$root" "$@"
