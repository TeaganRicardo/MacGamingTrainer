#!/bin/bash
# Compile the canonical packaging CLI once for a batch of archive checks.
set -euo pipefail
if [[ $# -ne 1 ]]; then
    echo "Usage: $0 OUTPUT" >&2
    exit 2
fi
source_dir="$(cd "$(dirname "$0")" && pwd)"
SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
export SDKROOT
exec xcrun swiftc -module-name MGTBuildTool "$source_dir"/*.swift -o "$1"
