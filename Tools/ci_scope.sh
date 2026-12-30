#!/usr/bin/env bash
# Bootstrap the portable native CI router on the hosted Linux planning job.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/mgt-ci-router.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
swiftc -whole-module-optimization -num-threads 4 -module-name MGTCIRouter "$root"/Tools/CIRouting/*.swift \
  "$root"/Tools/BuildSupport/{Manifest,ProductInputPaths,ModuleManifestContract,MetadataJSON,SupportedBuild}.swift -o "$scratch/router"
if [[ "${1:-}" == --check-inventory ]]; then
  shift
  if [[ -z "${MGT_TEST_PLATFORM_TOOL:-}" ]]; then
    bash "$root/Tools/test_platform.sh" --compile "$scratch/test-platform"
    export MGT_TEST_PLATFORM_TOOL="$scratch/test-platform"
  fi
  python3 -IB "$root/tests/ci_checkout_inventory.py" "$scratch/router"
fi
"$scratch/router" "$@" "$root" "$root/Tools/test_platform.sh"
