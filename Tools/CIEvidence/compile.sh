#!/bin/bash
# Build the shared host command once for a CI job.
set -euo pipefail
[[ $# -eq 1 ]] || { echo "Usage: $0 OUTPUT" >&2; exit 2; }
source_dir="$(cd "$(dirname "$0")" && pwd)"
exec swiftc -module-name MGTCIEvidence "$source_dir"/*.swift "$source_dir/../BuildSupport/MetadataJSON.swift" -o "$1"
