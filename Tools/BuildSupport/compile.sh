#!/bin/bash
# Compile the canonical packaging CLI once for a batch of archive checks.
set -euo pipefail
if [[ $# -ne 1 ]]; then
    echo "Usage: $0 OUTPUT" >&2
    exit 2
fi
source_dir="$(cd "$(dirname "$0")" && pwd)"
if [[ "$(uname -s)" == Darwin ]]; then
    SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
    export SDKROOT
    compiler=(xcrun swiftc)
else
    compiler=(swiftc -I "$source_dir/LinuxDigest")
fi
exec "${compiler[@]}" -package-name MacGamingTrainer -whole-module-optimization -num-threads 4 -module-name MGTBuildTool "$source_dir"/*.swift -o "$1"
