#!/usr/bin/env bash
# Python test programs remain independent; the CI plan does not execute them.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
if [[ "${1:-}" == --compile ]]; then
    [[ $# -eq 2 ]] || { echo "usage: test_platform.sh --compile OUTPUT" >&2; exit 2; }
    exec swiftc "$root/Tools/test_platform.swift" -o "$2"
fi
# CI compiles this same discovery source once for its isolated test job.
# Always pass the requesting checkout so fixtures and grouped lanes inspect
# their own Git index, manifests and source rather than the compiler checkout.
if [[ -n "${MGT_TEST_PLATFORM_TOOL:-}" ]]; then
    exec "$MGT_TEST_PLATFORM_TOOL" "$root" "$@"
fi
exec swift "$root/Tools/test_platform.swift" "$root" "$@"
