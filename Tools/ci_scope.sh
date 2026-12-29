#!/usr/bin/env bash
# Bootstrap the portable native CI router on the hosted Linux planning job.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/mgt-ci-router.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
swiftc -whole-module-optimization -num-threads 4 -module-name MGTCIRouter "$root"/Tools/CIRouting/*.swift \
  "$root"/Tools/BuildSupport/{Manifest,ModuleManifestContract,MetadataJSON,SupportedBuild}.swift -o "$scratch/router"
"$scratch/router" "$@" "$root" "$root/Tools/test_platform.sh"
