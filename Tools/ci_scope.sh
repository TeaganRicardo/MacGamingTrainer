#!/usr/bin/env bash
# Bootstrap the portable native CI router on the hosted Linux planning job.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/mgt-ci-router.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
swiftc -module-name MGTCIRouter "$root"/Tools/CIRouting/main.swift \
  "$root"/Tools/BuildSupport/{Manifest,MetadataJSON,SupportedBuild}.swift -o "$scratch/router"
"$scratch/router" "$@" "$root" "$root/Tools/ci_scope_facts.py" "$root/Tools/test_platform.sh"
