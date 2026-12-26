#!/bin/bash
# Verify a tested release artifact using Swift host tooling, from the caller's checkout.
set -euo pipefail
source_dir="$(cd "$(dirname "$0")" && pwd)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/mgt-release-handoff.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
swiftc "$source_dir/verify_release_handoff.swift" "$source_dir/BuildSupport/MetadataJSON.swift" "$source_dir/BuildSupport/ReleaseArchiveProof.swift" -o "$scratch/verify-release-handoff"
"$scratch/verify-release-handoff" "$@"
