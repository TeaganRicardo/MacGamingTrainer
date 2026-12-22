#!/usr/bin/env bash
# Use the Swift binding generator for checked-in Host command declarations.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/mgt-command-contract.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
swiftc -module-name MGTCommandContract "$root"/Tools/BindingGenerator/*.swift \
    "$root"/Tools/BuildSupport/{Manifest,MetadataJSON,SupportedBuild,BuildManifest}.swift -o "$scratch/command-contract"
"$scratch/command-contract" --command-contract "$root" "$@"
